-module(sekisho_sup).
-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    Children = [
        #{
            id => sekisho_http,
            start => {sekisho_http, start_link, []}
        },
        #{
            id => sekisho_token_cache,
            start => {sekisho_token_cache, start_link, []}
        },
        #{
            id => sekisho_ratelimit,
            start => {sekisho_ratelimit, start_link, []}
        },
        #{
            id => sekisho_audit,
            start => {sekisho_audit, start_link, []}
        }
    ],
    {ok, {#{strategy => one_for_one}, Children}}.
