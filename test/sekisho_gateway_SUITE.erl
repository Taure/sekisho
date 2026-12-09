-module(sekisho_gateway_SUITE).

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([
    anthropic_lane_proxies_and_accounts/1,
    anthropic_cache_tokens_accounted/1,
    openai_lane_proxies/1,
    openai_embeddings_proxies_and_accounts/1,
    budget_enforced/1,
    invalid_key_rejected/1,
    admin_requires_token/1,
    admin_issue_via_api/1,
    upstream_error_is_generic/1,
    atomic_budget_under_concurrency/1,
    anthropic_stream_proxies_and_accounts/1,
    openai_stream_proxies_and_accounts/1,
    read_api_requires_admin/1,
    read_api_lists_keys_without_secrets/1,
    read_api_lists_usage_filtered/1,
    read_api_lists_audit/1,
    revoke_endpoint_disables_key/1,
    expired_key_rejected_by_gateway/1,
    cost_micros_recorded_on_ledger/1,
    retries_then_succeeds_on_5xx/1,
    retries_exhausted_returns_5xx/1,
    rpm_limit_enforced/1,
    tpm_limit_enforced/1,
    audit_chain_verifies/1,
    audit_chain_detects_tamper/1,
    no_body_bytes_reach_ledger_or_audit/1,
    vertex_model_in_path/1,
    steering_models_refused/1,
    body_model_names_accepted/1
]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-define(MASTER_KEY, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef").
-define(STUB, stub_upstream).

all() ->
    [
        anthropic_lane_proxies_and_accounts,
        anthropic_cache_tokens_accounted,
        openai_lane_proxies,
        openai_embeddings_proxies_and_accounts,
        budget_enforced,
        invalid_key_rejected,
        admin_requires_token,
        admin_issue_via_api,
        upstream_error_is_generic,
        atomic_budget_under_concurrency,
        anthropic_stream_proxies_and_accounts,
        openai_stream_proxies_and_accounts,
        read_api_requires_admin,
        read_api_lists_keys_without_secrets,
        read_api_lists_usage_filtered,
        read_api_lists_audit,
        revoke_endpoint_disables_key,
        expired_key_rejected_by_gateway,
        cost_micros_recorded_on_ledger,
        retries_then_succeeds_on_5xx,
        retries_exhausted_returns_5xx,
        rpm_limit_enforced,
        tpm_limit_enforced,
        audit_chain_verifies,
        audit_chain_detects_tamper,
        no_body_bytes_reach_ledger_or_audit,
        vertex_model_in_path,
        steering_models_refused,
        body_model_names_accepted
    ].

init_per_suite(Config) ->
    os:putenv("SEKISHO_MASTER_KEY", ?MASTER_KEY),
    {ok, _} = application:ensure_all_started(sekisho),
    {ok, _} = application:ensure_all_started(inets),
    %% Start each run from a clean ledger/audit so chain verification and the
    %% no-body scan are deterministic regardless of prior runs.
    {ok, _} = sekisho_repo:query(
        ~"TRUNCATE sekisho_audit_log, sekisho_usage_ledger, sekisho_virtual_keys, sekisho_upstreams",
        []
    ),
    %% Reset the audit chain writer so its in-memory head matches the now-empty
    %% table (genesis), independent of any prior run.
    ok = supervisor:terminate_child(sekisho_sup, sekisho_audit),
    {ok, _} = supervisor:restart_child(sekisho_sup, sekisho_audit),
    Holder = spawn(fun() ->
        ets:new(sekisho_stub_state, [named_table, public, set]),
        receive
            stop -> ok
        end
    end),
    Dispatch = cowboy_router:compile([{'_', [{"/[...]", sekisho_stub_upstream, []}]}]),
    {ok, _} = cowboy:start_clear(?STUB, [{port, 0}], #{env => #{dispatch => Dispatch}}),
    [
        {stub_base, list_to_binary("http://127.0.0.1:" ++ integer_to_list(ranch:get_port(?STUB)))},
        {table_holder, Holder}
        | Config
    ].

end_per_suite(Config) ->
    _ = cowboy:stop_listener(?STUB),
    case ?config(table_holder, Config) of
        Pid when is_pid(Pid) -> Pid ! stop;
        _ -> ok
    end,
    application:stop(sekisho),
    ok.

anthropic_lane_proxies_and_accounts(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-anthropic",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-x", UpId, 1000),
    {Code, Resp} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(200, Code),
    ?assertMatch(#{~"id" := ~"msg_1"}, json:decode(Resp)),
    %% usage was recorded (11 + 7) and the key's spend bumped
    [Row] = ledger_rows(KeyId),
    ?assertEqual(11, maps:get(input_tokens, Row)),
    ?assertEqual(7, maps:get(output_tokens, Row)),
    {ok, Key} = sekisho_upstreams_get_key(KeyId),
    ?assertEqual(18, maps:get(spent_tokens, Key)).

anthropic_cache_tokens_accounted(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-anthropic-cache",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-c", UpId, infinity),
    {Code, _} = post("/anthropic/v1/messages", Token, #{
        ~"model" => ~"claude", ~"messages" => [], ~"sekisho_test_cache" => true
    }),
    ?assertEqual(200, Code),
    [Row] = ledger_rows(KeyId),
    ?assertEqual(11, maps:get(input_tokens, Row)),
    ?assertEqual(7, maps:get(output_tokens, Row)),
    ?assertEqual(30, maps:get(cache_creation_tokens, Row)),
    ?assertEqual(120, maps:get(cache_read_tokens, Row)),
    {ok, Key} = sekisho_upstreams_get_key(KeyId),
    %% budget charged all four counters: 11 + 7 + 30 + 120
    ?assertEqual(168, maps:get(spent_tokens, Key)).

openai_lane_proxies(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-openai",
        format => ~"openai",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"AIza-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-y", UpId, infinity),
    {Code, Resp} = post("/openai/v1/chat/completions", Token, #{
        ~"model" => ~"gemini", ~"messages" => []
    }),
    ?assertEqual(200, Code),
    ?assertMatch(#{~"id" := ~"chatcmpl_1"}, json:decode(Resp)).

openai_embeddings_proxies_and_accounts(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-embeddings",
        format => ~"openai",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"AIza-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-e", UpId, infinity),
    {Code, Resp} = post("/openai/v1/embeddings", Token, #{
        ~"model" => ~"text-embedding-3-small", ~"input" => ~"hello"
    }),
    ?assertEqual(200, Code),
    ?assertMatch(#{~"object" := ~"list"}, json:decode(Resp)),
    %% prompt_tokens accounted as input, output 0
    [Row] = ledger_rows(KeyId),
    ?assertEqual(9, maps:get(input_tokens, Row)),
    ?assertEqual(0, maps:get(output_tokens, Row)),
    {ok, Key} = sekisho_upstreams_get_key(KeyId),
    ?assertEqual(9, maps:get(spent_tokens, Key)).

budget_enforced(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-budget",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-z", UpId, 5),
    {Code1, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(200, Code1),
    %% first request spent 18 > budget 5; the next is rejected
    {Code2, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(429, Code2).

invalid_key_rejected(_Config) ->
    {Code, _} = post("/anthropic/v1/messages", ~"sk-sekisho-deadbeef-cafebabe", #{
        ~"model" => ~"claude"
    }),
    ?assertEqual(401, Code).

admin_requires_token(_Config) ->
    os:unsetenv("SEKISHO_ADMIN_TOKEN"),
    {Code, _} = admin_post("/admin/keys", ~"anything", #{}),
    ?assertEqual(401, Code).

admin_issue_via_api(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {C1, R1} = admin_post("/admin/upstreams", ~"admin-secret", #{
        name => ~"via-api",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    ?assertEqual(201, C1),
    #{~"id" := UpId} = json:decode(R1),
    {C2, R2} = admin_post("/admin/keys", ~"admin-secret", #{
        team => ~"t", upstream_id => UpId, budget_tokens => 1000
    }),
    ?assertEqual(201, C2),
    #{~"token" := Token} = json:decode(R2),
    {C3, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(200, C3).

upstream_error_is_generic(_Config) ->
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"refused",
        format => ~"anthropic",
        base_url => ~"https://127.0.0.1:1",
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"t", UpId, infinity),
    {Code, Resp} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(502, Code),
    %% generic message only - no internal error term leaked
    ?assertEqual(#{~"error" => ~"upstream error"}, json:decode(Resp)).

atomic_budget_under_concurrency(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"conc",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"t", UpId, infinity),
    Self = self(),
    N = 10,
    [
        spawn(fun() ->
            _ = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
            Self ! done
        end)
     || _ <- lists:seq(1, N)
    ],
    [
        receive
            done -> ok
        end
     || _ <- lists:seq(1, N)
    ],
    {ok, Key} = sekisho_repo:get(sekisho_virtual_key_schema, KeyId),
    %% atomic increment: every concurrent forward counted, none lost (N * 18)
    ?assertEqual(N * 18, maps:get(spent_tokens, Key)).

anthropic_stream_proxies_and_accounts(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-stream-a",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-s", UpId, infinity),
    {Code, CT, Resp} = post_stream("/anthropic/v1/messages", Token, #{
        ~"model" => ~"claude", ~"messages" => [], ~"stream" => true
    }),
    ?assertEqual(200, Code),
    ?assertMatch(<<"text/event-stream", _/binary>>, CT),
    ?assertNotEqual(nomatch, binary:match(Resp, ~"message_stop")),
    [Row] = ledger_rows(KeyId),
    ?assertEqual(11, maps:get(input_tokens, Row)),
    ?assertEqual(7, maps:get(output_tokens, Row)).

openai_stream_proxies_and_accounts(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-stream-o",
        format => ~"openai",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"AIza-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-s", UpId, infinity),
    {Code, CT, Resp} = post_stream("/openai/v1/chat/completions", Token, #{
        ~"model" => ~"gemini", ~"messages" => [], ~"stream" => true
    }),
    ?assertEqual(200, Code),
    ?assertMatch(<<"text/event-stream", _/binary>>, CT),
    ?assertNotEqual(nomatch, binary:match(Resp, ~"[DONE]")),
    [Row] = ledger_rows(KeyId),
    ?assertEqual(13, maps:get(input_tokens, Row)),
    ?assertEqual(5, maps:get(output_tokens, Row)).

read_api_requires_admin(_Config) ->
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {C1, _} = admin_get("/admin/keys", ~"wrong"),
    ?assertEqual(401, C1),
    {C2, _} = admin_get("/admin/usage", ~"wrong"),
    ?assertEqual(401, C2),
    {C3, _} = admin_get("/admin/audit", ~"wrong"),
    ?assertEqual(401, C3).

read_api_lists_keys_without_secrets(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"read-keys",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId}} = sekisho_keys:issue(~"team-read", UpId, 1000),
    {Code, Resp} = admin_get("/admin/keys?limit=200", ~"admin-secret"),
    ?assertEqual(200, Code),
    #{~"data" := Rows} = json:decode(Resp),
    [Row] = [R || R <- Rows, maps:get(~"id", R) =:= KeyId],
    ?assertEqual(~"team-read", maps:get(~"team", Row)),
    ?assertEqual(1000, maps:get(~"budget_tokens", Row)),
    %% no secret material is ever returned
    ?assertNot(maps:is_key(~"token_hash", Row)),
    ?assertNot(maps:is_key(~"token_salt", Row)).

read_api_lists_usage_filtered(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"read-usage",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-usage", UpId, infinity),
    {200, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    {Code, Resp} = admin_get(
        "/admin/usage?virtual_key_id=" ++ binary_to_list(KeyId), ~"admin-secret"
    ),
    ?assertEqual(200, Code),
    #{~"data" := [Row | _]} = json:decode(Resp),
    ?assertEqual(KeyId, maps:get(~"virtual_key_id", Row)),
    ?assertEqual(11, maps:get(~"input_tokens", Row)),
    ?assertEqual(7, maps:get(~"output_tokens", Row)),
    ?assert(is_binary(maps:get(~"inserted_at", Row))).

read_api_lists_audit(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"read-audit",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-audit", UpId, infinity),
    {200, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    {Code, Resp} = admin_get("/admin/audit?event=request&team=team-audit", ~"admin-secret"),
    ?assertEqual(200, Code),
    #{~"data" := [Row | _]} = json:decode(Resp),
    ?assertEqual(~"request", maps:get(~"event", Row)),
    ?assertEqual(~"team-audit", maps:get(~"team", Row)).

revoke_endpoint_disables_key(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"revoke-ep",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-rev", UpId, infinity),
    {200, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    Path = "/admin/keys/" ++ binary_to_list(KeyId) ++ "/revoke",
    {RC, _} = admin_post(Path, ~"admin-secret", #{}),
    ?assertEqual(200, RC),
    %% the revoked key now fails at the gateway
    {Code, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(401, Code).

expired_key_rejected_by_gateway(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {C1, R1} = admin_post("/admin/upstreams", ~"admin-secret", #{
        name => ~"exp-ep",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    ?assertEqual(201, C1),
    #{~"id" := UpId} = json:decode(R1),
    {C2, R2} = admin_post("/admin/keys", ~"admin-secret", #{
        team => ~"t-exp", upstream_id => UpId, expires_at => ~"2000-01-01T00:00:00Z"
    }),
    ?assertEqual(201, C2),
    #{~"token" := Token} = json:decode(R2),
    {Code, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(401, Code).

cost_micros_recorded_on_ledger(Config) ->
    Base = ?config(stub_base, Config),
    Prev = application:get_env(sekisho, pricing),
    application:set_env(sekisho, pricing, #{
        ~"claude" => #{
            input => 3_000_000, output => 15_000_000, cache_creation => 0, cache_read => 0
        }
    }),
    try
        {ok, UpId} = sekisho_upstreams:create(#{
            name => ~"cost",
            format => ~"anthropic",
            base_url => Base,
            auth_mode => ~"api_key",
            credential => ~"sk-stub"
        }),
        {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-cost", UpId, infinity),
        {200, _} = post("/anthropic/v1/messages", Token, #{
            ~"model" => ~"claude", ~"messages" => []
        }),
        [Row] = ledger_rows(KeyId),
        %% input 11 @ 3_000_000/M = 33; output 7 @ 15_000_000/M = 105
        ?assertEqual(33 + 105, maps:get(cost_micros, Row))
    after
        case Prev of
            {ok, V} -> application:set_env(sekisho, pricing, V);
            undefined -> application:unset_env(sekisho, pricing)
        end
    end.

retries_then_succeeds_on_5xx(Config) ->
    Base = ?config(stub_base, Config),
    with_retry_config(#{max_attempts => 3, base_delay_ms => 1, max_delay_ms => 2}, fun() ->
        {ok, UpId} = sekisho_upstreams:create(#{
            name => ~"retry-ok",
            format => ~"anthropic",
            base_url => Base,
            auth_mode => ~"api_key",
            credential => ~"sk-stub"
        }),
        {ok, #{token := Token}} = sekisho_keys:issue(~"team-retry", UpId, infinity),
        %% fail twice (503), succeed on the third attempt
        {Code, Resp} = post("/anthropic/v1/messages", Token, #{
            ~"model" => ~"claude",
            ~"messages" => [],
            ~"sekisho_test_fail_times" => 2,
            ~"sekisho_test_fail_key" => ~"ok-case"
        }),
        ?assertEqual(200, Code),
        ?assertMatch(#{~"id" := ~"msg_1"}, json:decode(Resp))
    end).

retries_exhausted_returns_5xx(Config) ->
    Base = ?config(stub_base, Config),
    with_retry_config(#{max_attempts => 2, base_delay_ms => 1, max_delay_ms => 2}, fun() ->
        {ok, UpId} = sekisho_upstreams:create(#{
            name => ~"retry-exhaust",
            format => ~"anthropic",
            base_url => Base,
            auth_mode => ~"api_key",
            credential => ~"sk-stub"
        }),
        {ok, #{token := Token}} = sekisho_keys:issue(~"team-retry2", UpId, infinity),
        %% fail more times than attempts allow; the upstream 503 is returned
        {Code, _} = post("/anthropic/v1/messages", Token, #{
            ~"model" => ~"claude",
            ~"messages" => [],
            ~"sekisho_test_fail_times" => 9,
            ~"sekisho_test_fail_key" => ~"exhaust-case"
        }),
        ?assertEqual(503, Code)
    end).

with_retry_config(Cfg, Fun) ->
    Prev = application:get_env(sekisho, retry),
    application:set_env(sekisho, retry, Cfg),
    try
        Fun()
    after
        case Prev of
            {ok, V} -> application:set_env(sekisho, retry, V);
            undefined -> application:unset_env(sekisho, retry)
        end
    end.

rpm_limit_enforced(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"rpm",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-rpm", UpId, infinity, #{rpm_limit => 2}),
    {C1, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    {C2, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    {C3, R3} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(200, C1),
    ?assertEqual(200, C2),
    ?assertEqual(429, C3),
    ?assertEqual(#{~"error" => ~"rate limit exceeded"}, json:decode(R3)).

tpm_limit_enforced(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"tpm",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    %% each stub response is 18 tokens; tpm 10 admits the first (window starts at
    %% 0), then the 18 it spent puts the window over 10, blocking the second
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-tpm", UpId, infinity, #{tpm_limit => 10}),
    {C1, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    {C2, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(200, C1),
    ?assertEqual(429, C2).

audit_chain_verifies(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret"),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"chain",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-chain", UpId, infinity),
    [
        {200, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []})
     || _ <- lists:seq(1, 3)
    ],
    {ok, N} = sekisho_audit:verify(),
    ?assert(N >= 3),
    {Code, Resp} = admin_get("/admin/audit/verify", ~"admin-secret"),
    ?assertEqual(200, Code),
    ?assertMatch(#{~"valid" := true}, json:decode(Resp)).

audit_chain_detects_tamper(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"tamper",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-tamper", UpId, infinity),
    {200, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    {ok, _} = sekisho_audit:verify(),
    %% mutate a historical entry's content directly in the database, leaving its
    %% recorded entry_hash untouched - the recomputed hash will no longer match
    {ok, _} = sekisho_repo:query(
        ~"UPDATE sekisho_audit_log SET event = 'forged' WHERE seq = (SELECT min(seq) FROM sekisho_audit_log)",
        []
    ),
    ?assertMatch({error, {tampered, _}}, sekisho_audit:verify()).

no_body_bytes_reach_ledger_or_audit(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"nobody",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-nobody", UpId, infinity),
    Marker = ~"SEKISHO-SECRET-PROMPT-MARKER-9f3a2b",
    {200, RespBody} = post("/anthropic/v1/messages", Token, #{
        ~"model" => ~"claude",
        ~"messages" => [#{~"role" => ~"user", ~"content" => Marker}]
    }),
    %% the response itself flowed through (passthrough), but no request/response
    %% body bytes are persisted anywhere
    ?assert(is_binary(RespBody)),
    {ok, UsageRows} = sekisho_repo:all(kura_query:from(sekisho_usage_schema)),
    {ok, AuditRows} = sekisho_repo:all(kura_query:from(sekisho_audit_schema)),
    ?assertEqual([], [R || R <- UsageRows, contains_marker(R, Marker)]),
    ?assertEqual([], [R || R <- AuditRows, contains_marker(R, Marker)]).

vertex_model_in_path(Config) ->
    {ok, UpId} = sekisho_upstreams:create(vertex(~"vertex-ok", Config)),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-vx", UpId, infinity),
    {Code, _} = post("/anthropic/v1/messages", Token, #{
        ~"model" => ~"claude-x@20250101", ~"messages" => [], ~"max_tokens" => 5
    }),
    ?assertEqual(200, Code),
    ?assertEqual(
        [{{vertex, ~"/publishers/anthropic/models/claude-x@20250101:rawPredict"}, 1}],
        ets:match_object(sekisho_stub_state, {{vertex, '_'}, '_'})
    ).

steering_models_refused(Config) ->
    {ok, VertexId} = sekisho_upstreams:create(vertex(~"vertex-steer", Config)),
    {ok, ApiKeyId} = sekisho_upstreams:create(#{
        name => ~"steer-api-key",
        format => ~"anthropic",
        base_url => ?config(stub_base, Config),
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    {ok, #{token := Vertex}} = sekisho_keys:issue(~"team-steer", VertexId, infinity),
    {ok, #{token := ApiKey}} = sekisho_keys:issue(~"team-steer", ApiKeyId, infinity),
    Upstream = fun() ->
        {
            ets:lookup(sekisho_stub_state, token_requests),
            ets:match_object(sekisho_stub_state, {{vertex, '_'}, '_'})
        }
    end,
    Before = Upstream(),
    Steering = [
        ~"claude-x/../../evil",
        ~"claude-x?alt=json",
        ~"claude-x#frag",
        ~"claude-x%2F..",
        ~"claude-x:streamRawPredict"
    ],
    Invalid = [~"", ~"claude x", binary:copy(~"m", 256), 42],
    Refused = {400, #{~"error" => ~"invalid model"}},
    [
        ?assertEqual(Refused, decoded(post("/anthropic/v1/messages", Vertex, chat(M))))
     || M <- Steering ++ Invalid ++ [binary:copy(~"m", 129)]
    ],
    %% the api_key lane sends the model in the body, never the URL
    [
        ?assertMatch({200, _}, post("/anthropic/v1/messages", ApiKey, chat(M)))
     || M <- Steering
    ],
    [
        ?assertEqual(Refused, decoded(post("/anthropic/v1/messages", ApiKey, chat(M))))
     || M <- Invalid
    ],
    ?assertEqual(Refused, decoded(post("/anthropic/v1/messages", ApiKey, #{~"messages" => []}))),
    ?assertEqual(Before, Upstream()).

body_model_names_accepted(Config) ->
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"openai-names",
        format => ~"openai",
        base_url => ?config(stub_base, Config),
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-names", UpId, infinity),
    Models = [
        ~"google/gemini-2.0-flash-001",
        ~"ft:gpt-4o-mini-2024-07-18:org:custom:abc123",
        ~"meta-llama/Llama-3.3-70B-Instruct",
        ~"llama3:8b"
    ],
    [?assertMatch({200, _}, post("/openai/v1/chat/completions", Token, chat(M))) || M <- Models],
    ?assertEqual(lists:sort(Models), lists:sort([M || #{model := M} <- ledger_rows(KeyId)])).

chat(Model) ->
    #{~"model" => Model, ~"messages" => [], ~"max_tokens" => 5}.

vertex(Name, Config) ->
    Base = ?config(stub_base, Config),
    Key = public_key:generate_key({rsa, 2048, 65537}),
    Pem = public_key:pem_encode([public_key:pem_entry_encode('RSAPrivateKey', Key)]),
    Sa = #{
        ~"client_email" => ~"svc@proj.iam.gserviceaccount.com",
        ~"token_uri" => <<Base/binary, "/token">>,
        ~"private_key" => Pem
    },
    #{
        name => Name,
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"gcp_oauth",
        credential => iolist_to_binary(json:encode(Sa))
    }.

decoded({Code, Body}) ->
    {Code, json:decode(Body)}.

contains_marker(Row, Marker) ->
    Flat = iolist_to_binary(io_lib:format("~p", [Row])),
    binary:match(Flat, Marker) =/= nomatch.

%% --- helpers ---

admin_get(Path, Token) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Headers = [{"authorization", "Bearer " ++ binary_to_list(Token)}],
    {ok, {{_, Code, _}, _H, Resp}} =
        httpc:request(get, {Url, Headers}, [], [{body_format, binary}]),
    {Code, Resp}.

post_stream(Path, Token, BodyMap) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Body = iolist_to_binary(json:encode(BodyMap)),
    Headers = [{"x-api-key", binary_to_list(Token)}],
    {ok, {{_, Code, _}, RespHeaders, Resp}} =
        httpc:request(post, {Url, Headers, "application/json", Body}, [], [{body_format, binary}]),
    CT = list_to_binary(proplists:get_value("content-type", RespHeaders, "")),
    {Code, CT, Resp}.

admin_post(Path, Token, BodyMap) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Body = iolist_to_binary(json:encode(BodyMap)),
    Headers = [{"authorization", "Bearer " ++ binary_to_list(Token)}],
    {ok, {{_, Code, _}, _H, Resp}} =
        httpc:request(post, {Url, Headers, "application/json", Body}, [], [{body_format, binary}]),
    {Code, Resp}.

post(Path, Token, BodyMap) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Body = iolist_to_binary(json:encode(BodyMap)),
    Headers = [{"x-api-key", binary_to_list(Token)}],
    {ok, {{_, Code, _}, _H, Resp}} =
        httpc:request(post, {Url, Headers, "application/json", Body}, [], [{body_format, binary}]),
    {Code, Resp}.

ledger_rows(KeyId) ->
    Q0 = kura_query:from(sekisho_usage_schema),
    Q1 = kura_query:where(Q0, {virtual_key_id, '=', KeyId}),
    {ok, Rows} = sekisho_repo:all(Q1),
    Rows.

sekisho_upstreams_get_key(KeyId) ->
    sekisho_repo:get(sekisho_virtual_key_schema, KeyId).
