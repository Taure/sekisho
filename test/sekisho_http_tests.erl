-module(sekisho_http_tests).

-include_lib("eunit/include/eunit.hrl").

opts(Env) ->
    sekisho_http:proxy_options(fun(Name) -> maps:get(Name, Env, false) end).

no_proxy_set_test() ->
    ?assertEqual({ok, []}, opts(#{})),
    ?assertEqual({ok, []}, opts(#{"HTTPS_PROXY" => ""})),
    ?assertEqual({ok, []}, opts(#{"HTTP_PROXY" => "http://q:3129"})).

https_proxy_test() ->
    ?assertEqual(
        {ok, [{https_proxy, {{"10.42.0.1", 3128}, []}}]},
        opts(#{"HTTPS_PROXY" => "http://10.42.0.1:3128"})
    ),
    ?assertEqual(
        {ok, [{https_proxy, {{"proxy.internal", 8080}, []}}]},
        opts(#{"HTTPS_PROXY" => "http://proxy.internal:8080/"})
    ).

no_proxy_test() ->
    Env = #{
        "HTTPS_PROXY" => "http://p:3128",
        "NO_PROXY" => "localhost, .svc.cluster.local,,10.43.0.1 "
    },
    NoProxy = ["localhost", "*.svc.cluster.local", "10.43.0.1"],
    ?assertEqual({ok, [{https_proxy, {{"p", 3128}, NoProxy}}]}, opts(Env)).

bad_https_proxy_test() ->
    [
        ?assertEqual({error, {bad_proxy, ~"HTTPS_PROXY"}}, opts(#{"HTTPS_PROXY" => Bad}))
     || Bad <- [
            "10.42.0.1:3128",
            "https://p:3128",
            "socks5://p:1080",
            "http://user:pass@p:3128",
            "http://p:3128/path",
            "http://p:3128?x=1",
            "http://p:3128#f",
            "http://:3128",
            "http://p",
            "http://p:0",
            "http://p:70000",
            "not a url"
        ]
    ].
