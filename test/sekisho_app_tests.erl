-module(sekisho_app_tests).

-include_lib("eunit/include/eunit.hrl").

plaintext_repo_ok_test() ->
    ?assertEqual(ok, sekisho_app:db_tls(#{host => ~"localhost"})).

tls_without_cacertfile_ok_test() ->
    ?assertEqual(ok, sekisho_app:db_tls(#{ssl => true, ssl_options => []})).

empty_ca_path_refused_test() ->
    ?assertEqual({error, {db_ca_file, empty}}, sekisho_app:db_tls(tls(""))).

missing_ca_file_refused_test() ->
    ?assertEqual(
        {error, {db_ca_file, unreadable}}, sekisho_app:db_tls(tls("/nonexistent/sekisho-ca.pem"))
    ).

empty_ca_file_refused_test() ->
    Path = temp(<<>>),
    try
        ?assertEqual({error, {db_ca_file, empty}}, sekisho_app:db_tls(tls(Path)))
    after
        file:delete(Path)
    end.

readable_ca_file_ok_test() ->
    Path = temp(~"-----BEGIN CERTIFICATE-----\n"),
    try
        ?assertEqual(ok, sekisho_app:db_tls(tls(Path)))
    after
        file:delete(Path)
    end.

tls(Path) ->
    #{ssl => true, ssl_options => [{cacertfile, Path}]}.

temp(Contents) ->
    Path = filename:join(
        filename:basedir(user_cache, "sekisho_app_tests"),
        integer_to_list(erlang:unique_integer([positive])) ++ ".pem"
    ),
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, Contents),
    Path.

prep_stop_outside_shutdown_test() ->
    ?assertEqual(state, sekisho_app:prep_stop(state)).
