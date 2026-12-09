-module(sekisho_db_transport_tests).

-include_lib("eunit/include/eunit.hrl").

prod_requires_tls_and_scram_test() ->
    Repo = repo("config/prod_sys.config.src"),
    ?assertMatch(
        #{ssl := true, channel_binding := require, auth := [scram_sha_256]},
        Repo
    ),
    #{ssl_options := [_ | _] = Ssl} = Repo,
    ?assertEqual("${SEKISHO_DB_CA_FILE}", proplists:get_value(cacertfile, Ssl)),
    ?assertNot(lists:member({verify, verify_none}, Ssl)).

prod_tls_reaches_driver_test() ->
    {ok, Conn} = kura_pool_minato:connection(repo("config/prod_sys.config.src")),
    ?assertMatch(#{ssl := true, channel_binding := require, auth := [scram_sha_256]}, Conn),
    #{ssl_options := Ssl} = Conn,
    ?assertEqual("${SEKISHO_DB_CA_FILE}", proplists:get_value(cacertfile, Ssl)).

dev_stays_local_test() ->
    ?assertNot(maps:is_key(ssl, repo("config/dev_sys.config.src"))).

repo(File) ->
    {kura, [_ | _] = Kura} = lists:keyfind(kura, 1, consult(File)),
    #{sekisho_repo := #{} = Repo} = proplists:get_value(repos, Kura),
    Repo.

consult(File) ->
    {ok, Bin} = file:read_file(File),
    Text = re:replace(Bin, ~"(?<!\")\\$\\{[A-Z_]+\\}(?!\")", ~"5432", [global, {return, list}]),
    {ok, Tokens, _} = erl_scan:string(Text),
    {ok, [_ | _] = Terms} = erl_parse:parse_term(Tokens),
    Terms.
