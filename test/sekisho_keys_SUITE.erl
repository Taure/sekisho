-module(sekisho_keys_SUITE).

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([
    issue_and_verify/1,
    verify_unknown_fails/1,
    issue_unlimited_budget/1,
    verify_known_id_malformed_secret/1,
    revoke_disables_key/1,
    expired_key_rejected/1,
    future_expiry_verifies/1
]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [
        issue_and_verify,
        verify_unknown_fails,
        issue_unlimited_budget,
        verify_known_id_malformed_secret,
        revoke_disables_key,
        expired_key_rejected,
        future_expiry_verifies
    ].

init_per_suite(Config) ->
    case application:ensure_all_started(sekisho) of
        {ok, _} -> Config;
        {error, Reason} -> {skip, {sekisho_start_failed, Reason}}
    end.

end_per_suite(_Config) ->
    application:stop(sekisho),
    ok.

issue_and_verify(_Config) ->
    {ok, #{id := Id, token := Token}} = sekisho_keys:issue(~"team-a", ~"up-1", 1000),
    {ok, Row} = sekisho_keys:verify(Token),
    ?assertEqual(Id, maps:get(id, Row)),
    ?assertEqual(~"team-a", maps:get(team, Row)),
    ?assertEqual(1000, maps:get(budget_tokens, Row)).

verify_unknown_fails(_Config) ->
    ?assertEqual({error, invalid}, sekisho_keys:verify(~"sk-sekisho-deadbeef-cafebabe")),
    ?assertEqual({error, invalid}, sekisho_keys:verify(~"not even a token")).

issue_unlimited_budget(_Config) ->
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-b", ~"up-1", infinity),
    {ok, _} = sekisho_keys:verify(Token),
    ok.

%% A real, existing key id with a malformed (non-hex) secret must return
%% {error, invalid} (401), never crash the request (500). The 500-vs-401
%% difference would otherwise be a real-id oracle.
verify_known_id_malformed_secret(_Config) ->
    {ok, #{id := Id}} = sekisho_keys:issue(~"team-c", ~"up-1", 1000),
    Token = <<"sk-sekisho-", Id/binary, "-zz">>,
    ?assertEqual({error, invalid}, sekisho_keys:verify(Token)).

revoke_disables_key(_Config) ->
    {ok, #{id := Id, token := Token}} = sekisho_keys:issue(~"team-r", ~"up-1", 1000),
    {ok, _} = sekisho_keys:verify(Token),
    ok = sekisho_keys:revoke(Id),
    ?assertEqual({error, disabled}, sekisho_keys:verify(Token)),
    %% revoke is idempotent
    ?assertEqual(ok, sekisho_keys:revoke(Id)).

expired_key_rejected(_Config) ->
    Past = {{2000, 1, 1}, {0, 0, 0}},
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-x", ~"up-1", 1000, #{expires_at => Past}),
    ?assertEqual({error, expired}, sekisho_keys:verify(Token)).

future_expiry_verifies(_Config) ->
    Future = {{2099, 1, 1}, {0, 0, 0}},
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-f", ~"up-1", 1000, #{expires_at => Future}),
    {ok, _} = sekisho_keys:verify(Token),
    ok.
