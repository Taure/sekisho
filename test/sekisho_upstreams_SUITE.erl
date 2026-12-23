-module(sekisho_upstreams_SUITE).

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([create_get_resolve_anthropic/1, resolve_openai/1, credential_encrypted_at_rest/1]).
-export([gcp_credential_not_object/1]).
-export([swapped_base_url_fails/1, moved_credential_fails/1]).
-export([create_refuses_unsafe_url/1, create_accepts_safe_url/1, rebind_unsafe_url_refused/1]).
-export([
    rebind_dry_run_changes_nothing/1,
    approved_rebind/1,
    rebind_url_mismatch_refused/1,
    rebind_race_refused/1,
    retired_refuses_legacy/1
]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-define(URL, ~"https://api.anthropic.com").
-define(MASTER_KEY, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef").

all() ->
    [
        create_get_resolve_anthropic,
        resolve_openai,
        gcp_credential_not_object,
        credential_encrypted_at_rest,
        swapped_base_url_fails,
        moved_credential_fails,
        create_refuses_unsafe_url,
        create_accepts_safe_url,
        rebind_unsafe_url_refused,
        rebind_dry_run_changes_nothing,
        approved_rebind,
        rebind_url_mismatch_refused,
        rebind_race_refused,
        retired_refuses_legacy
    ].

init_per_suite(Config) ->
    os:putenv("SEKISHO_MASTER_KEY", ?MASTER_KEY),
    case application:ensure_all_started(sekisho) of
        {ok, _} -> Config;
        {error, Reason} -> {skip, {sekisho_start_failed, Reason}}
    end.

end_per_suite(_Config) ->
    application:stop(sekisho),
    ok.

create_get_resolve_anthropic(_Config) ->
    {ok, Id} = sekisho_upstreams:create(#{
        name => ~"anthropic-prod",
        format => ~"anthropic",
        base_url => ~"https://api.anthropic.com",
        auth_mode => ~"api_key",
        credential => ~"sk-ant-secret"
    }),
    {ok, Row} = sekisho_upstreams:get(Id),
    {ok, Target} = sekisho_upstreams:resolve(Row),
    ?assertEqual(~"https://api.anthropic.com", maps:get(base_url, Target)),
    Headers = maps:get(headers, Target),
    ?assertEqual(~"sk-ant-secret", proplists:get_value(~"x-api-key", Headers)),
    ?assertEqual(~"2023-06-01", proplists:get_value(~"anthropic-version", Headers)).

resolve_openai(_Config) ->
    {ok, Id} = sekisho_upstreams:create(#{
        name => ~"gemini",
        format => ~"openai",
        base_url => ~"https://generativelanguage.googleapis.com/v1beta/openai",
        auth_mode => ~"api_key",
        credential => ~"AIzaSecret"
    }),
    {ok, Row} = sekisho_upstreams:get(Id),
    {ok, #{headers := Headers}} = sekisho_upstreams:resolve(Row),
    ?assertEqual(~"Bearer AIzaSecret", proplists:get_value(~"authorization", Headers)).

gcp_credential_not_object(_Config) ->
    {ok, Id} = sekisho_upstreams:create(#{
        name => ~"vertex-bad-credential",
        format => ~"anthropic",
        base_url => ~"https://europe-west1-aiplatform.googleapis.com",
        auth_mode => ~"gcp_oauth",
        credential => ~"[]"
    }),
    {ok, Row} = sekisho_upstreams:get(Id),
    Cache = whereis(sekisho_token_cache),
    ?assertEqual({error, invalid_credential}, sekisho_upstreams:resolve(Row)),
    ?assertEqual(Cache, whereis(sekisho_token_cache)).

credential_encrypted_at_rest(_Config) ->
    {ok, Id} = sekisho_upstreams:create(#{
        name => ~"leak-check",
        format => ~"anthropic",
        base_url => ~"https://api.anthropic.com",
        auth_mode => ~"api_key",
        credential => ~"sk-plaintext-secret"
    }),
    {ok, Row} = sekisho_upstreams:get(Id),
    Enc = maps:get(credential_enc, Row),
    ?assertEqual(nomatch, binary:match(Enc, ~"sk-plaintext-secret")),
    ?assertEqual(1, maps:get(credential_version, Row)),
    ?assertError(decrypt_failed, sekisho_crypto:decrypt(Enc, <<>>)).

swapped_base_url_fails(_Config) ->
    Id = anthropic(~"swap-target"),
    {ok, _} = sekisho_repo:query(
        ~"UPDATE sekisho_upstreams SET base_url = 'https://attacker.example' WHERE id = $1", [Id]
    ),
    {ok, Row} = sekisho_upstreams:get(Id),
    ?assertEqual({error, decrypt_failed}, sekisho_upstreams:resolve(Row)).

moved_credential_fails(_Config) ->
    From = anthropic(~"move-from"),
    To = anthropic(~"move-to"),
    {ok, _} = sekisho_repo:query(
        ~"UPDATE sekisho_upstreams SET credential_enc = (SELECT credential_enc FROM sekisho_upstreams WHERE id = $1) WHERE id = $2",
        [From, To]
    ),
    {ok, Row} = sekisho_upstreams:get(To),
    ?assertEqual({error, decrypt_failed}, sekisho_upstreams:resolve(Row)).

create_refuses_unsafe_url(_Config) ->
    [
        ?assertEqual({error, invalid_base_url}, create(Url))
     || Url <- [
            ~"https://api.anthropic.com@evil.example",
            ~"https://user:pass@api.anthropic.com",
            ~"http://api.anthropic.com",
            ~"http://10.0.0.1:8000",
            ~"ftp://api.anthropic.com",
            ~"https://",
            ~"https:///v1",
            ~"api.anthropic.com",
            ~"",
            ~"https://%65vil.example",
            ~"https://api.anthropic.com%2Eevil.example/v1",
            ~"http://127.0.0.1%2Eevil.example",
            ~"http://[::1]:8000"
        ]
    ].

create_accepts_safe_url(_Config) ->
    [
        ?assertMatch({ok, _}, create(Url))
     || Url <- [
            ~"HTTPS://api.anthropic.com",
            ~"https://generativelanguage.googleapis.com/v1beta/openai",
            ~"http://127.0.0.1:11434/v1",
            ~"http://localhost:8000"
        ]
    ].

rebind_unsafe_url_refused(_Config) ->
    Unsafe = ~"https://api.anthropic.com@evil.example",
    Id = legacy(~"userinfo"),
    {ok, _} = sekisho_repo:query(
        ~"UPDATE sekisho_upstreams SET base_url = $1 WHERE id = $2", [Unsafe, Id]
    ),
    {ok, Listed} = sekisho_upstreams:rebind_credentials(),
    ?assertMatch(
        [#{host := ~"evil.example", base_url_ok := false}],
        [Row || #{id := RowId} = Row <- Listed, RowId =:= Id]
    ),
    ?assertEqual(
        {ok, #{rebound => [], refused => [Id]}},
        sekisho_upstreams:rebind_credentials(#{Id => Unsafe})
    ),
    {ok, Row} = sekisho_upstreams:get(Id),
    ?assertEqual(0, maps:get(credential_version, Row)).

rebind_dry_run_changes_nothing(_Config) ->
    Id = legacy(~"dry-run"),
    {ok, Before} = sekisho_upstreams:get(Id),
    {ok, Listed} = sekisho_upstreams:rebind_credentials(),
    ?assertEqual(
        [
            #{
                id => Id,
                name => ~"dry-run",
                base_url => ?URL,
                host => ~"api.anthropic.com",
                base_url_ok => true,
                format => ~"anthropic",
                auth_mode => ~"api_key"
            }
        ],
        [Row || #{id := RowId} = Row <- Listed, RowId =:= Id]
    ),
    ?assertEqual({ok, Before}, sekisho_upstreams:get(Id)).

approved_rebind(_Config) ->
    Id = legacy(~"approved"),
    {ok, Legacy} = sekisho_upstreams:get(Id),
    ?assertEqual({error, credential_unbound}, sekisho_upstreams:resolve(Legacy)),
    ?assertEqual(
        {ok, #{rebound => [Id], refused => []}},
        sekisho_upstreams:rebind_credentials(#{Id => ?URL})
    ),
    {ok, Bound} = sekisho_upstreams:get(Id),
    ?assertEqual(1, maps:get(credential_version, Bound)),
    {ok, #{headers := Headers}} = sekisho_upstreams:resolve(Bound),
    ?assertEqual(~"sk-ant-secret", proplists:get_value(~"x-api-key", Headers)),
    ?assertEqual(
        {ok, #{rebound => [], refused => [Id]}},
        sekisho_upstreams:rebind_credentials(#{Id => ?URL})
    ).

rebind_url_mismatch_refused(_Config) ->
    Id = legacy(~"mismatch"),
    {ok, _} = sekisho_repo:query(
        ~"UPDATE sekisho_upstreams SET base_url = 'https://attacker.example' WHERE id = $1", [Id]
    ),
    ?assertEqual(
        {ok, #{rebound => [], refused => [Id]}},
        sekisho_upstreams:rebind_credentials(#{Id => ?URL})
    ),
    {ok, Row} = sekisho_upstreams:get(Id),
    ?assertEqual(0, maps:get(credential_version, Row)).

rebind_race_refused(_Config) ->
    Id = legacy(~"race"),
    Self = self(),
    Other = sekisho_crypto:encrypt(~"sk-other", <<>>),
    Writer = spawn_link(fun() ->
        sekisho_repo:transaction(fun() ->
            {ok, _} = sekisho_repo:query(
                ~"UPDATE sekisho_upstreams SET credential_enc = $1 WHERE id = $2", [Other, Id]
            ),
            Self ! {self(), locked},
            receive
                commit -> ok
            end
        end),
        Self ! {self(), committed}
    end),
    receive
        {Writer, locked} -> ok
    end,
    Rebinder = spawn_link(fun() ->
        Self ! {self(), sekisho_upstreams:rebind_credentials(#{Id => ?URL})}
    end),
    %% the rebind has read the old ciphertext and now waits on the row lock
    timer:sleep(300),
    Writer ! commit,
    receive
        {Writer, committed} -> ok
    end,
    receive
        {Rebinder, Result} ->
            ?assertEqual({ok, #{rebound => [], refused => [Id]}}, Result)
    end,
    {ok, Row} = sekisho_upstreams:get(Id),
    ?assertEqual(0, maps:get(credential_version, Row)),
    ?assertEqual(Other, maps:get(credential_enc, Row)).

retired_refuses_legacy(_Config) ->
    Id = legacy(~"retired"),
    {ok, #{credential_enc := Enc}} = sekisho_upstreams:get(Id),
    application:set_env(sekisho, legacy_credentials, retired),
    try
        ?assertEqual(
            {error, legacy_retired}, sekisho_upstreams:rebind_credentials(#{Id => ?URL})
        ),
        ?assertError(legacy_retired, sekisho_crypto:decrypt(Enc, <<>>))
    after
        application:unset_env(sekisho, legacy_credentials)
    end,
    {ok, Row} = sekisho_upstreams:get(Id),
    ?assertEqual(0, maps:get(credential_version, Row)).

legacy(Name) ->
    Id = anthropic(Name),
    {ok, _} = sekisho_repo:query(
        ~"UPDATE sekisho_upstreams SET credential_enc = $1, credential_version = 0 WHERE id = $2",
        [sekisho_crypto:encrypt(~"sk-ant-secret", <<>>), Id]
    ),
    Id.

create(Url) ->
    sekisho_upstreams:create(#{
        name => ~"url-check",
        format => ~"anthropic",
        base_url => Url,
        auth_mode => ~"api_key",
        credential => ~"sk-ant-secret"
    }).

anthropic(Name) ->
    {ok, Id} = sekisho_upstreams:create(#{
        name => Name,
        format => ~"anthropic",
        base_url => ~"https://api.anthropic.com",
        auth_mode => ~"api_key",
        credential => ~"sk-ant-secret"
    }),
    Id.
