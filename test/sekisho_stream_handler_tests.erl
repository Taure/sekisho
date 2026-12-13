-module(sekisho_stream_handler_tests).

-include_lib("eunit/include/eunit.hrl").

listener_runs_handler_first_test_() ->
    [
        {File, fun() -> check_middlewares(File) end}
     || File <- filelib:wildcard("config/*sys.config.src")
    ].

check_middlewares(File) ->
    {nova, [_ | _] = Nova} = lists:keyfind(nova, 1, consult(File)),
    #{middleware_handlers := Middlewares} = proplists:get_value(cowboy_configuration, Nova),
    ?assertEqual(
        [
            sekisho_stream_handler,
            nova_router,
            nova_plugin_handler,
            nova_security_handler,
            nova_handler,
            nova_plugin_handler
        ],
        Middlewares
    ).

consult(File) ->
    {ok, Bin} = file:read_file(File),
    Text = re:replace(Bin, ~"\\$\\{[A-Z_]+\\}", ~"5432", [global, {return, list}]),
    {ok, Tokens, _} = erl_scan:string(Text),
    {ok, [_ | _] = Terms} = erl_parse:parse_term(Tokens),
    Terms.
