-module(sekisho_admin_auth).
-moduledoc """
Shared admin bearer-token checks, compared constant-time.

`SEKISHO_ADMIN_TOKEN` guards every admin endpoint. `SEKISHO_READ_TOKEN`, if
set, also opens the read-only list endpoints, so a dashboard or status job can
read spend without being able to issue or revoke keys. An empty or unset token
denies all access, and a read token shorter than 32 bytes opens nothing.
""".

-include_lib("kernel/include/logger.hrl").

-export([authorised/1, readable/1, check_config/0]).

-define(READ_MIN_BYTES, 32).

-doc "True if the request carries the configured admin bearer token.".
-spec authorised(cowboy_req:req()) -> boolean().
authorised(Req) ->
    matches(Req, "SEKISHO_ADMIN_TOKEN").

-doc "True if the request carries the admin token or the read token.".
-spec readable(cowboy_req:req()) -> boolean().
readable(Req) ->
    authorised(Req) orelse matches(Req, "SEKISHO_READ_TOKEN", ?READ_MIN_BYTES).

-doc """
Warn at boot when `SEKISHO_READ_TOKEN` is set but under 32 bytes: it opens
nothing, and its 401s would otherwise look like a wrong token.
""".
-spec check_config() -> ok.
check_config() ->
    case length(os:getenv("SEKISHO_READ_TOKEN", "")) of
        0 -> ok;
        N when N < ?READ_MIN_BYTES -> ?LOG_WARNING(#{event => read_token_too_short});
        _ -> ok
    end,
    ok.

matches(Req, Var) ->
    matches(Req, Var, 1).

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
