-module(sekisho_http).
-moduledoc """
Shared outbound HTTP settings. Every call that carries a provider credential or
mints a GCP token must verify the server certificate - otherwise a MITM harvests
the secret in transit.
""".

-export([ssl_opts/0, configure_proxy/0, proxy_options/1]).

-doc "TLS options enforcing peer + hostname verification against the OS CA store.".
-spec ssl_opts() -> [ssl:tls_client_option()].
ssl_opts() ->
    [
        {verify, verify_peer},
        {cacerts, public_key:cacerts_get()},
        {depth, 99},
        {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}
    ].

-doc """
Send outbound calls through an HTTP proxy when `HTTPS_PROXY` (or `https_proxy`)
is set, for deployments whose only way out is a proxy. `NO_PROXY` lists hosts
reached directly. Every outbound call is HTTPS, so `HTTP_PROXY` is not read.
Called once at boot; a malformed value refuses to boot. See ADR 0016.
""".
-spec configure_proxy() -> ok | {error, {bad_proxy, binary()}}.
configure_proxy() ->
    case proxy_options(fun env/1) of
        {ok, []} -> ok;
        {ok, Opts} -> httpc:set_options(Opts);
        {error, _} = Err -> Err
    end.

-doc """
`httpc` proxy options from the environment, read through `Get`. A proxy is
`http://host:port`, optionally with a trailing `/`: no credentials, path, query
or other scheme, since a credential in an environment variable ends up in crash
reports. `NO_PROXY` entries starting with `.` match the domain's subdomains.
""".
-spec proxy_options(fun((string()) -> string() | false)) ->
    {ok, [{https_proxy, {{string(), inet:port_number()}, [string()]}}]}
    | {error, {bad_proxy, binary()}}.
proxy_options(Get) ->
    case proxy(Get("HTTPS_PROXY")) of
        none -> {ok, []};
        {ok, HostPort} -> {ok, [{https_proxy, {HostPort, no_proxy(Get("NO_PROXY"))}}]};
        error -> {error, {bad_proxy, ~"HTTPS_PROXY"}}
    end.

env(Name) ->
    case os:getenv(Name) of
        false -> os:getenv(string:lowercase(Name));
        Value -> Value
    end.

proxy(false) ->
    none;
proxy("") ->
    none;
proxy(Url) ->
    case uri_string:parse(Url) of
        #{scheme := "http", host := [_ | _] = Host, port := Port, path := Path} = Parts when
            is_integer(Port), Port > 0, Port < 65536, (Path =:= "" orelse Path =:= "/")
        ->
            case maps:with([userinfo, query, fragment], Parts) of
                Extra when map_size(Extra) =:= 0 -> {ok, {Host, Port}};
                _ -> error
            end;
        _ ->
            error
    end.

no_proxy(false) ->
    [];
no_proxy(List) ->
    [domain(E) || E0 <- string:split(List, ",", all), E <- [string:trim(E0)], E =/= ""].

domain("." ++ Domain) -> "*." ++ Domain;
domain(Host) -> Host.
