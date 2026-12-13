-module(sekisho_admin_controller).
-moduledoc """
Admin endpoints to register upstreams and issue virtual keys. Guarded by a
bearer token compared against `SEKISHO_ADMIN_TOKEN` (constant-time). The issued
virtual key is returned once; provider credentials are write-only (never read
back).
""".

-include_lib("kernel/include/logger.hrl").

-export([create_upstream/1, issue_key/1, revoke_key/1]).

create_upstream(Req) ->
    with_admin(Req, fun(Body) ->
        #{
            ~"name" := Name,
            ~"format" := Format,
            ~"base_url" := BaseUrl,
            ~"auth_mode" := AuthMode,
            ~"credential" := Credential
        } = Body,
        case
            sekisho_upstreams:create(#{
                name => Name,
                format => Format,
                base_url => BaseUrl,
                auth_mode => AuthMode,
                credential => Credential
            })
        of
            {ok, Id} ->
                {status, 201, jh(), j(#{id => Id})};
            {error, invalid_base_url} ->
                {status, 400, jh(), j(#{error => ~"base_url must be https with a host and no userinfo"})};
            {error, Reason} ->
                ?LOG_ERROR(#{event => create_upstream_failed, reason => Reason}),
                {status, 500, jh(), j(#{error => ~"internal error"})}
        end
    end).

issue_key(Req) ->
    with_admin(Req, fun(Body) ->
        Team = maps:get(~"team", Body),
        UpstreamId = maps:get(~"upstream_id", Body),
        Budget =
            case maps:get(~"budget_tokens", Body, null) of
                null -> infinity;
                N when is_integer(N) -> N
            end,
        Opts = maps:merge(
            expiry_opts(maps:get(~"expires_at", Body, null)),
            limit_opts(Body)
        ),
        case sekisho_keys:issue(Team, UpstreamId, Budget, Opts) of
            {ok, #{id := Id, token := Token}} ->
                _ = sekisho_audit:write(#{
                    event => ~"key_issued", virtual_key_id => Id, team => Team
                }),
                {status, 201, jh(), j(#{id => Id, token => Token})};
            {error, Reason} ->
                ?LOG_ERROR(#{event => issue_key_failed, reason => Reason}),
                {status, 500, jh(), j(#{error => ~"internal error"})}
        end
    end).

revoke_key(Req) ->
    case sekisho_admin_auth:authorised(Req) of
        true ->
            case maps:get(~"id", maps:get(bindings, Req, #{}), undefined) of
                Id when is_binary(Id), byte_size(Id) > 0 -> do_revoke(Id);
                _ -> {status, 400, jh(), j(#{error => ~"bad request"})}
            end;
        false ->
            {status, 401, jh(), j(#{error => ~"unauthorized"})}
    end.

do_revoke(Id) ->
    case sekisho_keys:revoke(Id) of
        ok ->
            _ = sekisho_audit:write(#{event => ~"key_revoked", virtual_key_id => Id}),
            {status, 200, jh(), j(#{id => Id, enabled => false})};
        {error, Reason} ->
            ?LOG_ERROR(#{event => revoke_key_failed, reason => Reason}),
            {status, 500, jh(), j(#{error => ~"internal error"})}
    end.

limit_opts(Body) ->
    L0 = limit_opt(#{}, rpm_limit, maps:get(~"rpm_limit", Body, null)),
    L1 = limit_opt(L0, tpm_limit, maps:get(~"tpm_limit", Body, null)),
    L2 = limit_opt(L1, cost_limit_micros, maps:get(~"cost_limit_micros", Body, null)),
    L3 = limit_opt(L2, daily_cost_limit_micros, maps:get(~"daily_cost_limit_micros", Body, null)),
    L4 = limit_opt(L3, run_cost_limit_micros, maps:get(~"run_cost_limit_micros", Body, null)),
    case maps:get(~"require_run_id", Body, null) of
        null -> L4;
        Flag when is_boolean(Flag) -> L4#{require_run_id => Flag};
        _ -> error(bad_require_run_id)
    end.

limit_opt(Opts, _Field, null) -> Opts;
limit_opt(Opts, Field, N) when is_integer(N), N >= 0 -> Opts#{Field => N};
limit_opt(_Opts, _Field, _Other) -> error(bad_limit).

expiry_opts(null) ->
    #{};
expiry_opts(Bin) when is_binary(Bin) ->
    case parse_iso8601(Bin) of
        {ok, Dt} -> #{expires_at => Dt};
        error -> error(bad_expires_at)
    end.

parse_iso8601(Bin) ->
    try
        <<Y:4/binary, "-", Mo:2/binary, "-", D:2/binary, "T", H:2/binary, ":", Mi:2/binary, ":",
            S:2/binary, _/binary>> = Bin,
        {ok, {
            {bin_int(Y), bin_int(Mo), bin_int(D)},
            {bin_int(H), bin_int(Mi), bin_int(S)}
        }}
    catch
        _:_ -> error
    end.

bin_int(B) -> binary_to_integer(B).

with_admin(Req0, Fun) ->
    case sekisho_admin_auth:authorised(Req0) of
        true ->
            {ok, Body, _Req1} = cowboy_req:read_body(Req0),
            try
                Fun(json:decode(Body))
            catch
                _:_ -> {status, 400, jh(), j(#{error => ~"bad request"})}
            end;
        false ->
            {status, 401, jh(), j(#{error => ~"unauthorized"})}
    end.

jh() -> #{~"content-type" => ~"application/json"}.
j(Map) -> iolist_to_binary(json:encode(Map)).
