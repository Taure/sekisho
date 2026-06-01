-module(sekisho_ratelimit_tests).
-include_lib("eunit/include/eunit.hrl").

setup() ->
    {ok, Pid} = sekisho_ratelimit:start_link(),
    Pid.

cleanup(Pid) ->
    gen_server:stop(Pid).

ratelimit_test_() ->
    {foreach, fun setup/0, fun cleanup/1, [
        fun rpm_unlimited/0,
        fun rpm_enforced/0,
        fun tpm_unlimited/0,
        fun tpm_enforced/0,
        fun keys_are_independent/0
    ]}.

rpm_unlimited() ->
    [?assertEqual(ok, sekisho_ratelimit:allow_request(~"k", undefined)) || _ <- lists:seq(1, 100)].

rpm_enforced() ->
    ?assertEqual(ok, sekisho_ratelimit:allow_request(~"k1", 2)),
    ?assertEqual(ok, sekisho_ratelimit:allow_request(~"k1", 2)),
    ?assertEqual({error, rate_limited}, sekisho_ratelimit:allow_request(~"k1", 2)).

tpm_unlimited() ->
    ?assertEqual(ok, sekisho_ratelimit:allow_tokens(~"k", undefined)),
    ok = sekisho_ratelimit:add_tokens(~"k", 1_000_000),
    ?assertEqual(ok, sekisho_ratelimit:allow_tokens(~"k", undefined)).

tpm_enforced() ->
    ?assertEqual(ok, sekisho_ratelimit:allow_tokens(~"k2", 100)),
    ok = sekisho_ratelimit:add_tokens(~"k2", 60),
    ?assertEqual(ok, sekisho_ratelimit:allow_tokens(~"k2", 100)),
    ok = sekisho_ratelimit:add_tokens(~"k2", 40),
    %% spent now 100 >= limit 100 -> rejected
    ?assertEqual({error, rate_limited}, sekisho_ratelimit:allow_tokens(~"k2", 100)).

keys_are_independent() ->
    ?assertEqual(ok, sekisho_ratelimit:allow_request(~"a", 1)),
    ?assertEqual({error, rate_limited}, sekisho_ratelimit:allow_request(~"a", 1)),
    ?assertEqual(ok, sekisho_ratelimit:allow_request(~"b", 1)).
