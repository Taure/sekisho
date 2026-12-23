-module(sekisho_ratelimit).
-moduledoc """
Per-key request- and token-rate limiting (RPM / TPM), independent of the lifetime
token budget. A leaked key can drain a lifetime budget in seconds; an RPM/TPM cap
bounds the damage per minute.

Counters live in a public ETS table owned by this gen_server (so they survive the
short-lived request processes). The hot path reads and updates ETS directly with
atomic `update_counter`, never calling the gen_server; the process only owns the
table and periodically prunes expired one-minute buckets.

Limits are per-key and optional (`undefined` = unlimited). Windows are fixed
one-minute buckets keyed by `SystemSeconds div 60`.
""".

-behaviour(gen_server).

-export([start_link/0, allow_request/2, allow_tokens/2, add_tokens/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(TABLE, sekisho_ratelimit).
-define(PRUNE_INTERVAL_MS, 120_000).

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc """
Account one request against the key's RPM limit. Returns `ok` when under the
limit (and counts the request), or `{error, rate_limited}` when the limit would
be exceeded. `undefined` means unlimited.
""".
-spec allow_request(binary(), non_neg_integer() | undefined) -> ok | {error, rate_limited}.
allow_request(_KeyId, undefined) ->
    ok;
allow_request(KeyId, Limit) when is_integer(Limit), Limit >= 0 ->
    Key = {KeyId, request, minute()},
    Count = ets:update_counter(?TABLE, Key, 1, {Key, 0}),
    case Count =< Limit of
        true -> ok;
        false -> {error, rate_limited}
    end.

-doc """
Check the key's TPM limit *before* forwarding. Returns `{error, rate_limited}`
when the tokens already spent in the current minute are at or above the limit.
Does not add tokens; call `add_tokens/2` after accounting. `undefined` means
unlimited.
""".
-spec allow_tokens(binary(), non_neg_integer() | undefined) -> ok | {error, rate_limited}.
allow_tokens(_KeyId, undefined) ->
    ok;
allow_tokens(KeyId, Limit) when is_integer(Limit), Limit >= 0 ->
    Key = {KeyId, tokens, minute()},
    Spent = ets:lookup_element(?TABLE, Key, 2, 0),
    case Spent < Limit of
        true -> ok;
        false -> {error, rate_limited}
    end.

-doc "Add tokens spent to the current minute's window (after accounting).".
-spec add_tokens(binary(), non_neg_integer()) -> ok.
add_tokens(_KeyId, 0) ->
    ok;
add_tokens(KeyId, N) when is_integer(N), N > 0 ->
    Key = {KeyId, tokens, minute()},
    _ = ets:update_counter(?TABLE, Key, N, {Key, 0}),
    ok.

init([]) ->
    ?TABLE = ets:new(?TABLE, [named_table, public, set, {write_concurrency, true}]),
    schedule_prune(),
    {ok, #{}}.

handle_call(_Msg, _From, State) ->
    {reply, ignored, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(prune, State) ->
    prune(),
    schedule_prune(),
    {noreply, State};
handle_info(_Msg, State) ->
    {noreply, State}.

minute() ->
    erlang:system_time(second) div 60.

schedule_prune() ->
    erlang:send_after(?PRUNE_INTERVAL_MS, self(), prune).

%% Drop buckets older than the current minute; only the current window is ever
%% read, so anything earlier is dead weight.
prune() ->
    Cutoff = minute(),
    Match = [{{{'_', '_', '$1'}, '_'}, [{'<', '$1', Cutoff}], [true]}],
    _ = ets:select_delete(?TABLE, Match),
    ok.
