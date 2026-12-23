-module(sekisho_http).
-moduledoc """
Outbound HTTP. Every call that carries a provider credential or mints a GCP
token goes through `request/3`, on sekisho's own `httpc` profile, and verifies
the server certificate - otherwise a MITM harvests the secret in transit.

This process owns the profile. When `HTTPS_PROXY` is set it applies the proxy
when the profile starts, so a restarted profile is never left without it: the
profile's manager is linked to this process, and if either dies the supervisor
starts both again. See ADR 0016.
""".

-behaviour(gen_server).

-export([start_link/0, request/3, cancel_request/1]).
-export([ssl_opts/0, proxy_config/0, proxy_options/1, routable/2]).
-export([init/1, handle_call/3, handle_cast/2]).

-define(PROFILE, {?MODULE, profile}).
-define(ROUTE, {?MODULE, route}).

%% The `NO_PROXY` hosts sent direct; read back from a persistent term.
-type route() :: direct | {proxied, [term()]}.

-doc "TLS options enforcing peer + hostname verification against the OS CA store.".
-spec ssl_opts() -> [ssl:tls_client_option()].
ssl_opts() ->
    [
        {verify, verify_peer},
        {cacerts, public_key:cacerts_get()},
        {depth, 99},
        {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}
    ].

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

init([]) ->
    _ = inets:start(),
    _ = ssl:start(),
    ok = previous_stopped(),
    case proxy_config() of
        {ok, Opts} ->
            {ok, Pid} = inets:start(httpc, [{profile, sekisho}], stand_alone),
            ok = set_options(Opts, Pid),
            persistent_term:put(?PROFILE, Pid),
            persistent_term:put(?ROUTE, routing(Opts)),
            {ok, Pid};
        {error, _} = Err ->
            {stop, Err}
    end.

%% A stand-alone manager names its tables after the profile, so the previous
%% one must be gone before a new one starts. It exits with its owner; this only
%% waits for that, killing it if it has not.
previous_stopped() ->
    case persistent_term:get(?PROFILE, undefined) of
        Old when is_pid(Old) ->
            Ref = monitor(process, Old),
            exit(Old, kill),
            receive
                {'DOWN', Ref, process, Old, _} -> ok
            after 5000 -> exit(previous_http_profile_alive)
            end;
        _ ->
            ok
    end.

set_options([], _Pid) -> ok;
set_options(Opts, Pid) -> httpc:set_options(Opts, Pid).

routing([{https_proxy, {_, NoProxy}}]) -> {proxied, NoProxy};
routing([]) -> direct.

handle_call(_Request, _From, Pid) ->
    {reply, {error, unknown_call}, Pid}.

handle_cast(_Msg, Pid) ->
    {noreply, Pid}.

-doc """
POST `Request` on sekisho's profile. While a proxy is set, a URL that cannot be
verified through the tunnel is refused with `{error, untunnelable_host}`
(see `routable/2`). If the profile is restarting the call fails; it never goes
out another way.
""".
-spec request(
    {string(), [{string(), string()}], string(), iodata()},
    [{timeout, timeout()} | {ssl, [ssl:tls_client_option()]}],
    [{body_format, binary} | {sync, boolean()} | {stream, self}]
) -> {ok, term()} | {error, term()}.
request({Url, _, _, _} = Request, HttpOpts, Opts) ->
    case routable(Url, route()) of
        true ->
            try
                httpc:request(post, Request, HttpOpts, Opts, profile())
            catch
                %% Only a manager that was not running proves nothing was sent:
                %% one killed mid-call may leave the request's handler running.
                exit:{noproc, _} -> {error, http_client_unavailable};
                exit:no_http_profile -> {error, http_client_unavailable};
                exit:_ -> {error, http_client_failed}
            end;
        false ->
            {error, untunnelable_host}
    end.

-spec cancel_request(reference()) -> ok.
cancel_request(ReqId) ->
    try
        _ = httpc:cancel_request(ReqId, profile()),
        ok
    catch
        exit:_ -> ok
    end.

-spec route() -> route().
route() ->
    case persistent_term:get(?ROUTE, direct) of
        {proxied, NoProxy} when is_list(NoProxy) -> {proxied, NoProxy};
        _ -> direct
    end.

%% Before the owner has started there is no profile, and the call fails.
-spec profile() -> pid().
profile() ->
    case persistent_term:get(?PROFILE, undefined) of
        Pid when is_pid(Pid) -> Pid;
        _ -> exit(no_http_profile)
    end.

-doc """
Whether `Url` may be requested under `Route`. Through a proxy only an `https`
URL whose host is a DNS name is sent: `httpc` sends SNI only for such a host,
and without it the certificate is checked against the proxy's address, not the
upstream's. A host listed exactly in `NO_PROXY` goes direct and is not limited.
""".
-spec routable(string(), route()) -> boolean().
routable(_Url, direct) ->
    true;
routable(Url, {proxied, NoProxy}) ->
    case uri_string:parse(Url) of
        #{scheme := Scheme, host := Host} ->
            lists:member(Host, NoProxy) orelse
                (string:equal(Scheme, "https", true) andalso inet_parse:domain(Host));
        _ ->
            false
    end.

-doc """
The proxy options from the environment: `HTTPS_PROXY` (or `https_proxy`) and
`NO_PROXY` (or `no_proxy`). Every outbound call is HTTPS, so `HTTP_PROXY` is not
read. A malformed value refuses to boot.
""".
-spec proxy_config() ->
    {ok, [{https_proxy, {{string(), inet:port_number()}, [string()]}}]}
    | {error, {bad_proxy, binary()}}.
proxy_config() ->
    Env =
        #{
            Name => Value
         || Name <- ["HTTPS_PROXY", "https_proxy", "NO_PROXY", "no_proxy"],
            Value <- [os:getenv(Name)],
            Value =/= false
        },
    proxy_options(Env).

-doc """
`httpc` proxy options from environment variables, uppercase names first. A
proxy is `http://host:port`, optionally with a trailing `/`: no credentials,
path, query or other scheme, since a credential in an environment variable ends
up in crash reports. The host is a name or an IPv4 address: `httpc` connects
over IPv4.

A `NO_PROXY` entry is a host name matched exactly, `.domain` matching the
domain's subdomains (not the domain itself), or an IP address matched as a
prefix. Any other entry (`*`, a CIDR range, `host:port`) is refused, since
`httpc` would silently match nothing with it.
""".
-spec proxy_options(#{string() => string()}) ->
    {ok, [{https_proxy, {{string(), inet:port_number()}, [string()]}}]}
    | {error, {bad_proxy, binary()}}.
proxy_options(Env) ->
    case proxy(var(Env, "HTTPS_PROXY", "https_proxy")) of
        none ->
            {ok, []};
        {ok, HostPort} ->
            case no_proxy(var(Env, "NO_PROXY", "no_proxy")) of
                {ok, NoProxy} -> {ok, [{https_proxy, {HostPort, NoProxy}}]};
                error -> {error, {bad_proxy, ~"NO_PROXY"}}
            end;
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
            case string:equal(Scheme, "http", true) andalso host(Host) of
                true -> {ok, {Host, Port}};
                false -> error
            end;
        _ ->
            error
    end.

host(Host) ->
    inet_parse:domain(Host) orelse element(1, inet:parse_ipv4strict_address(Host)) =:= ok.

no_proxy(List) ->
    Entries = [entry(E) || E0 <- string:split(List, ",", all), E <- [string:trim(E0)], E =/= ""],
    case lists:member(error, Entries) of
        true -> error;
        false -> {ok, [E || {ok, E} <- Entries]}
    end.

%% httpc matches a `*.`-prefixed entry as a plain suffix, so keeping the dot
%% matches subdomains only: `.svc.local` does not match `evilsvc.local`.
entry("." ++ Domain = Dotted) ->
    case inet_parse:domain(Domain) of
        true -> {ok, "*." ++ Dotted};
        false -> error
    end;
entry(Host) ->
    case host(Host) of
        true -> {ok, Host};
        false -> error
    end.
