-module(sekisho_ledger).
-moduledoc """
Records token usage for a forwarded request: a ledger row, a bump of the key's
running `spent_tokens`, and an audit entry - in one transaction so accounting
and budget state never diverge.

Usage is a map of the four counters sekisho tracks: `input`, `output`, and the
two Anthropic prompt-cache counters `cache_creation` and `cache_read`. Cache
counters are 0 for providers that do not report them. The budget is charged the
sum of all four - cached tokens are billed tokens.
""".

-export([audit/1, record/3, with_run_id/2]).

-include_lib("kernel/include/logger.hrl").

-export_type([usage/0]).

-type usage() :: #{
    input := non_neg_integer(),
    output := non_neg_integer(),
    cache_creation := non_neg_integer(),
    cache_read := non_neg_integer(),
    %% True when the provider did not report it (ADR 0015).
    estimated => boolean(),
    %% For an estimate, the most a text-only request can cost (ADR 0015).
    bound => #{
        input := non_neg_integer(),
        output := non_neg_integer(),
        cache_creation := non_neg_integer(),
        cache_read := non_neg_integer()
    }
}.

-define(USAGE, sekisho_usage_schema).

-doc "Record a usage map against a verified key + its upstream.".
-spec record(map(), binary(), usage()) -> ok | {error, term()}.
record(#{id := KeyId, team := Team} = Key, Model, Usage) ->
    #{input := In, output := Out, cache_creation := Cc, cache_read := Cr} = Usage,
    Priced = sekisho_pricing:cost_micros(Model, Usage),
    Result = sekisho_repo:transaction(fun() ->
        Cost = charge(drop_reservation(Key), Key, minimum(Model, Key, Usage, Priced)),
        {ok, _} = insert_usage(Key, Model, Usage, Cost),
        {ok, _} = bump_spent(Key, In + Out + Cc + Cr, Cost),
        {charged, Cost}
    end),
    %% Audit is written after the accounting commits (and through the serialised
    %% chain writer, which uses its own connection), so an audit entry only ever
    %% records committed usage - and the hash chain stays a single total order.
    case Result of
        {charged, CostMicros} ->
            ok = audit(#{
                event => ~"request",
                virtual_key_id => KeyId,
                team => Team,
                model => Model,
                detail => with_run_id(Key, #{
                    input_tokens => In,
                    output_tokens => Out,
                    cache_creation_tokens => Cc,
                    cache_read_tokens => Cr,
                    cost_micros => CostMicros
                })
            }),
            ok;
        Other ->
            Other
    end.

insert_usage(
    #{id := KeyId, team := Team, upstream_id := UpstreamId} = Key, Model, Usage, CostMicros
) ->
    #{input := In, output := Out, cache_creation := Cc, cache_read := Cr} = Usage,
    Changes = with_run_id(Key, #{
        id => binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
        virtual_key_id => KeyId,
        team => Team,
        upstream_id => UpstreamId,
        model => Model,
        input_tokens => In,
        output_tokens => Out,
        cache_creation_tokens => Cc,
        cache_read_tokens => Cr,
        cost_micros => CostMicros,
        inserted_at => calendar:universal_time()
    }),
    CS = kura_changeset:cast(?USAGE, #{}, Changes, [
        id,
        virtual_key_id,
        team,
        upstream_id,
        model,
        input_tokens,
        output_tokens,
        cache_creation_tokens,
        cache_read_tokens,
        cost_micros,
        run_id,
        inserted_at
    ]),
    sekisho_repo:insert(CS).

-doc "Add the key's run ID (ADR 0014) to `Map`, if the request named one.".
-spec with_run_id(map(), map()) -> map().
with_run_id(#{run_id := RunId}, Map) when is_binary(RunId) -> Map#{run_id => RunId};
with_run_id(_Key, Map) -> Map.

%% Atomic increment: a read-modify-write would lose updates under concurrent
%% requests on the same key, making the budget gate unreliable.
bump_spent(#{id := KeyId}, Tokens, CostMicros) ->
    sekisho_repo:query(
        ~"UPDATE sekisho_virtual_keys SET spent_tokens = spent_tokens + $1, spent_cost_micros = spent_cost_micros + $2, updated_at = now() WHERE id = $3",
        [Tokens, CostMicros, KeyId]
    ).

%% The request's spend reservation (ADR 0015) ends with its charge, in the same
%% transaction, so the amount is never counted twice or not at all.
drop_reservation(#{spend_reservation := Id}) ->
    case
        sekisho_repo:query(
            ~"DELETE FROM sekisho_spend_reservations WHERE id = $1 RETURNING id", [Id]
        )
    of
        {ok, [_]} -> dropped;
        {ok, []} -> expired
    end;
drop_reservation(_Key) ->
    none.

%% A request charged an estimate (its usage unknown) pays at least what it
%% held, the bound on what the provider can bill, or its own bound when that is
%% lower: the most a text-only request can cost. A reservation that expired
%% first was charged that hold already, so only the rest is charged now.
charge(none, _Key, {Priced, _Floor}) ->
    Priced;
charge(dropped, _Key, {Priced, Floor}) ->
    max(Priced, Floor);
charge(expired, Key, Charges) ->
    max(0, charge(dropped, Key, Charges) - held(Key)).

minimum(Model, Key, #{estimated := true, bound := Bound}, Priced) ->
    {Priced, min(held(Key), sekisho_pricing:cost_micros(Model, Bound))};
minimum(_Model, Key, #{estimated := true}, Priced) ->
    {Priced, held(Key)};
minimum(_Model, _Key, _Usage, Priced) ->
    {Priced, 0}.

held(#{spend_held_micros := Held}) when is_integer(Held), Held >= 0 -> Held;
held(_Key) -> 0.

-doc """
Write an audit entry for a charge that has committed. A failure is logged, not
raised: the charge stands either way.
""".
-spec audit(map()) -> ok.
audit(#{event := Event, virtual_key_id := KeyId} = Entry) ->
    try sekisho_audit:write(Entry) of
        {error, _} -> audit_failed(Event, KeyId, error);
        _ -> ok
    catch
        Class:_ -> audit_failed(Event, KeyId, Class)
    end.

audit_failed(Event, KeyId, Class) ->
    ?LOG_ERROR(#{
        event => audit_write_failed,
        audit_event => Event,
        virtual_key_id => KeyId,
        class => Class
    }),
    ok.
