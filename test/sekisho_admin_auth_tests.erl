-module(sekisho_admin_auth_tests).

-include_lib("eunit/include/eunit.hrl").

req(Token) ->
    #{headers => #{~"authorization" => <<"Bearer ", Token/binary>>}}.

with_env(Admin, Read, Fun) ->
    os:putenv("SEKISHO_ADMIN_TOKEN", Admin),
    os:putenv("SEKISHO_READ_TOKEN", Read),
    try
        Fun()
    after
        os:unsetenv("SEKISHO_ADMIN_TOKEN"),
        os:unsetenv("SEKISHO_READ_TOKEN")
    end.

read_floor_test() ->
    R31 = binary:copy(~"r", 31),
    R32 = binary:copy(~"r", 32),
    with_env("admin-secret", binary_to_list(R31), fun() ->
        ?assertNot(sekisho_admin_auth:readable(req(R31)))
    end),
    with_env("admin-secret", binary_to_list(R32), fun() ->
        ?assert(sekisho_admin_auth:readable(req(R32))),
        ?assertNot(sekisho_admin_auth:authorised(req(R32)))
    end).

admin_reads_test() ->
    with_env("admin-secret", "", fun() ->
        ?assert(sekisho_admin_auth:readable(req(~"admin-secret"))),
        ?assert(sekisho_admin_auth:authorised(req(~"admin-secret")))
    end).

check_config_test() ->
    with_env("admin-secret", "short", fun() ->
        ?assertEqual(ok, sekisho_admin_auth:check_config())
    end),
    with_env("admin-secret", "", fun() -> ?assertEqual(ok, sekisho_admin_auth:check_config()) end).
