-module(sekisho_admin_read_controller).
-moduledoc """
Read-only endpoints over the control-plane data so that keys, usage, and the
audit trail are queryable without touching Postgres directly - the
"compliance evidence" surface. See ADR 0006.

The three lists accept the admin token or the read token
(`SEKISHO_READ_TOKEN`). `GET /admin/audit/verify` loads the whole audit chain,
so it accepts only the admin token.

- `GET /admin/keys` - list virtual keys, **without** any secret material
  (`token_hash`/`token_salt` are never returned).
- `GET /admin/usage` - the usage ledger, filterable by `team`, `virtual_key_id`,
  `upstream_id`, `model`, `run_id`.
- `GET /admin/audit` - the audit log, filterable by `event`, `team`,
  `virtual_key_id`.

All three support `?limit=` (1..200, default 50) and `?offset=` paging, newest
first. None of these endpoints can expose a provider credential, a full virtual
key, or any request/response body - those are never persisted.
""".

-include_lib("kernel/include/logger.hrl").

-export([list_keys/1, list_usage/1, list_audit/1, verify_audit/1]).

-define(KEY_SCHEMA, sekisho_virtual_key_schema).
-define(USAGE_SCHEMA, sekisho_usage_schema).
-define(AUDIT_SCHEMA, sekisho_audit_schema).
-define(DEFAULT_LIMIT, 50).
-define(MAX_LIMIT, 200).

list_keys(Req) ->
    with_admin(Req, fun() ->
        list(?KEY_SCHEMA, [], Req, fun key_view/1)
    end).

list_usage(Req) ->
    with_admin(Req, fun() ->
        Filters = filters(Req, [team, virtual_key_id, upstream_id, model, run_id]),
        list(?USAGE_SCHEMA, Filters, Req, fun row_view/1)
    end).

verify_audit(Req) ->
    with_admin_only(Req, fun() ->
        case sekisho_audit:verify() of
            {ok, Count} ->
                {status, 200, jh(), j(#{valid => true, entries => Count})};
            {error, {tampered, Seq}} ->
                ?LOG_ERROR(#{event => audit_chain_tampered, seq => Seq}),
                {status, 200, jh(), j(#{valid => false, tampered_at_seq => Seq})};
            {error, Reason} ->
                ?LOG_ERROR(#{event => audit_verify_failed, reason => Reason}),
                {status, 500, jh(), j(#{error => ~"internal error"})}
        end
    end).

list_audit(Req) ->
    with_admin(Req, fun() ->
        Filters = filters(Req, [event, team, virtual_key_id]),
        list(?AUDIT_SCHEMA, Filters, Req, fun row_view/1)
    end).

list(Schema, Filters, Req, View) ->
    {Limit, Offset} = paging(Req),
    Q0 = kura_query:from(Schema),
    Q1 = apply_filters(Q0, Filters),
    Q2 = kura_query:order_by(Q1, [{inserted_at, desc}, {id, desc}]),
    Q3 = kura_query:offset(kura_query:limit(Q2, Limit), Offset),
    case sekisho_repo:all(Q3) of
        {ok, Rows} ->
            {status, 200, jh(),
                j(#{
                    data => [View(R) || R <- Rows],
                    limit => Limit,
                    offset => Offset,
                    count => length(Rows)
                })};
        {error, Reason} ->
            ?LOG_ERROR(#{event => admin_read_failed, schema => Schema, reason => Reason}),
            {status, 500, jh(), j(#{error => ~"internal error"})}
    end.

apply_filters(Q, []) ->
    Q;
apply_filters(Q, [{Field, Value} | Rest]) ->
    apply_filters(kura_query:where(Q, {Field, '=', Value}), Rest).

%% Keys: an allowlist, so a secret column added later is never returned.
key_view(Row) ->
    jsonable(
        maps:with(
            [
                id,
                team,
                upstream_id,
                budget_tokens,
                spent_tokens,
                enabled,
                expires_at,
                rpm_limit,
                tpm_limit,
                cost_limit_micros,
                daily_cost_limit_micros,
                run_cost_limit_micros,
                spent_cost_micros,
                require_run_id,
                inserted_at,
                updated_at
            ],
            Row
        )
    ).

row_view(Row) ->
    jsonable(Row).

jsonable(Map) ->
    maps:map(fun(_K, V) -> value(V) end, Map).

value(undefined) ->
    null;
value({{Y, Mo, D}, {H, Mi, S}}) when is_integer(Y), is_integer(Mo), is_integer(D) ->
    iolist_to_binary(
        io_lib:format("~4..0w-~2..0w-~2..0wT~2..0w:~2..0w:~2..0wZ", [Y, Mo, D, H, Mi, S])
    );
value(V) when is_map(V) ->
    jsonable(V);
value(V) when is_list(V) ->
    [value(E) || E <- V];
value(V) ->
    V.

filters(Req, Allowed) ->
    Qs = cowboy_req:parse_qs(Req),
    [{F, V} || F <- Allowed, {K, V} <- Qs, K =:= atom_to_binary(F), is_binary(V), V =/= <<>>].

paging(Req) ->
    Qs = cowboy_req:parse_qs(Req),
    Limit = clamp(int(proplists:get_value(~"limit", Qs), ?DEFAULT_LIMIT), 1, ?MAX_LIMIT),
    Offset = max(0, int(proplists:get_value(~"offset", Qs), 0)),
    {Limit, Offset}.

int(undefined, Default) ->
    Default;
int(Bin, Default) when is_binary(Bin) ->
    try
        binary_to_integer(Bin)
    catch
        _:_ -> Default
    end.

clamp(N, Lo, _Hi) when N < Lo -> Lo;
clamp(N, _Lo, Hi) when N > Hi -> Hi;
clamp(N, _Lo, _Hi) -> N.

with_admin(Req, Fun) ->
    case sekisho_admin_auth:readable(Req) of
        true -> Fun();
        false -> {status, 401, jh(), j(#{error => ~"unauthorized"})}
    end.

with_admin_only(Req, Fun) ->
    case sekisho_admin_auth:authorised(Req) of
        true -> Fun();
        false -> {status, 401, jh(), j(#{error => ~"unauthorized"})}
    end.

jh() -> #{~"content-type" => ~"application/json"}.
j(Map) -> iolist_to_binary(json:encode(Map)).
