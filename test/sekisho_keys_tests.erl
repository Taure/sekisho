-module(sekisho_keys_tests).
-include_lib("eunit/include/eunit.hrl").

parse_valid_test() ->
    ?assertEqual(
        {ok, ~"abc123", ~"deadbeef"},
        sekisho_keys:parse_token(~"sk-sekisho-abc123-deadbeef")
    ).

parse_rejects_foreign_prefix_test() ->
    ?assertEqual(error, sekisho_keys:parse_token(~"sk-ant-abc-def")).

parse_rejects_short_test() ->
    ?assertEqual(error, sekisho_keys:parse_token(~"sk-sekisho")).

hash_is_deterministic_test() ->
    Salt = crypto:strong_rand_bytes(16),
    Secret = crypto:strong_rand_bytes(32),
    ?assertEqual(sekisho_keys:hash_secret(Salt, Secret), sekisho_keys:hash_secret(Salt, Secret)).

hash_varies_by_salt_test() ->
    Secret = crypto:strong_rand_bytes(32),
    ?assertNotEqual(
        sekisho_keys:hash_secret(crypto:strong_rand_bytes(16), Secret),
        sekisho_keys:hash_secret(crypto:strong_rand_bytes(16), Secret)
    ).

decode_hex_rejects_non_hex_test() ->
    ?assertEqual(error, sekisho_keys:decode_hex(~"zz")),
    ?assertEqual(error, sekisho_keys:decode_hex(~"abc")),
    ?assertEqual({ok, <<222, 173, 190, 239>>}, sekisho_keys:decode_hex(~"deadbeef")).

%% A malformed (non-hex) secret must return {error, invalid} (401), never crash
%% the request (500). The malformed secret is rejected before any database
%% lookup, so the result is identical whether or not the key id exists - this
%% closes the 500-vs-401 real-id oracle.
verify_rejects_non_hex_secret_test() ->
    ?assertEqual({error, invalid}, sekisho_keys:verify(~"sk-sekisho-deadbeef-zz")),
    ?assertEqual({error, invalid}, sekisho_keys:verify(~"sk-sekisho-deadbeef-abc")).

expired_never_when_undefined_test() ->
    ?assertEqual(false, sekisho_keys:expired(undefined, {{2026, 6, 1}, {0, 0, 0}})).

expired_true_when_past_test() ->
    ?assert(sekisho_keys:expired({{2026, 1, 1}, {0, 0, 0}}, {{2026, 6, 1}, {0, 0, 0}})).

expired_true_at_exact_instant_test() ->
    Now = {{2026, 6, 1}, {12, 0, 0}},
    ?assert(sekisho_keys:expired(Now, Now)).

expired_false_when_future_test() ->
    ?assertNot(sekisho_keys:expired({{2027, 1, 1}, {0, 0, 0}}, {{2026, 6, 1}, {0, 0, 0}})).
