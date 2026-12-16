-module(sekisho_admin_auth).
-moduledoc """
Shared admin bearer-token checks, compared constant-time.

`SEKISHO_ADMIN_TOKEN` guards every admin endpoint. `SEKISHO_READ_TOKEN`, if
set, also opens the read-only list endpoints, so a dashboard or status job can
read spend without being able to issue or revoke keys. An empty or unset token
denies all access. Either token must be at least 32 bytes, because failed
attempts are not limited: a shorter read token opens nothing, and a shorter
admin token stops the gateway from booting.
""".

-include_lib("kernel/include/logger.hrl").

-export([authorised/1, readable/1, check_config/0]).

-define(MIN_BYTES, 32).

-doc "True if the request carries the configured admin bearer token.".
-spec authorised(cowboy_req:req()) -> boolean().
authorised(Req) ->
    matches(Req, "SEKISHO_ADMIN_TOKEN", ?MIN_BYTES).

-doc "True if the request carries the admin token or the read token.".
-spec readable(cowboy_req:req()) -> boolean().
readable(Req) ->
    authorised(Req) orelse matches(Req, "SEKISHO_READ_TOKEN", ?MIN_BYTES).

-doc """
Checked at boot. `SEKISHO_ADMIN_TOKEN` set but under 32 bytes is an error, and
the gateway does not start. `SEKISHO_READ_TOKEN` set but under 32 bytes is a
warning: it opens nothing, and its 401s would otherwise look like a wrong token.
""".
-spec check_config() -> ok | {error, admin_token_too_short}.
check_config() ->
    case length(os:getenv("SEKISHO_READ_TOKEN", "")) of
        0 -> ok;
        R when R < ?MIN_BYTES -> ?LOG_WARNING(#{event => read_token_too_short});
        _ -> ok
    end,
    case length(os:getenv("SEKISHO_ADMIN_TOKEN", "")) of
        0 ->
            ok;
        A when A < ?MIN_BYTES ->
            ?LOG_ERROR(#{event => admin_token_too_short, variable => ~"SEKISHO_ADMIN_TOKEN"}),
            {error, admin_token_too_short};
        _ ->
            ok
    end.

matches(Req, Var, MinBytes) ->
    Expected = list_to_binary(os:getenv(Var, "")),
    case cowboy_req:header(~"authorization", Req) of
        <<"Bearer ", Token/binary>> when byte_size(Expected) >= MinBytes ->
            constant_eq(Token, Expected);
        _ ->
            false
    end.

%% Hashing first gives equal-length inputs, so the comparison time does not
%% depend on the length of the expected token.
constant_eq(A, B) ->
    crypto:hash_equals(crypto:hash(sha256, A), crypto:hash(sha256, B)).
