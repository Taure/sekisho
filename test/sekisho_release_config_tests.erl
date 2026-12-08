-module(sekisho_release_config_tests).

-include_lib("eunit/include/eunit.hrl").

configs_found_test() ->
    ?assert(length(config_files()) >= 2).

repos_declare_backend_test_() ->
    [{File, fun() -> check_repos(File) end} || File <- config_files()].

check_repos(File) ->
    {kura, [_ | _] = Kura} = lists:keyfind(kura, 1, consult(File)),
    #{sekisho_repo := #{} = Repo} = proplists:get_value(repos, Kura),
    ?assertMatch(#{backend := kura_backend_postgres}, Repo),
    ?assertMatch({ok, _}, kura_pool_minato:connection(Repo)).

config_files() ->
    filelib:wildcard("config/*sys.config.src").

consult(File) ->
    {ok, Bin} = file:read_file(File),
    Text = re:replace(Bin, ~"\\$\\{[A-Z_]+\\}", ~"5432", [global, {return, list}]),
    {ok, Tokens, _} = erl_scan:string(Text),
    {ok, [_ | _] = Terms} = erl_parse:parse_term(Tokens),
    Terms.
