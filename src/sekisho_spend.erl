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
ends without a charge (`release/1`). A reservation left by a crashed process
expires after `spend_reservation_ttl_s` (default 900 s).

The check and the reservation run under one transaction-scoped advisory lock,
so concurrent requests see each other's reservations.
""".

-include_lib("kernel/include/logger.hrl").

-export([applies/1, reserve/2, release/1]).

-type scope() :: key | daily | run | global.

-export_type([scope/0]).

%% Returns an integer: the driver need not decode `void`.
-define(LOCK,
    ~"SELECT 1 AS locked FROM (SELECT pg_advisory_xact_lock(hashtext('sekisho_spend'))) AS l"
).
-define(DEFAULT_TTL_S, 900).

-doc "True when any spend limit applies to requests made with `Key`.".
-spec applies(map()) -> boolean().
applies(Key) ->
    limits(Key) =/= [].

-doc """
Admit a request whose worst-case cost is `WorstCase` micros and hold that
amount until the request is charged or released. Returns the key with the
reservation attached, the first limit the request would exceed, or a database
error, which is never treated as room to spend.
""".
-spec reserve(map(), non_neg_integer()) ->
    {ok, map()} | {exceeded, scope()} | {error, term()}.
reserve(Key, WorstCase) ->
    case limits(Key) of
        [] ->
            {ok, Key};
        Limits ->
            try
                sekisho_repo:transaction(fun() -> reserve_locked(Limits, Key, WorstCase) end)
            catch
                Class:Reason -> {error, {Class, reason(Reason)}}
            end
    end.

-doc "Drop the request's reservation, if it has one. For requests that end uncharged.".
-spec release(map()) -> ok.
release(#{spend_reservation := Id}) ->
    _ = sekisho_repo:query(~"DELETE FROM sekisho_spend_reservations WHERE id = $1", [Id]),
    ok;
release(_Key) ->
    ok.

reserve_locked(Limits, Key, WorstCase) ->
    {ok, _} = sekisho_repo:query(?LOCK, []),
    {ok, _} = sekisho_repo:query(
        ~"DELETE FROM sekisho_spend_reservations WHERE expires_at <= now()", []
    ),
    case check(Limits, Key, WorstCase) of
        ok -> hold(Key, WorstCase);
        Other -> Other
    end.

check([], _Key, _WorstCase) ->
    ok;
check([{Scope, Limit} | Rest], Key, WorstCase) ->
    case committed(Scope, Key) of
        {ok, Committed} when Committed + WorstCase =< Limit -> check(Rest, Key, WorstCase);
        {ok, _Committed} -> {exceeded, Scope};
        {error, _} = Err -> Err
    end.

hold(#{id := KeyId} = Key, WorstCase) ->
    Id = binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
    RunId =
        case Key of
            #{run_id := R} when is_binary(R) -> R;
            _ -> null
        end,
    case
        sekisho_repo:query(
            ~"INSERT INTO sekisho_spend_reservations (id, virtual_key_id, run_id, amount_micros, expires_at, inserted_at) VALUES ($1, $2, $3, $4, now() + make_interval(secs => $5), now())",
            [Id, KeyId, RunId, WorstCase, ttl()]
        )
    of
        {ok, _} -> {ok, Key#{spend_reservation => Id}};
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
            ?LOG_ERROR(#{event => spend_limit_invalid, setting => spend_limit_micros}),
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
