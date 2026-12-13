-module(sekisho_http_tests).

-include_lib("eunit/include/eunit.hrl").

opts(Env) ->
    sekisho_http:proxy_options(Env).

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
    NoProxy = ["localhost", "*..svc.cluster.local", "10.43.0.1"],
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
            "http://[::1]",
            "not a url"
        ]
    ].

uppercase_scheme_test() ->
    ?assertEqual(
        {ok, [{https_proxy, {{"p", 3128}, []}}]}, opts(#{"HTTPS_PROXY" => "HTTP://p:3128"})
    ).

lowercase_fallback_test() ->
    ?assertEqual(
        {ok, [{https_proxy, {{"p", 3128}, ["h"]}}]},
        opts(#{"https_proxy" => "http://p:3128", "no_proxy" => "h"})
    ),
    ?assertEqual(
        {ok, [{https_proxy, {{"u", 1}, []}}]},
        opts(#{"HTTPS_PROXY" => "http://u:1", "https_proxy" => "http://l:2"})
    ).

proxy_config_refuses_test() ->
    os:putenv("HTTPS_PROXY", "http://user:secret@p:3128"),
    try
        ?assertEqual({error, {bad_proxy, ~"HTTPS_PROXY"}}, sekisho_http:proxy_config())
    after
        os:unsetenv("HTTPS_PROXY")
    end.

bad_no_proxy_test() ->
    [
        ?assertEqual(
            {error, {bad_proxy, ~"NO_PROXY"}},
            opts(#{"HTTPS_PROXY" => "http://p:3128", "NO_PROXY" => "localhost," ++ Bad})
        )
     || Bad <- ["*", "10.0.0.0/8", "host:443", ".", "..x", "a b"]
    ].

ipv6_proxy_refused_test() ->
    ?assertEqual(
        {error, {bad_proxy, ~"HTTPS_PROXY"}}, opts(#{"HTTPS_PROXY" => "http://[::1]:3128"})
    ).

%% Through a proxy only https to a DNS name is sent: without SNI the
%% certificate would be checked against the proxy's address.
routable_test() ->
    Route = {proxied, ["10.43.0.1"]},
    ?assert(sekisho_http:routable("https://api.mistral.ai/v1", Route)),
    ?assert(sekisho_http:routable("HTTPS://api.mistral.ai/v1", Route)),
    ?assert(sekisho_http:routable("https://10.43.0.1/v1", Route)),
    [
        ?assertNot(sekisho_http:routable(Url, Route))
     || Url <- [
            "https://203.0.113.9/v1",
            "https://[2001:db8::1]/v1",
            "https://api.openai.com./v1",
            "http://api.mistral.ai/v1",
            "https://10.43.0.12/v1",
            "not a url"
        ]
    ],
    ?assert(sekisho_http:routable("http://203.0.113.9/v1", direct)).
