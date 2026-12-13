-module(sekisho_admin_auth).
-moduledoc """
Shared admin bearer-token check, compared constant-time against
`SEKISHO_ADMIN_TOKEN`. Used by every admin endpoint. An empty or unset
`SEKISHO_ADMIN_TOKEN` denies all access.
""".

-export([authorised/1]).

-doc "True if the request carries the configured admin bearer token.".
-spec authorised(cowboy_req:req()) -> boolean().
authorised(Req) ->
    Expected = list_to_binary(os:getenv("SEKISHO_ADMIN_TOKEN", "")),
    case cowboy_req:header(~"authorization", Req) of
        <<"Bearer ", Token/binary>> when byte_size(Expected) > 0 -> constant_eq(Token, Expected);
        _ -> false
    end.

%% Hashing first gives equal-length inputs, so the comparison time does not
%% depend on the length of the expected token.
constant_eq(A, B) ->
    crypto:hash_equals(crypto:hash(sha256, A), crypto:hash(sha256, B)).
