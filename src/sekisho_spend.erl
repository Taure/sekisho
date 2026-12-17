-module(sekisho_spend).
-moduledoc """
Spend limits in currency, enforced before a request is forwarded. Amounts are
micros of the deployment's currency, the unit of the ledger's `cost_micros`
(ADR 0008). See ADR 0015.

Four limits, each optional:

- `cost_limit_micros` on a key: everything the key has spent.
- `daily_cost_limit_micros` on a key: what the key has spent since 00:00 UTC.
- `run_cost_limit_micros` on a key: what the key has spent in the request's run
  (`x-sekisho-run-id`, ADR 0014). A key with this limit requires a run ID.
- `{sekisho, [{spend_limit_micros, N}]}`: everything every key has spent. A value
  that is set but not a non-negative integer counts as 0, so a typo stops spend
  instead of lifting the limit.

A request is admitted only when, for every limit that applies, what is already
spent, plus what requests still in flight may spend, plus the request's own
worst case, stays within the limit. The worst case is then held as a
reservation until the request's real cost is in the ledger
(`sekisho_ledger:record/3` removes it in the same transaction) or the request
ends without a charge (`release/1`).

While the request process lives, a holder process renews the reservation every
third of `spend_reservation_ttl_s` (default 900 s), so a long stream keeps its
hold. A reservation that expires all the same - its node died, or its charge
could not be written - is charged at its worst case: a ledger row with no
tokens and that cost, and a `spend_reservation_expired` log event. The provider
may have billed it, so an unknown outcome costs budget instead of freeing it.

The check and the reservation run under a transaction-scoped advisory lock, so
concurrent requests see each other's reservations: the key's lock, after the
whole gateway's when the global limit is set. A global limit therefore
serialises admission across the gateway. Waiting longer than 2 s fails the
request with an error.
""".

-include_lib("kernel/include/logger.hrl").

-export([applies/1, reserve/3, release/1, remaining/1, check_config/0]).

-type scope() :: key | daily | run | global.

-export_type([scope/0]).

%% Both return an integer: the driver need not decode `void`.
-define(GLOBAL_LOCK,
    ~"SELECT 1 AS locked FROM (SELECT pg_advisory_xact_lock(hashtext('sekisho_spend'))) AS l"
).
-define(KEY_LOCK,
    ~"SELECT 1 AS locked FROM (SELECT pg_advisory_xact_lock(hashtext('sekisho_spend'), hashtext($1))) AS l"
).
-define(EXPIRE,
    ~"""
    WITH e AS (
        DELETE FROM sekisho_spend_reservations WHERE expires_at <= now()
        RETURNING id, virtual_key_id, run_id, model, amount_micros
    ), s AS (
        UPDATE sekisho_virtual_keys k SET spent_cost_micros = k.spent_cost_micros + t.total
        FROM (SELECT virtual_key_id, SUM(amount_micros) AS total FROM e GROUP BY virtual_key_id) t
        WHERE k.id = t.virtual_key_id
    )
    INSERT INTO sekisho_usage_ledger (id, virtual_key_id, team, upstream_id, model,
        input_tokens, output_tokens, cache_creation_tokens, cache_read_tokens,
        cost_micros, run_id, inserted_at)
    SELECT e.id, e.virtual_key_id, k.team, k.upstream_id, e.model, 0, 0, 0, 0,
        e.amount_micros, e.run_id, now()
    FROM e JOIN sekisho_virtual_keys k ON k.id = e.virtual_key_id
    RETURNING virtual_key_id, team, model, cost_micros, run_id
    """
).
-define(DEFAULT_TTL_S, 900).

-doc """
The key's own spend limits (`key`, `daily`, `run`), each with what is
committed against it (spent plus held by requests in flight) and what remains.
`run` is measured for the key's `run_id`; without one it is the whole limit, as
for a run not yet started. The gateway-wide limit is left out: what remains of
it would tell a key holder what every other key has spent. See ADR 0018.
""".
-spec remaining(map()) ->
    {ok, [
        #{
            scope := key | daily | run,
            limit_micros := non_neg_integer(),
            committed_micros := non_neg_integer(),
            remaining_micros := non_neg_integer()
        }
    ]}
    | {error, term()}.
remaining(Key) ->
    Own = [Limit || {Scope, _} = Limit <- limits(Key), Scope =/= global],
    try
        remaining(Own, Key, [])
    catch
        Class:Reason -> {error, {Class, reason(Reason)}}
    end.

remaining([], _Key, Acc) ->
    {ok, lists:reverse(Acc)};
remaining([{Scope, Limit} | Rest], Key, Acc) ->
    case committed_now(Scope, Key) of
        {ok, Committed} ->
            Entry = #{
                scope => Scope,
                limit_micros => Limit,
                committed_micros => Committed,
                remaining_micros => max(0, Limit - Committed)
            },
            remaining(Rest, Key, [Entry | Acc]);
        {error, _} = Err ->
            Err
    end.

committed_now(run, #{run_id := RunId} = Key) when is_binary(RunId) -> committed(run, Key);
committed_now(run, _Key) -> {ok, 0};
committed_now(Scope, Key) -> committed(Scope, Key).

-doc "True when any spend limit applies to requests made with `Key`.".
-spec applies(map()) -> boolean().
applies(Key) ->
    limits(Key) =/= [].

-doc """
Admit a request for `Model` whose worst-case cost is `WorstCase` micros and
hold that amount until the request is charged or released. Returns the key with
the reservation attached, the first limit the request would exceed, or a
database error, which is never treated as room to spend.
""".
-spec reserve(map(), binary(), non_neg_integer()) ->
    {ok, map()} | {exceeded, scope()} | {error, term()}.
reserve(Key, Model, WorstCase) ->
    case limits(Key) of
        [] ->
            {ok, Key};
        Limits ->
            Result =
                try
                    sekisho_repo:transaction(fun() ->
                        reserve_locked(Limits, Key, Model, WorstCase)
                    end)
                of
                    {reserved, Outcome, Expired} ->
                        Held = held(Outcome),
                        ok = expired(Expired),
                        Held;
                    {error, _} = Err ->
                        Err
                catch
                    Class:Reason -> {error, {Class, reason(Reason)}}
                end,
            Result
    end.

%% Written after the charge commits, as `sekisho_ledger:record/3` does. The
%% charge stands even if its audit entry cannot be written; the log keeps it.
expired(Rows) ->
    _ = [audit_expired(Row) || Row <- Rows],
    ok.

audit_expired(#{
    virtual_key_id := KeyId, team := Team, model := Model, cost_micros := Cost, run_id := RunId
}) ->
    ?LOG_WARNING(#{event => spend_reservation_expired, virtual_key_id => KeyId, cost_micros => Cost}),
    sekisho_ledger:audit(#{
        event => ~"spend_reservation_expired",
        virtual_key_id => KeyId,
        team => Team,
        model => Model,
        detail => sekisho_ledger:with_run_id(#{run_id => RunId}, #{cost_micros => Cost})
    }).

held({ok, #{spend_reservation := Id} = Held}) ->
    Owner = self(),
    _ = spawn(fun() -> holder(Owner, Id) end),
    {ok, Held};
held(Other) ->
    Other.

-doc """
Log a global limit that is set but unusable, once at boot. At request time such
a value counts as 0.
""".
-spec check_config() -> ok.
check_config() ->
    case application:get_env(sekisho, spend_limit_micros) of
        {ok, N} when not is_integer(N); N < 0 ->
            ?LOG_ERROR(#{event => spend_limit_invalid, setting => spend_limit_micros}),
            ok;
        _ ->
            ok
    end.

-doc "Drop the request's reservation, if it has one. For requests that end uncharged.".
-spec release(map()) -> ok.
release(#{spend_reservation := Id}) ->
    _ = sekisho_repo:query(~"DELETE FROM sekisho_spend_reservations WHERE id = $1", [Id]),
    ok;
release(_Key) ->
    ok.

reserve_locked(Limits, #{id := KeyId} = Key, Model, WorstCase) ->
    {ok, _} = sekisho_repo:query(~"SET LOCAL lock_timeout = '2s'", []),
    %% Always in this order, so the two never deadlock.
    _ = [{ok, _} = sekisho_repo:query(?GLOBAL_LOCK, []) || lists:keymember(global, 1, Limits)],
    {ok, _} = sekisho_repo:query(?KEY_LOCK, [KeyId]),
    {ok, Expired} = sekisho_repo:query(?EXPIRE, []),
    case check(Limits, Key, WorstCase) of
        ok -> {reserved, hold(Key, Model, WorstCase), Expired};
        Other -> {reserved, Other, Expired}
    end.

%% Renews the reservation while the request process lives. It stops when the
%% process ends or the reservation is gone (charged or released); an unrenewed
%% reservation expires and is charged.
holder(Owner, Id) ->
    Ref = monitor(process, Owner),
    holder_loop(Ref, Id, ttl() * 1000 div 3).

holder_loop(Ref, Id, Every) ->
    receive
        {'DOWN', Ref, process, _, _} -> ok
    after Every ->
        case renew(Id) of
            renewed -> holder_loop(Ref, Id, Every);
            gone -> demonitor(Ref, [flush])
        end
    end.

renew(Id) ->
    try
        sekisho_repo:query(
            ~"UPDATE sekisho_spend_reservations SET expires_at = now() + make_interval(secs => $2) WHERE id = $1 RETURNING id",
            [Id, ttl()]
        )
    of
        {ok, [_]} -> renewed;
        {ok, []} -> gone;
        {error, _} -> renewed
    catch
        _:_ -> renewed
    end.

check([], _Key, _WorstCase) ->
    ok;
check([{Scope, Limit} | Rest], Key, WorstCase) ->
    case committed(Scope, Key) of
        {ok, Committed} when Committed + WorstCase =< Limit -> check(Rest, Key, WorstCase);
        {ok, _Committed} -> {exceeded, Scope};
        {error, _} = Err -> Err
    end.

hold(#{id := KeyId} = Key, Model, WorstCase) ->
    Id = binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
    RunId =
        case Key of
            #{run_id := R} when is_binary(R) -> R;
            _ -> null
        end,
    case
        sekisho_repo:query(
            ~"INSERT INTO sekisho_spend_reservations (id, virtual_key_id, run_id, model, amount_micros, expires_at, inserted_at) VALUES ($1, $2, $3, $4, $5, now() + make_interval(secs => $6), now())",
            [Id, KeyId, RunId, Model, WorstCase, ttl()]
        )
    of
        {ok, _} -> {ok, Key#{spend_reservation => Id, spend_held_micros => WorstCase}};
        {error, _} = Err -> Err
    end.

limits(Key) ->
    Fields = [
        {key, cost_limit_micros}, {daily, daily_cost_limit_micros}, {run, run_cost_limit_micros}
    ],
    Own = [
        {Scope, Limit}
     || {Scope, Field} <- Fields,
        Limit <- [maps:get(Field, Key, undefined)],
        is_integer(Limit),
        Limit >= 0
    ],
    Own ++ global().

global() ->
    case application:get_env(sekisho, spend_limit_micros) of
        undefined ->
            [];
        {ok, N} when is_integer(N), N >= 0 ->
            [{global, N}];
        {ok, _} ->
            [{global, 0}]
    end.

%% What a scope has spent, plus what its requests in flight may still spend.
committed(key, #{id := Id}) ->
    sum(
        ~"SELECT ((SELECT spent_cost_micros FROM sekisho_virtual_keys WHERE id = $1) + (SELECT COALESCE(SUM(amount_micros), 0) FROM sekisho_spend_reservations WHERE virtual_key_id = $1))::bigint",
        [Id]
    );
committed(daily, #{id := Id}) ->
    sum(
        ~"SELECT ((SELECT COALESCE(SUM(cost_micros), 0) FROM sekisho_usage_ledger WHERE virtual_key_id = $1 AND inserted_at >= date_trunc('day', now(), 'UTC')) + (SELECT COALESCE(SUM(amount_micros), 0) FROM sekisho_spend_reservations WHERE virtual_key_id = $1))::bigint",
        [Id]
    );
committed(run, #{id := Id, run_id := RunId}) when is_binary(RunId) ->
    sum(
        ~"SELECT ((SELECT COALESCE(SUM(cost_micros), 0) FROM sekisho_usage_ledger WHERE virtual_key_id = $1 AND run_id = $2) + (SELECT COALESCE(SUM(amount_micros), 0) FROM sekisho_spend_reservations WHERE virtual_key_id = $1 AND run_id = $2))::bigint",
        [Id, RunId]
    );
committed(run, _Key) ->
    {error, run_id_missing};
committed(global, _Key) ->
    sum(
        ~"SELECT ((SELECT COALESCE(SUM(spent_cost_micros), 0) FROM sekisho_virtual_keys) + (SELECT COALESCE(SUM(amount_micros), 0) FROM sekisho_spend_reservations))::bigint",
        []
    ).

sum(SQL, Params) ->
    case sekisho_repo:query(SQL, Params) of
        {ok, [Row]} ->
            case maps:values(Row) of
                [N] when is_integer(N) -> {ok, N};
                _ -> {error, unexpected_row}
            end;
        {ok, _} ->
            {error, unexpected_rows};
        {error, _} = Err ->
            Err
    end.

ttl() ->
    case application:get_env(sekisho, spend_reservation_ttl_s) of
        {ok, S} when is_integer(S), S > 0 -> S;
        _ -> ?DEFAULT_TTL_S
    end.

reason({Tag, _}) when is_atom(Tag) -> Tag;
reason(Tag) when is_atom(Tag) -> Tag;
reason(_) -> other.
