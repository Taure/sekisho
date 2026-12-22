-module(sekisho_app).
-behaviour(application).

-include_lib("kernel/include/logger.hrl").

-export([start/2, prep_stop/1, stop/1]).
-export([db_tls/1]).

start(_StartType, _StartArgs) ->
    case db_tls(kura_repo:config(sekisho_repo)) of
        ok ->
            ok = sekisho_spend:check_config(),
            ok = sekisho_pricing:check_config(),
            ok = sekisho_gateway:check_config(),
            case sekisho_admin_auth:check_config() of
                ok -> start_with_proxy();
                {error, _} = Err -> Err
            end;
        {error, _} = Err ->
            ?LOG_ERROR(#{event => db_ca_file_unusable, variable => ~"SEKISHO_DB_CA_FILE"}),
            Err
    end.

%% Only the variable's name is logged: a proxy URL can carry a credential.
start_with_proxy() ->
    case sekisho_http:proxy_config() of
        {ok, _} ->
            ok = run_migrations(),
            sekisho_sup:start_link();
        {error, {bad_proxy, Variable}} = Err ->
            ?LOG_ERROR(#{event => proxy_unusable, variable => Variable}),
            Err
    end.

%% OTP stops sekisho before nova, so without this its tree is gone while Nova still
%% accepts requests. Only on node shutdown: `nova:drain/0` leaves the listeners
%% stopped, which would break a suite that stops and restarts sekisho.
-spec prep_stop(term()) -> term().
prep_stop(State) ->
    case init:get_status() of
        {stopping, _} -> ok = nova:drain();
        _ -> ok
    end,
    State.

stop(_State) ->
    ok.

run_migrations() ->
    case kura_migrator:migrate(sekisho_repo) of
        {ok, Applied} ->
            ?LOG_INFO(#{event => migrations_applied, count => length(Applied)});
        {error, Reason} ->
            %% Don't block boot: liveness endpoints stay up and the failure is
            %% visible. Data paths fail loudly until the database is reachable.
            ?LOG_ERROR(#{event => migration_failed, reason => Reason})
    end,
    ok.

-doc """
Refuse to boot with Postgres TLS on and a CA file that is unset, empty or
unreadable, before migrations run.
""".
-spec db_tls(map()) -> ok | {error, {db_ca_file, empty | unreadable}}.
db_tls(#{ssl := true, ssl_options := Opts}) when is_list(Opts) ->
    case lists:keyfind(cacertfile, 1, Opts) of
        {cacertfile, Path} -> ca_file(Path);
        false -> ok
    end;
db_tls(_Repo) ->
    ok.

ca_file(Path) when Path =:= ""; Path =:= <<>> ->
    {error, {db_ca_file, empty}};
ca_file(Path) ->
    case file:read_file(Path) of
        {ok, <<_, _/binary>>} -> ok;
        {ok, <<>>} -> {error, {db_ca_file, empty}};
        {error, _} -> {error, {db_ca_file, unreadable}}
    end.
