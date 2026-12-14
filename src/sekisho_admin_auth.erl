-module(sekisho_admin_auth).
-moduledoc """
Shared admin bearer-token checks, compared constant-time.

`SEKISHO_ADMIN_TOKEN` guards every admin endpoint. `SEKISHO_READ_TOKEN`, if
set, also opens the read-only list endpoints, so a dashboard or status job can
read spend without being able to issue or revoke keys. An empty or unset token
denies all access, and a read token shorter than 32 bytes opens nothing.
""".

-export([authorised/1, readable/1]).

-doc "True if the request carries the configured admin bearer token.".
-spec authorised(cowboy_req:req()) -> boolean().
authorised(Req) ->
    matches(Req, "SEKISHO_ADMIN_TOKEN").

-doc "True if the request carries the admin token or the read token.".
-spec readable(cowboy_req:req()) -> boolean().
readable(Req) ->
    authorised(Req) orelse matches(Req, "SEKISHO_READ_TOKEN", 32).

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
