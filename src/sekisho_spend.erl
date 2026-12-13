-module(sekisho_spend).
-moduledoc """
Spend limits in currency, checked before a request is forwarded. Amounts are
micros of the deployment's currency, the unit of the ledger's `cost_micros`
(ADR 0008). See ADR 0015.

Four limits, each optional:

- `cost_limit_micros` on a key: everything the key has spent.
- `daily_cost_limit_micros` on a key: what the key has spent since 00:00 UTC.
- `run_cost_limit_micros` on a key: what the key has spent in the request's run
  (`x-sekisho-run-id`, ADR 0014). A key with this limit requires a run ID.
- `{sekisho, [{spend_limit_micros, N}]}`: everything every key has spent.

A request is admitted only when, for every limit that applies, what is already
spent plus the request's worst-case cost stays within the limit.
""".

-export([applies/1, check/2]).

-type scope() :: key | daily | run | global.

-export_type([scope/0]).

-doc "True when any spend limit applies to requests made with `Key`.".
-spec applies(map()) -> boolean().
applies(Key) ->
    limits(Key) =/= [].

-doc """
Check every limit that applies to `Key` against a request whose worst-case cost
is `Reserve` micros. Returns the first limit the request would exceed. A
database error is returned, never treated as room to spend.
""".
-spec check(map(), non_neg_integer()) -> ok | {exceeded, scope()} | {error, term()}.
check(Key, Reserve) ->
    check(limits(Key), Key, Reserve).

check([], _Key, _Reserve) ->
    ok;
check([{Scope, Limit} | Rest], Key, Reserve) ->
    case spent(Scope, Key) of
        {ok, Spent} when Spent + Reserve =< Limit -> check(Rest, Key, Reserve);
        {ok, _Spent} -> {exceeded, Scope};
        {error, _} = Err -> Err
    end.

limits(Key) ->
    Fields = [
        {key, cost_limit_micros}, {daily, daily_cost_limit_micros}, {run, run_cost_limit_micros}
    ],
    Own = [{Scope, maps:get(Field, Key, undefined)} || {Scope, Field} <- Fields],
    Global = {global, application:get_env(sekisho, spend_limit_micros, undefined)},
    [{Scope, Limit} || {Scope, Limit} <- Own ++ [Global], is_integer(Limit), Limit >= 0].

spent(key, #{spent_cost_micros := Spent}) when is_integer(Spent) ->
    {ok, Spent};
spent(key, #{id := Id}) ->
    sum(~"SELECT spent_cost_micros FROM sekisho_virtual_keys WHERE id = $1", [Id]);
spent(daily, #{id := Id}) ->
    sum(
        ~"SELECT COALESCE(SUM(cost_micros), 0)::bigint FROM sekisho_usage_ledger WHERE virtual_key_id = $1 AND inserted_at >= date_trunc('day', now(), 'UTC')",
        [Id]
    );
spent(run, #{id := Id, run_id := RunId}) when is_binary(RunId) ->
    sum(
        ~"SELECT COALESCE(SUM(cost_micros), 0)::bigint FROM sekisho_usage_ledger WHERE virtual_key_id = $1 AND run_id = $2",
        [Id, RunId]
    );
spent(run, _Key) ->
    {error, run_id_missing};
spent(global, _Key) ->
    sum(~"SELECT COALESCE(SUM(spent_cost_micros), 0)::bigint FROM sekisho_virtual_keys", []).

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
