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
is set, for deployments whose only way out is a proxy. `NO_PROXY` (or
`no_proxy`) lists hosts reached directly. Every outbound call is HTTPS, so
`HTTP_PROXY` is not read. Called once at boot; a malformed value refuses to
boot. See ADR 0016.
""".
-spec configure_proxy() -> ok | {error, {bad_proxy, binary()}}.
configure_proxy() ->
    Env =
        #{
            Name => Value
         || Name <- ["HTTPS_PROXY", "https_proxy", "NO_PROXY", "no_proxy"],
            Value <- [os:getenv(Name)],
            Value =/= false
        },
    case proxy_options(Env) of
        {ok, []} -> ok;
        {ok, Opts} -> set_options(Opts);
        {error, _} = Err -> Err
    end.

set_options(Opts) ->
    case httpc:set_options(Opts) of
        ok -> ok;
        {error, _} -> {error, {bad_proxy, ~"HTTPS_PROXY"}}
    end.

-doc """
`httpc` proxy options from environment variables, uppercase names first. A
proxy is `http://host:port`, optionally with a trailing `/`: no credentials,
path, query or other scheme, since a credential in an environment variable ends
up in crash reports.

A `NO_PROXY` entry is a host name matched exactly, `.domain` matching the
domain's subdomains (not the domain itself), or an IP address matched as a
prefix. `*` and CIDR ranges match nothing.
""".
-spec proxy_options(#{string() => string()}) ->
    {ok, [{https_proxy, {{string(), inet:port_number()}, [string()]}}]}
    | {error, {bad_proxy, binary()}}.
proxy_options(Env) ->
    case proxy(var(Env, "HTTPS_PROXY", "https_proxy")) of
        none ->
            {ok, []};
        {ok, HostPort} ->
            {ok, [{https_proxy, {HostPort, no_proxy(var(Env, "NO_PROXY", "no_proxy"))}}]};
        error ->
            {error, {bad_proxy, ~"HTTPS_PROXY"}}
    end.

var(Env, Upper, Lower) ->
    maps:get(Upper, Env, maps:get(Lower, Env, "")).

proxy("") ->
    none;
proxy(Url) ->
    case uri_string:parse(Url) of
        #{scheme := Scheme, host := [_ | _] = Host, port := Port, path := Path} = Parts when
            is_integer(Port),
            Port > 0,
            Port < 65536,
            (Path =:= "" orelse Path =:= "/"),
            not is_map_key(userinfo, Parts),
            not is_map_key(query, Parts),
            not is_map_key(fragment, Parts)
        ->
            case string:lowercase(Scheme) of
                "http" -> {ok, {Host, Port}};
                _ -> error
            end;
        _ ->
            error
    end.

no_proxy(List) ->
    [domain(E) || E0 <- string:split(List, ",", all), E <- [string:trim(E0)], E =/= ""].

%% httpc matches a `*.`-prefixed entry as a plain suffix, so keeping the dot
%% matches subdomains only: `.svc.local` does not match `evilsvc.local`.
domain("." ++ _ = Domain) -> "*." ++ Domain;
domain(Host) -> Host.
