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
    read_token_only_reads/1,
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
    stream_keeps_connection/1,
    oversized_body_not_logged/1,
    unauthenticated_body_not_read/1,
    disconnect_accounts_and_cancels/1,
    killed_stream_still_accounted/1,
    killed_stream_cleared_input_estimated/1,
    accounting_failure_still_limits/1,
    long_model_rejected/1,
    lane_get_not_allowed/1,
    abandoned_stream_charged_cap/1,
    openai_output_capped/1,
    non_streamed_disconnect_accounted/1,
    dense_body_killed/1,
    large_image_body_accepted/1,
    body_stall_times_out/1,
    body_trickle_times_out/1,
    stream_options_not_map_rejected/1,
    logprobs_flood_charged/1,
    large_embeddings_charged/1,
    undecodable_response_estimated/1,
    invalid_n_rejected/1,
    stream_not_boolean_rejected/1,
    run_id_recorded/1,
    run_id_recorded_streaming/1,
    run_id_required/1,
    invalid_run_id_rejected/1,
    spend_limit_key/1,
    spend_limit_daily/1,
    limits_remaining/1,
    limits_refused/1,
    spend_limit_run/1,
    spend_limit_global/1,
    spend_unpriced_refused/1,
    spend_limits_via_admin/1,
    spend_concurrent_requests_held/1,
    spend_reservation_released/1,
    spend_streaming_charged/1,
    spend_n_multiplies_worst_case/1,
    spend_hold_sized_by_request/1,
    spend_hold_window_unless_text/1,
    upstream_timeout_configurable/1,
    spend_hold_sized_openai/1,
    spend_server_tools_refused/1,
    spend_default_price_not_enough/1,
    spend_invalid_global_fails_closed/1,
    spend_check_failure_refuses/1,
    spend_expired_reservation_charged/1,
    spend_unknown_field_refused/1,
    spend_gateway_timeout_charged/1,
    spend_unknown_usage_charged_held/1,
    upstream_call_goes_through_proxy/1,
    ip_upstream_not_proxied/1,
    proxy_survives_client_restart/1,
    vertex_model_in_path/1,
    steering_models_refused/1,
    body_model_names_accepted/1
]).
-export([log/2]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("kura/include/kura.hrl").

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
        read_token_only_reads,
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
        stream_keeps_connection,
        oversized_body_not_logged,
        unauthenticated_body_not_read,
        disconnect_accounts_and_cancels,
        killed_stream_still_accounted,
        killed_stream_cleared_input_estimated,
        accounting_failure_still_limits,
        long_model_rejected,
        lane_get_not_allowed,
        abandoned_stream_charged_cap,
        openai_output_capped,
        non_streamed_disconnect_accounted,
        dense_body_killed,
        large_image_body_accepted,
        body_stall_times_out,
        body_trickle_times_out,
        stream_options_not_map_rejected,
        logprobs_flood_charged,
        large_embeddings_charged,
        undecodable_response_estimated,
        invalid_n_rejected,
        stream_not_boolean_rejected,
        run_id_recorded,
        run_id_recorded_streaming,
        run_id_required,
        invalid_run_id_rejected,
        spend_limit_key,
        spend_limit_daily,
        limits_remaining,
        limits_refused,
        spend_limit_run,
        spend_limit_global,
        spend_unpriced_refused,
        spend_limits_via_admin,
        spend_concurrent_requests_held,
        spend_reservation_released,
        spend_streaming_charged,
        spend_n_multiplies_worst_case,
        spend_hold_sized_by_request,
        spend_hold_window_unless_text,
        upstream_timeout_configurable,
        spend_hold_sized_openai,
        spend_server_tools_refused,
        spend_default_price_not_enough,
        spend_invalid_global_fails_closed,
        spend_check_failure_refuses,
        spend_expired_reservation_charged,
        spend_unknown_field_refused,
        spend_gateway_timeout_charged,
        spend_unknown_usage_charged_held,
        upstream_call_goes_through_proxy,
        ip_upstream_not_proxied,
        proxy_survives_client_restart,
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
        ~"TRUNCATE sekisho_audit_log, sekisho_usage_ledger, sekisho_virtual_keys, sekisho_upstreams, sekisho_spend_reservations",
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
        {stub_base, base(ranch:get_port(?STUB))},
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
    ?assertEqual(401, Code),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    [
        ?assertMatch({401, _}, admin_get("/admin/keys", Wrong))
     || Wrong <- [
            ~"admin-secret-for-tests-012345678X",
            ~"admin-secret-for-tests-0123456789-and-more",
            ~"admin",
            ~""
        ]
    ],
    ?assertMatch({200, _}, admin_get("/admin/keys", ~"admin-secret-for-tests-0123456789")).

admin_issue_via_api(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    {C0, _} = admin_post("/admin/upstreams", ~"admin-secret-for-tests-0123456789", #{
        name => ~"via-api-userinfo",
        format => ~"anthropic",
        base_url => ~"https://api.anthropic.com@evil.example",
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    ?assertEqual(400, C0),
    {C1, R1} = admin_post("/admin/upstreams", ~"admin-secret-for-tests-0123456789", #{
        name => ~"via-api",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    ?assertEqual(201, C1),
    #{~"id" := UpId} = json:decode(R1),
    {C2, R2} = admin_post("/admin/keys", ~"admin-secret-for-tests-0123456789", #{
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
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    {C1, _} = admin_get("/admin/keys", ~"wrong"),
    ?assertEqual(401, C1),
    {C2, _} = admin_get("/admin/usage", ~"wrong"),
    ?assertEqual(401, C2),
    {C3, _} = admin_get("/admin/audit", ~"wrong"),
    ?assertEqual(401, C3).

read_token_only_reads(_Config) ->
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    Read = ~"read-secret-0123456789abcdef0123456789",
    os:putenv("SEKISHO_READ_TOKEN", binary_to_list(Read)),
    try
        [
            ?assertMatch({200, _}, admin_get(Path, Read))
         || Path <- ["/admin/keys", "/admin/usage", "/admin/audit"]
        ],
        ?assertMatch({401, _}, admin_get("/admin/audit/verify", Read)),
        ?assertMatch(
            {200, _}, admin_get("/admin/audit/verify", ~"admin-secret-for-tests-0123456789")
        ),
        ?assertMatch({401, _}, admin_get("/admin/keys", <<Read/binary, "x">>)),
        ?assertMatch({401, _}, admin_post("/admin/keys", Read, #{})),
        ?assertMatch({401, _}, admin_post("/admin/upstreams", Read, #{})),
        ?assertMatch({401, _}, admin_post("/admin/keys/x/revoke", Read, #{})),
        os:putenv("SEKISHO_READ_TOKEN", "short-read-token"),
        ?assertMatch({401, _}, admin_get("/admin/keys", ~"short-read-token")),
        ?assertMatch({200, _}, admin_get("/admin/keys", ~"admin-secret-for-tests-0123456789"))
    after
        os:unsetenv("SEKISHO_READ_TOKEN")
    end.

read_api_lists_keys_without_secrets(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"read-keys",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId}} = sekisho_keys:issue(~"team-read", UpId, 1000),
    {Code, Resp} = admin_get("/admin/keys?limit=200", ~"admin-secret-for-tests-0123456789"),
    ?assertEqual(200, Code),
    #{~"data" := [_ | _] = Rows} = json:decode(Resp),
    [Row] = [R || #{~"id" := Id} = R <- Rows, Id =:= KeyId],
    ?assertEqual(~"team-read", maps:get(~"team", Row)),
    ?assertEqual(1000, maps:get(~"budget_tokens", Row)),
    %% every column but the secrets, so a new column is a deliberate choice
    Secret = [token_hash, token_salt],
    Expected = lists:sort([
        atom_to_binary(N)
     || #kura_field{name = N} <- sekisho_virtual_key_schema:fields(), not lists:member(N, Secret)
    ]),
    ?assertEqual(Expected, lists:sort(maps:keys(Row))).

read_api_lists_usage_filtered(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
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
        "/admin/usage?virtual_key_id=" ++ binary_to_list(KeyId),
        ~"admin-secret-for-tests-0123456789"
    ),
    ?assertEqual(200, Code),
    #{~"data" := [#{} = Row | _]} = json:decode(Resp),
    ?assertEqual(KeyId, maps:get(~"virtual_key_id", Row)),
    ?assertEqual(11, maps:get(~"input_tokens", Row)),
    ?assertEqual(7, maps:get(~"output_tokens", Row)),
    ?assert(is_binary(maps:get(~"inserted_at", Row))).

read_api_lists_audit(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"read-audit",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-audit", UpId, infinity),
    {200, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    {Code, Resp} = admin_get(
        "/admin/audit?event=request&team=team-audit", ~"admin-secret-for-tests-0123456789"
    ),
    ?assertEqual(200, Code),
    #{~"data" := [#{} = Row | _]} = json:decode(Resp),
    ?assertEqual(~"request", maps:get(~"event", Row)),
    ?assertEqual(~"team-audit", maps:get(~"team", Row)).

run_id_recorded(Config) ->
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    UpId = stub_upstream(Config, ~"run-id-rec"),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-run", UpId, infinity),
    Msg = #{~"model" => ~"claude", ~"messages" => []},
    {200, _} = post("/anthropic/v1/messages", Token, Msg, [
        {"x-sekisho-run-id", "run-2026-12-13:a.1"}
    ]),
    {200, _} = post("/anthropic/v1/messages", Token, Msg),
    Runs = [maps:get(run_id, R, undefined) || R <- ledger_rows(KeyId)],
    ?assertEqual(2, length(Runs)),
    ?assertEqual([~"run-2026-12-13:a.1"], [R || R <- Runs, is_binary(R)]),
    {200, U} = admin_get(
        "/admin/usage?run_id=run-2026-12-13:a.1", ~"admin-secret-for-tests-0123456789"
    ),
    #{~"data" := [#{} = Row]} = json:decode(U),
    ?assertEqual(KeyId, maps:get(~"virtual_key_id", Row)),
    {200, A} = admin_get(
        "/admin/audit?event=request&team=team-run", ~"admin-secret-for-tests-0123456789"
    ),
    #{~"data" := [_ | _] = Audit} = json:decode(A),
    Details = [D || #{~"detail" := #{} = D} <- Audit],
    ?assertEqual(length(Audit), length(Details)),
    ?assertEqual(1, length([D || #{~"run_id" := ~"run-2026-12-13:a.1"} = D <- Details])),
    ?assertEqual(1, length([D || D <- Details, not is_map_key(~"run_id", D)])).

run_id_recorded_streaming(Config) ->
    UpId = stub_upstream(Config, ~"run-id-stream"),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-run-s", UpId, infinity),
    {Code, _CT, Resp} = post_stream(
        "/anthropic/v1/messages",
        Token,
        #{~"model" => ~"claude", ~"messages" => [], ~"stream" => true},
        [{"x-sekisho-run-id", "stream-run"}]
    ),
    ?assertEqual(200, Code),
    ?assertNotEqual(nomatch, binary:match(Resp, ~"message_stop")),
    ?assertMatch([#{run_id := ~"stream-run", input_tokens := 11}], ledger_rows(KeyId)).

run_id_required(Config) ->
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    UpId = stub_upstream(Config, ~"run-id-req"),
    {C0, _} = admin_post("/admin/keys", ~"admin-secret-for-tests-0123456789", #{
        team => ~"t-req", upstream_id => UpId, require_run_id => ~"yes"
    }),
    ?assertEqual(400, C0),
    {201, R} = admin_post("/admin/keys", ~"admin-secret-for-tests-0123456789", #{
        team => ~"t-req", upstream_id => UpId, require_run_id => true
    }),
    #{~"id" := KeyId, ~"token" := Token} = json:decode(R),
    Msg = #{~"model" => ~"claude", ~"messages" => []},
    {C1, B1} = post("/anthropic/v1/messages", Token, Msg),
    ?assertEqual(400, C1),
    ?assertEqual(#{~"error" => ~"run id required"}, json:decode(B1)),
    ?assertEqual([], ledger_rows(KeyId)),
    {C2, _} = post("/anthropic/v1/messages", Token, Msg, [{"x-sekisho-run-id", "r1"}]),
    ?assertEqual(200, C2),
    ?assertMatch([#{run_id := ~"r1"}], ledger_rows(KeyId)).

invalid_run_id_rejected(Config) ->
    UpId = stub_upstream(Config, ~"run-id-bad"),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-bad-run", UpId, infinity),
    Msg = #{~"model" => ~"claude", ~"messages" => []},
    Bad = ["a b", "a/b", "a%2Fb", "x?y", lists:duplicate(129, $r)],
    [
        ?assertMatch(
            {400, _}, post("/anthropic/v1/messages", Token, Msg, [{"x-sekisho-run-id", B}])
        )
     || B <- Bad
    ],
    ?assertEqual([], ledger_rows(KeyId)),
    %% an unauthenticated caller learns nothing about run ids
    ?assertMatch(
        {401, _},
        post("/anthropic/v1/messages", ~"sk-sekisho-x-y", Msg, [{"x-sekisho-run-id", "a b"}])
    ).

%% Spend limits (ADR 0015). Every token costs 1000 micros, so the stub's usage
%% (11 in + 7 out) costs 18_000, and a request with `max_tokens: 10` reserves
%% about 21_000 (its JSON is ~47 bytes, ~11 tokens, plus 10 output tokens).
spend_limit_key(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-key"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 30_000}),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg())),
        {Code, Body} = post("/anthropic/v1/messages", Token, spend_msg()),
        ?assertEqual(429, Code),
        ?assertEqual(#{~"error" => ~"spend limit exceeded", ~"limit" => ~"key"}, json:decode(Body)),
        ?assertMatch([#{cost_micros := 18_000}], ledger_rows(KeyId)),
        {ok, #{spent_cost_micros := 18_000}} = sekisho_upstreams_get_key(KeyId),
        ?assertMatch(
            [#{detail := #{~"limit" := ~"key"}} | _], audit_rows(~"spend_limit_exceeded", KeyId)
        )
    end).

%% ADR 0018: a key reads what remains of its own limits, never the global one.
limits_remaining(Config) ->
    with_spend_pricing(fun() ->
        application:set_env(sekisho, spend_limit_micros, 1_000_000),
        try
            UpId = stub_upstream(Config, ~"limits"),
            {ok, #{token := Token}} =
                sekisho_keys:issue(~"team-limits", UpId, infinity, #{
                    cost_limit_micros => 100_000,
                    daily_cost_limit_micros => 50_000,
                    run_cost_limit_micros => 40_000
                }),
            Run = [{"x-sekisho-run-id", "run-1"}],
            ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg(), Run)),
            ?assertEqual(
                [
                    #{
                        ~"scope" => ~"key",
                        ~"limit_micros" => 100_000,
                        ~"committed_micros" => 18_000,
                        ~"remaining_micros" => 82_000
                    },
                    #{
                        ~"scope" => ~"daily",
                        ~"limit_micros" => 50_000,
                        ~"committed_micros" => 18_000,
                        ~"remaining_micros" => 32_000
                    },
                    #{
                        ~"scope" => ~"run",
                        ~"limit_micros" => 40_000,
                        ~"committed_micros" => 18_000,
                        ~"remaining_micros" => 22_000
                    }
                ],
                limits(Token, Run)
            ),
            ?assertMatch(
                [_, _, #{~"scope" := ~"run", ~"remaining_micros" := 40_000}], limits(Token, [])
            ),
            {ok, _} = sekisho_repo:query(
                ~"UPDATE sekisho_usage_ledger SET cost_micros = 90_000 WHERE run_id = 'run-1'", []
            ),
            ?assertMatch(
                [
                    #{~"scope" := ~"key", ~"remaining_micros" := 82_000},
                    #{~"scope" := ~"daily", ~"remaining_micros" := 0},
                    #{~"scope" := ~"run", ~"committed_micros" := 90_000, ~"remaining_micros" := 0}
                ],
                limits(Token, Run)
            ),
            ?assertMatch(
                [_, _, #{~"scope" := ~"run", ~"committed_micros" := 0}],
                limits(Token, [{"x-sekisho-run-id", "run-2"}])
            ),
            {ok, #{token := Other}} =
                sekisho_keys:issue(~"team-other", UpId, infinity, #{run_cost_limit_micros => 40_000}),
            ?assertEqual(
                [
                    #{
                        ~"scope" => ~"run",
                        ~"limit_micros" => 40_000,
                        ~"committed_micros" => 0,
                        ~"remaining_micros" => 40_000
                    }
                ],
                limits(Other, Run)
            )
        after
            application:unset_env(sekisho, spend_limit_micros)
        end
    end).

limits_refused(Config) ->
    UpId = stub_upstream(Config, ~"limits-refused"),
    {ok, #{id := PlainId, token := Plain}} = sekisho_keys:issue(~"team-limits", UpId, infinity),
    ?assertEqual([], limits(Plain, [])),
    [?assertMatch({200, _}, limits_get(Plain, [])) || _ <- lists:seq(1, 59)],
    ?assertMatch({429, _}, limits_get(Plain, [])),
    ok = sekisho_keys:revoke(PlainId),
    ?assertMatch({401, _}, limits_get(Plain, [])),
    {ok, #{token := Expired}} =
        sekisho_keys:issue(~"team-limits", UpId, infinity, #{
            expires_at => {{2020, 1, 1}, {0, 0, 0}}
        }),
    ?assertMatch({401, _}, limits_get(Expired, [])),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-limits", UpId, infinity, #{rpm_limit => 0}),
    ?assertMatch({401, _}, limits_get(~"sk-sekisho-x-y", [])),
    ?assertMatch({400, _}, limits_get(Token, [{"x-sekisho-run-id", "a b"}])),
    ?assertMatch({429, _}, limits_get(Token, [])).

limits(Token, Extra) ->
    {200, Body} = limits_get(Token, Extra),
    #{~"limits" := Limits} = json:decode(Body),
    Limits.

limits_get(Token, Extra) ->
    Url = "http://127.0.0.1:8080/v1/limits",
    Headers = [{"authorization", "Bearer " ++ binary_to_list(Token)} | Extra],
    {ok, {{_, Code, _}, _H, Resp}} =
        httpc:request(get, {Url, Headers}, [], [{body_format, binary}]),
    {Code, Resp}.

spend_limit_daily(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-daily"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{daily_cost_limit_micros => 30_000}),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg())),
        {Code, Body} = post("/anthropic/v1/messages", Token, spend_msg()),
        ?assertEqual(429, Code),
        ?assertEqual(
            #{~"error" => ~"spend limit exceeded", ~"limit" => ~"daily"}, json:decode(Body)
        ),
        %% spend from before today does not count
        {ok, _} = sekisho_repo:query(
            ~"UPDATE sekisho_usage_ledger SET inserted_at = now() - interval '2 days' WHERE virtual_key_id = $1",
            [KeyId]
        ),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg()))
    end).

spend_limit_run(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-run"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{run_cost_limit_micros => 30_000}),
        Run = fun(R) -> [{"x-sekisho-run-id", R}] end,
        {C0, B0} = post("/anthropic/v1/messages", Token, spend_msg()),
        ?assertEqual({400, #{~"error" => ~"run id required"}}, {C0, json:decode(B0)}),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg(), Run("run-a"))),
        {C1, B1} = post("/anthropic/v1/messages", Token, spend_msg(), Run("run-a")),
        ?assertEqual({429, ~"run"}, {C1, limit(B1)}),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg(), Run("run-b"))),
        ?assertMatch(
            [#{detail := #{~"limit" := ~"run", ~"run_id" := ~"run-a"}} | _],
            audit_rows(~"spend_limit_exceeded", KeyId)
        )
    end).

spend_limit_global(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-global"),
        {ok, [Row]} = sekisho_repo:query(
            ~"SELECT COALESCE(SUM(spent_cost_micros), 0)::bigint FROM sekisho_virtual_keys", []
        ),
        [Before] = maps:values(Row),
        application:set_env(sekisho, spend_limit_micros, Before + 30_000),
        try
            {ok, #{token := T1}} = sekisho_keys:issue(~"team-g1", UpId, infinity),
            {ok, #{token := T2}} = sekisho_keys:issue(~"team-g2", UpId, infinity),
            ?assertMatch({200, _}, post("/anthropic/v1/messages", T1, spend_msg())),
            %% a different key, but the gateway as a whole is out of room
            {Code, Body} = post("/anthropic/v1/messages", T2, spend_msg()),
            ?assertEqual({429, ~"global"}, {Code, limit(Body)})
        after
            application:unset_env(sekisho, spend_limit_micros)
        end
    end).

spend_unpriced_refused(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-unpriced"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        Msg = (spend_msg())#{~"model" => ~"not-in-the-table"},
        {Code, Body} = post("/anthropic/v1/messages", Token, Msg),
        ?assertEqual({400, #{~"error" => ~"model not priced"}}, {Code, json:decode(Body)}),
        ?assertEqual([], ledger_rows(KeyId)),
        %% without a spend limit an unpriced model still passes (ADR 0008)
        {ok, #{token := Free}} = sekisho_keys:issue(~"team-free", UpId, infinity),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Free, Msg))
    end).

spend_limits_via_admin(Config) ->
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    UpId = stub_upstream(Config, ~"spend-admin"),
    {C0, _} = admin_post("/admin/keys", ~"admin-secret-for-tests-0123456789", #{
        team => ~"t-sa", upstream_id => UpId, daily_cost_limit_micros => -1
    }),
    ?assertEqual(400, C0),
    {201, R} = admin_post("/admin/keys", ~"admin-secret-for-tests-0123456789", #{
        team => ~"t-sa",
        upstream_id => UpId,
        cost_limit_micros => 15_000_000,
        daily_cost_limit_micros => 1_000_000,
        run_cost_limit_micros => 750_000
    }),
    #{~"id" := KeyId} = json:decode(R),
    {ok, Key} = sekisho_upstreams_get_key(KeyId),
    ?assertMatch(
        #{
            cost_limit_micros := 15_000_000,
            daily_cost_limit_micros := 1_000_000,
            run_cost_limit_micros := 750_000,
            spent_cost_micros := 0
        },
        Key
    ).

%% Ten requests at once with room for one: each holds its worst case (~29_000
%% with the delay field) until charged, so only one is admitted.
spend_concurrent_requests_held(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-conc"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 30_000}),
        Msg = (spend_msg())#{~"model" => ~"slow-claude"},
        Self = self(),
        [
            spawn(fun() -> Self ! {done, post("/anthropic/v1/messages", Token, Msg)} end)
         || _ <- lists:seq(1, 10)
        ],
        Codes = [
            receive
                {done, {C, _}} -> C
            after 15000 -> timeout
            end
         || _ <- lists:seq(1, 10)
        ],
        ?assertEqual([200], [C || C <- Codes, C =:= 200]),
        ?assertEqual(9, length([C || C <- Codes, C =:= 429])),
        ?assertEqual(1, length(ledger_rows(KeyId))),
        ?assertEqual(0, reservations(KeyId))
    end).

spend_reservation_released(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-release"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        [
            ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg()))
         || _ <- [1, 2, 3]
        ],
        ?assertEqual(0, reservations(KeyId)),
        {ok, #{spent_cost_micros := 54_000}} = sekisho_upstreams_get_key(KeyId)
    end).

spend_streaming_charged(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-stream"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 30_000}),
        Msg = (spend_msg())#{~"stream" => true},
        {200, _CT, _} = post_stream("/anthropic/v1/messages", Token, Msg),
        ?assertEqual(0, reservations(KeyId)),
        {ok, #{spent_cost_micros := 18_000}} = sekisho_upstreams_get_key(KeyId),
        {Code, _CT2, Body} = post_stream("/anthropic/v1/messages", Token, Msg),
        ?assertEqual({429, ~"key"}, {Code, limit(Body)})
    end).

%% A model with a million-token window would hold far more than this limit, but
%% the request is small: its hold is its bytes plus the template margin, so it is
%% admitted. A request whose bytes push the hold past the limit is refused.
spend_hold_sized_by_request(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-sized"),
        {ok, #{token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 5_000_000}),
        Small = (spend_msg())#{~"model" => ~"wide-claude"},
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, Small)),
        Big = Small#{
            ~"messages" => [#{~"role" => ~"user", ~"content" => binary:copy(~"x", 2_000)}]
        },
        ?assertEqual(
            {429, ~"key"},
            begin
                {Code, Body} = post("/anthropic/v1/messages", Token, Big),
                {Code, limit(Body)}
            end
        )
    end).

%% Without `request_sized_hold`, or with an image, a document, thinking or a
%% deeply nested tool schema, a request holds the whole window again.
spend_hold_window_unless_text(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-window"),
        {ok, #{token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 5_000_000}),
        Small = (spend_msg())#{~"model" => ~"wide-claude"},
        Refused = fun(Body) ->
            {Code, Resp} = post("/anthropic/v1/messages", Token, Body),
            {Code, limit(Resp)}
        end,
        Image = #{
            ~"type" => ~"image",
            ~"source" => #{~"type" => ~"url", ~"url" => ~"https://example.com/a.png"}
        },
        Thinking = #{~"type" => ~"thinking", ~"thinking" => ~"x", ~"signature" => ~"s"},
        Document = #{
            ~"type" => ~"document",
            ~"source" => #{~"type" => ~"url", ~"url" => ~"https://example.com/a.pdf"}
        },
        Deep = nested(40),
        [
            ?assertEqual({429, ~"key"}, Refused(Body))
         || Body <- [
                Small#{~"model" => ~"wide-plain"},
                Small#{~"messages" => [#{~"role" => ~"user", ~"content" => [Image]}]},
                Small#{~"messages" => [#{~"role" => ~"assistant", ~"content" => [Thinking]}]},
                Small#{~"messages" => [#{~"role" => ~"user", ~"content" => [Document]}]},
                Small#{
                    ~"tools" => [
                        #{
                            ~"name" => ~"t",
                            ~"input_schema" => #{~"type" => ~"object", ~"default" => Deep}
                        }
                    ]
                }
            ]
        ],
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, Small))
    end).

spend_hold_sized_openai(Config) ->
    with_spend_pricing(fun() ->
        {ok, UpId} = sekisho_upstreams:create(#{
            name => ~"spend-sized-oa",
            format => ~"openai",
            base_url => ?config(stub_base, Config),
            auth_mode => ~"api_key",
            credential => ~"sk-stub"
        }),
        {ok, #{token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 5_000_000}),
        Call = #{
            ~"id" => ~"c1",
            ~"type" => ~"function",
            ~"function" => #{~"name" => ~"f", ~"arguments" => ~"{}"}
        },
        Body = #{
            ~"model" => ~"wide-claude",
            ~"max_tokens" => 10,
            ~"messages" => [
                #{~"role" => ~"user", ~"content" => ~"hi"},
                #{~"role" => ~"assistant", ~"content" => null, ~"tool_calls" => [Call]},
                #{~"role" => ~"tool", ~"tool_call_id" => ~"c1", ~"content" => ~"ok"}
            ]
        },
        ?assertMatch({200, _}, post("/openai/v1/chat/completions", Token, Body)),
        Audio = Body#{
            ~"messages" => [
                #{~"role" => ~"assistant", ~"content" => ~"x", ~"audio" => #{~"id" => ~"a1"}}
            ]
        },
        ?assertMatch({429, _}, post("/openai/v1/chat/completions", Token, Audio))
    end).

upstream_timeout_configurable(Config) ->
    UpId = stub_upstream(Config, ~"timeout-cfg"),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-t", UpId, infinity, #{}),
    Msg = #{~"model" => ~"slow-claude", ~"messages" => [], ~"max_tokens" => 10},
    try
        ok = application:set_env(sekisho, upstream_timeout_ms, 100),
        ?assertMatch({502, _}, post("/anthropic/v1/messages", Token, Msg)),
        ok = application:set_env(sekisho, upstream_timeout_ms, ~"oops"),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, Msg))
    after
        application:unset_env(sekisho, upstream_timeout_ms)
    end.

nested(0) -> [];
nested(N) -> [nested(N - 1)].

%% n = 3 triples the output part of the worst case: 3 x 10 output tokens plus
%% the input pushes it past a limit one choice would fit in.
spend_n_multiplies_worst_case(Config) ->
    with_spend_pricing(fun() ->
        {ok, UpId} = sekisho_upstreams:create(#{
            name => ~"spend-n",
            format => ~"openai",
            base_url => ?config(stub_base, Config),
            auth_mode => ~"api_key",
            credential => ~"sk-stub"
        }),
        {ok, #{token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 35_000}),
        One = spend_msg(),
        ?assertMatch({429, _}, post("/openai/v1/chat/completions", Token, One#{~"n" => 3})),
        ?assertMatch({200, _}, post("/openai/v1/chat/completions", Token, One))
    end).

spend_server_tools_refused(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-tools"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        Search = #{~"type" => ~"web_search_20250305", ~"name" => ~"web_search"},
        Custom = #{~"name" => ~"lookup", ~"input_schema" => #{~"type" => ~"object"}},
        Refused = [
            (spend_msg())#{~"tools" => [Custom, Search]},
            (spend_msg())#{~"tools" => ~"web_search"},
            (spend_msg())#{~"mcp_servers" => []},
            (spend_msg())#{~"container" => ~"c1"},
            (spend_msg())#{~"max_tokens" => 64000.0}
        ],
        [?assertMatch({400, _}, post("/anthropic/v1/messages", Token, M)) || M <- Refused],
        ?assertEqual([], ledger_rows(KeyId)),
        ?assertMatch(
            {200, _}, post("/anthropic/v1/messages", Token, (spend_msg())#{~"tools" => [Custom]})
        )
    end).

spend_default_price_not_enough(Config) ->
    Prev = application:get_env(sekisho, pricing),
    application:set_env(sekisho, pricing, #{
        default => #{input => 0, output => 0, cache_creation => 0, cache_read => 0}
    }),
    try
        UpId = stub_upstream(Config, ~"spend-default"),
        {ok, #{token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        {Code, Body} = post("/anthropic/v1/messages", Token, spend_msg()),
        ?assertEqual({400, #{~"error" => ~"model not priced"}}, {Code, json:decode(Body)})
    after
        case Prev of
            {ok, V} -> application:set_env(sekisho, pricing, V);
            undefined -> application:unset_env(sekisho, pricing)
        end
    end.

spend_invalid_global_fails_closed(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-bad-global"),
        {ok, #{token := Token}} = sekisho_keys:issue(~"team-spend", UpId, infinity),
        [
            begin
                application:set_env(sekisho, spend_limit_micros, Bad),
                try
                    {Code, Body} = post("/anthropic/v1/messages", Token, spend_msg()),
                    ?assertEqual({429, ~"global"}, {Code, limit(Body)})
                after
                    application:unset_env(sekisho, spend_limit_micros)
                end
            end
         || Bad <- ["15000000", 1.5e7, -1]
        ]
    end).

%% Spend that cannot be read is never room to spend.
spend_check_failure_refuses(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-db-down"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        {ok, _} = sekisho_repo:query(
            ~"ALTER TABLE sekisho_spend_reservations RENAME TO sekisho_spend_reservations_away", []
        ),
        try
            {Code, Body} = post("/anthropic/v1/messages", Token, spend_msg()),
            ?assertEqual(
                {503, #{~"error" => ~"spend check unavailable"}}, {Code, json:decode(Body)}
            ),
            ?assertEqual([], ledger_rows(KeyId))
        after
            {ok, _} = sekisho_repo:query(
                ~"ALTER TABLE sekisho_spend_reservations_away RENAME TO sekisho_spend_reservations",
                []
            )
        end
    end).

%% A reservation nobody renewed (its node died) is charged at its worst case
%% when it expires, not freed.
spend_expired_reservation_charged(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-expired"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 50_000}),
        {ok, _} = sekisho_repo:query(
            ~"INSERT INTO sekisho_spend_reservations (id, virtual_key_id, run_id, model, amount_micros, expires_at, inserted_at) VALUES ('orphan', $1, NULL, 'claude', 25000, now() - interval '1 second', now())",
            [KeyId]
        ),
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, spend_msg())),
        ?assertEqual(0, reservations(KeyId)),
        {ok, #{spent_cost_micros := 43_000}} = sekisho_upstreams_get_key(KeyId),
        ?assertMatch([_, _], ledger_rows(KeyId)),
        ?assertMatch({429, _}, post("/anthropic/v1/messages", Token, spend_msg()))
    end).

spend_unknown_field_refused(Config) ->
    with_spend_pricing(fun() ->
        {ok, UpId} = sekisho_upstreams:create(#{
            name => ~"spend-fields",
            format => ~"openai",
            base_url => ?config(stub_base, Config),
            auth_mode => ~"api_key",
            credential => ~"sk-stub"
        }),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        Msg = #{~"model" => ~"m", ~"messages" => [], ~"max_completion_tokens" => 10},
        Refused = [
            Msg#{~"service_tier" => ~"priority"},
            Msg#{~"modalities" => [~"text", ~"audio"]},
            Msg#{~"web_search_options" => #{}},
            Msg#{~"tools" => [#{~"google_search" => #{}}]}
        ],
        [?assertMatch({400, _}, post("/openai/v1/chat/completions", Token, M)) || M <- Refused],
        ?assertEqual([], ledger_rows(KeyId)),
        Fn = #{~"type" => ~"function", ~"function" => #{~"name" => ~"f"}},
        ?assertMatch({200, _}, post("/openai/v1/chat/completions", Token, Msg#{~"tools" => [Fn]}))
    end).

%% A 504 may come after the provider accepted and billed the request: it is
%% charged its estimate and not retried.
spend_gateway_timeout_charged(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-504"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        Msg = (spend_msg())#{~"model" => ~"timeout-claude"},
        ?assertMatch({504, _}, post("/anthropic/v1/messages", Token, Msg)),
        [#{cost_micros := Cost}] = ledger_rows(KeyId),
        ?assert(Cost > 0),
        ?assertEqual(0, reservations(KeyId))
    end).

%% A 2xx whose usage cannot be read may have cost anything up to the hold, so
%% it is charged the hold (100 + 10 tokens: 110_000), not the size-based
%% estimate (about 24_000).
spend_unknown_usage_charged_held(Config) ->
    with_spend_pricing(fun() ->
        UpId = stub_upstream(Config, ~"spend-unknown"),
        {ok, #{id := KeyId, token := Token}} =
            sekisho_keys:issue(~"team-spend", UpId, infinity, #{cost_limit_micros => 1_000_000}),
        Msg = (spend_msg())#{~"model" => ~"garbage-claude"},
        ?assertMatch({200, _}, post("/anthropic/v1/messages", Token, Msg)),
        ?assertMatch([#{cost_micros := 110_000}], ledger_rows(KeyId)),
        {ok, #{spent_cost_micros := 110_000}} = sekisho_upstreams_get_key(KeyId)
    end).

revoke_endpoint_disables_key(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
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
    {RC, _} = admin_post(Path, ~"admin-secret-for-tests-0123456789", #{}),
    ?assertEqual(200, RC),
    %% the revoked key now fails at the gateway
    {Code, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(401, Code).

expired_key_rejected_by_gateway(Config) ->
    Base = ?config(stub_base, Config),
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
    {C0, _} = admin_post("/admin/upstreams", ~"admin-secret-for-tests-0123456789", #{
        name => ~"via-api-userinfo",
        format => ~"anthropic",
        base_url => ~"https://api.anthropic.com@evil.example",
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    ?assertEqual(400, C0),
    {C1, R1} = admin_post("/admin/upstreams", ~"admin-secret-for-tests-0123456789", #{
        name => ~"exp-ep",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-x"
    }),
    ?assertEqual(201, C1),
    #{~"id" := UpId} = json:decode(R1),
    {C2, R2} = admin_post("/admin/keys", ~"admin-secret-for-tests-0123456789", #{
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
    os:putenv("SEKISHO_ADMIN_TOKEN", "admin-secret-for-tests-0123456789"),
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
    {Code, Resp} = admin_get("/admin/audit/verify", ~"admin-secret-for-tests-0123456789"),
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

base(Port) when is_integer(Port) ->
    list_to_binary("http://127.0.0.1:" ++ integer_to_list(Port)).

limit(Body) ->
    case json:decode(Body) of
        #{~"limit" := Limit} -> Limit;
        _ -> none
    end.

decoded({Code, Body}) ->
    {Code, json:decode(Body)}.

contains_marker(Row, Marker) ->
    Flat = iolist_to_binary(io_lib:format("~p", [Row])),
    binary:match(Flat, Marker) =/= nomatch.

stream_keeps_connection(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-keepalive",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-k", UpId, infinity),
    ok = logger:add_handler(key_capture, ?MODULE, #{config => #{pid => self()}}),
    try
        {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
        Body = iolist_to_binary(
            json:encode(#{~"model" => ~"claude", ~"messages" => [], ~"stream" => true})
        ),
        ok = gen_tcp:send(Sock, [
            ~"POST /anthropic/v1/messages HTTP/1.1\r\nhost: localhost\r\n",
            ~"authorization: Bearer ",
            Token,
            ~"\r\ncontent-type: application/json\r\ncontent-length: ",
            integer_to_binary(byte_size(Body)),
            ~"\r\n\r\n",
            Body
        ]),
        Stream = recv_until(Sock, ~"\r\n0\r\n\r\n", <<>>),
        ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Stream),
        ?assertNotEqual(nomatch, binary:match(Stream, ~"message_stop")),
        ok = gen_tcp:send(Sock, ~"GET /health HTTP/1.1\r\nhost: localhost\r\n\r\n"),
        Health = recv_until(Sock, ~"\r\n\r\n", <<>>),
        ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Health),
        ok = gen_tcp:close(Sock),
        ?assertEqual([], [Event || Event <- logged(), contains_marker(Event, Token)])
    after
        logger:remove_handler(key_capture)
    end.

oversized_body_not_logged(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-big",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(~"team-big", UpId, infinity),
    Prev = application:get_env(sekisho, max_body_bytes),
    application:set_env(sekisho, max_body_bytes, 8_000_000),
    ok = logger:add_handler(key_capture, ?MODULE, #{config => #{pid => self()}}),
    try
        Resp = raw_post(~"/anthropic/v1/messages", Token, binary:copy(~"a", 9_000_000)),
        ?assertMatch(<<"HTTP/1.1 413", _/binary>>, Resp),
        ?assertEqual([], [E || E <- logged(), contains_marker(E, Token)])
    after
        logger:remove_handler(key_capture),
        restore_env(max_body_bytes, Prev)
    end.

unauthenticated_body_not_read(_Config) ->
    Marker = ~"sk-sekisho-UNAUTH-MARKER-5e1d",
    ok = logger:add_handler(key_capture, ?MODULE, #{config => #{pid => self()}}),
    try
        Resp = raw_post(~"/anthropic/v1/messages", Marker, binary:copy(~"a", 9_000_000)),
        ?assertMatch(<<"HTTP/1.1 401", _/binary>>, Resp),
        ?assertEqual(
            [],
            [E || E <- logged(), contains_marker(E, Marker) orelse maps:get(level, E) =:= error]
        )
    after
        logger:remove_handler(key_capture)
    end.

disconnect_accounts_and_cancels(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-disconnect",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-dc", UpId, infinity),
    Body = iolist_to_binary(
        json:encode(#{
            ~"model" => ~"claude",
            ~"messages" => [],
            ~"stream" => true,
            ~"max_tokens" => 100,
            ~"sekisho_test_slow_key" => ~"dc"
        })
    ),
    {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
    ok = gen_tcp:send(Sock, request(~"/anthropic/v1/messages", Token, Body)),
    First = recv_until(Sock, ~"message_start", <<>>),
    ?assertMatch(<<"HTTP/1.1 200", _/binary>>, First),
    ok = gen_tcp:close(Sock),
    [Row] = wait_for(fun() -> ledger_rows(KeyId) end),
    %% input from message_start, output unknown so charged as max_tokens
    ?assertEqual(11, maps:get(input_tokens, Row)),
    ?assertEqual(100, maps:get(output_tokens, Row)),
    {ok, Key} = sekisho_upstreams_get_key(KeyId),
    ?assertEqual(111, maps:get(spent_tokens, Key)),
    ?assertMatch([_], wait_for(fun() -> ets:lookup(sekisho_stub_state, {closed, ~"dc"}) end)).

killed_stream_still_accounted(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-killed",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-kill", UpId, infinity),
    BodyMap = #{
        ~"model" => ~"claude",
        ~"messages" => [],
        ~"stream" => true,
        ~"max_tokens" => 100,
        ~"sekisho_test_slow_key" => ~"kill",
        ~"sekisho_test_cache" => true
    },
    {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
    try
        Body = iolist_to_binary(json:encode(BodyMap)),
        ok = gen_tcp:send(Sock, request(~"/anthropic/v1/messages", Token, Body)),
        _ = recv_until(Sock, ~"message_start", <<>>),
        %% what Cowboy does to a request process stuck waiting for a data ack
        [Pid] = streaming(),
        exit(Pid, kill),
        [Row] = wait_for(fun() -> ledger_rows(KeyId) end),
        %% the input message_start reported survives the kill (sekisho#41)
        ?assertNotEqual(11, byte_size(Body) div 4),
        ?assertEqual(11, maps:get(input_tokens, Row)),
        ?assertEqual(30, maps:get(cache_creation_tokens, Row)),
        ?assertEqual(120, maps:get(cache_read_tokens, Row)),
        ?assertEqual(100, maps:get(output_tokens, Row)),
        ?assertMatch(
            [_], wait_for(fun() -> ets:lookup(sekisho_stub_state, {closed, ~"kill"}) end)
        )
    after
        gen_tcp:close(Sock)
    end.

%% A later start whose count is not a count clears the input seen, so a kill
%% charges the estimate again.
killed_stream_cleared_input_estimated(Config) ->
    UpId = stub_upstream(Config, ~"stub-killed-bad"),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-kill-bad", UpId, infinity),
    BodyMap = #{
        ~"model" => ~"claude",
        ~"messages" => [],
        ~"stream" => true,
        ~"max_tokens" => 100,
        ~"sekisho_test_slow_key" => ~"kill-bad",
        ~"sekisho_test_bad_start" => true
    },
    {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
    try
        Body = iolist_to_binary(json:encode(BodyMap)),
        ok = gen_tcp:send(Sock, request(~"/anthropic/v1/messages", Token, Body)),
        _ = recv_until(Sock, ~"\"x\"", <<>>),
        [Pid] = streaming(),
        exit(Pid, kill),
        [Row] = wait_for(fun() -> ledger_rows(KeyId) end),
        ?assertEqual(byte_size(Body) div 4, maps:get(input_tokens, Row))
    after
        gen_tcp:close(Sock)
    end.

streaming() ->
    [
        P
     || P <- processes(),
        {dictionary, D} <- [process_info(P, dictionary)],
        proplists:get_value(sekisho_streamed, D) =:= true
    ].

accounting_failure_still_limits(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-acct-fail",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} =
        sekisho_keys:issue(~"team-af", UpId, infinity, #{tpm_limit => 10}),
    {ok, _} = sekisho_repo:query(
        ~"ALTER TABLE sekisho_usage_ledger ADD CONSTRAINT ct_reject_af CHECK (team <> 'team-af')",
        []
    ),
    try
        {C1, _} = post("/anthropic/v1/messages", Token, #{
            ~"model" => ~"claude", ~"messages" => []
        }),
        ?assertEqual(200, C1)
    after
        {ok, _} = sekisho_repo:query(
            ~"ALTER TABLE sekisho_usage_ledger DROP CONSTRAINT ct_reject_af", []
        )
    end,
    ?assertEqual([], ledger_rows(KeyId)),
    %% tpm 10: the 18 tokens of the failed-to-record request still fill the window
    {C2, _} = post("/anthropic/v1/messages", Token, #{~"model" => ~"claude", ~"messages" => []}),
    ?assertEqual(429, C2),
    {ok, AuditRows} = sekisho_repo:all(kura_query:from(sekisho_audit_schema)),
    ?assertMatch(
        [_],
        [
            R
         || #{event := ~"accounting_failed", virtual_key_id := Id} = R <- AuditRows, Id =:= KeyId
        ]
    ).

long_model_rejected(Config) ->
    Base = ?config(stub_base, Config),
    {ok, UpId} = sekisho_upstreams:create(#{
        name => ~"stub-long-model",
        format => ~"anthropic",
        base_url => Base,
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(~"team-lm", UpId, infinity),
    {Code, Resp} = post("/anthropic/v1/messages", Token, #{
        ~"model" => binary:copy(~"m", 256), ~"messages" => []
    }),
    ?assertEqual(400, Code),
    ?assertEqual(#{~"error" => ~"invalid model"}, json:decode(Resp)),
    ?assertEqual([], ledger_rows(KeyId)).

lane_get_not_allowed(_Config) ->
    [
        begin
            {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
            ok = gen_tcp:send(Sock, [~"GET ", Path, ~" HTTP/1.1\r\nhost: localhost\r\n\r\n"]),
            Resp = recv_until(Sock, ~"\r\n\r\n", <<>>),
            ok = gen_tcp:close(Sock),
            ?assertMatch(<<"HTTP/1.1 405", _/binary>>, Resp),
            ?assertNotEqual(nomatch, binary:match(Resp, ~"allow: POST"))
        end
     || Path <- [~"/anthropic/v1/messages", ~"/openai/v1/chat/completions"]
    ].

abandoned_stream_charged_cap(Config) ->
    {KeyId, Token} = stub_key(Config, ~"openai", ~"team-abandon"),
    Body = iolist_to_binary(
        json:encode(#{
            ~"model" => ~"gpt",
            ~"messages" => [],
            ~"stream" => true,
            ~"sekisho_test_flood" => true
        })
    ),
    {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}, {recbuf, 1024}]),
    ok = gen_tcp:send(Sock, request(~"/openai/v1/chat/completions", Token, Body)),
    timer:sleep(1500),
    ok = gen_tcp:close(Sock),
    [Row] = wait_for(fun() -> ledger_rows(KeyId) end, 150),
    ?assert(maps:get(output_tokens, Row) >= 4096).

openai_output_capped(Config) ->
    {_KeyId, Token} = stub_key(Config, ~"openai", ~"team-cap"),
    Chat = #{~"model" => ~"gpt", ~"messages" => []},
    {200, _} = post("/openai/v1/chat/completions", Token, Chat#{
        ~"sekisho_test_record_key" => ~"cap-default"
    }),
    {200, _} = post("/openai/v1/chat/completions", Token, Chat#{
        ~"max_tokens" => 50, ~"sekisho_test_record_key" => ~"cap-client"
    }),
    ?assertMatch(
        [{_, #{~"max_completion_tokens" := 4096}}],
        ets:lookup(sekisho_stub_state, {sent, ~"cap-default"})
    ),
    [{_, Client}] = ets:lookup(sekisho_stub_state, {sent, ~"cap-client"}),
    ?assertMatch(#{~"max_tokens" := 50}, Client),
    ?assertNotMatch(#{~"max_completion_tokens" := _}, Client).

non_streamed_disconnect_accounted(Config) ->
    {KeyId, Token} = stub_key(Config, ~"anthropic", ~"team-ns-dc"),
    Body = iolist_to_binary(
        json:encode(#{
            ~"model" => ~"claude",
            ~"messages" => [],
            ~"max_tokens" => 10,
            ~"sekisho_test_delay_ms" => 1000
        })
    ),
    {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
    ok = gen_tcp:send(Sock, request(~"/anthropic/v1/messages", Token, Body)),
    timer:sleep(300),
    ok = gen_tcp:close(Sock),
    [Row] = wait_for(fun() -> ledger_rows(KeyId) end),
    ?assertMatch(#{input_tokens := 11, output_tokens := 7}, Row).

dense_body_killed(Config) ->
    {KeyId, Token} = stub_key(Config, ~"anthropic", ~"team-dense"),
    Body = iolist_to_binary([
        ~"{\"model\":\"claude\",\"max_tokens\":10,\"messages\":[",
        binary:copy(~"0,", 15_000_000),
        ~"0]}"
    ]),
    erlang:garbage_collect(),
    Before = erlang:memory(processes),
    Resp = raw_post(~"/anthropic/v1/messages", Token, Body),
    ?assertMatch(<<"HTTP/1.1 500", _/binary>>, Resp),
    ?assert(erlang:memory(processes) - Before < 100_000_000),
    ?assertEqual([], ledger_rows(KeyId)).

large_image_body_accepted(Config) ->
    {KeyId, Token} = stub_key(Config, ~"anthropic", ~"team-image"),
    Image = #{
        ~"type" => ~"image",
        ~"source" => #{
            ~"type" => ~"base64",
            ~"media_type" => ~"image/png",
            ~"data" => binary:copy(~"QUFB", 7_250_000)
        }
    },
    {Code, _} = post("/anthropic/v1/messages", Token, #{
        ~"model" => ~"claude",
        ~"max_tokens" => 10,
        ~"messages" => [#{~"role" => ~"user", ~"content" => [Image]}]
    }),
    ?assertEqual(200, Code),
    ?assertMatch([_], ledger_rows(KeyId)).

body_stall_times_out(Config) ->
    {_KeyId, Token} = stub_key(Config, ~"anthropic", ~"team-stall"),
    with_body_timeout(fun() ->
        {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
        ok = gen_tcp:send(Sock, headers(~"/anthropic/v1/messages", Token, 100)),
        Resp = recv_until(Sock, ~"\r\n\r\n", <<>>),
        ok = gen_tcp:close(Sock),
        ?assertMatch(<<"HTTP/1.1 408", _/binary>>, Resp)
    end).

body_trickle_times_out(Config) ->
    {_KeyId, Token} = stub_key(Config, ~"anthropic", ~"team-trickle"),
    with_body_timeout(fun() ->
        {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
        ok = gen_tcp:send(Sock, headers(~"/anthropic/v1/messages", Token, 100)),
        Trickle = spawn(fun() -> trickle(Sock, 100) end),
        try
            Resp = recv_until(Sock, ~"\r\n\r\n", <<>>),
            ?assertMatch(<<"HTTP/1.1 408", _/binary>>, Resp)
        after
            exit(Trickle, kill),
            gen_tcp:close(Sock)
        end
    end).

stream_options_not_map_rejected(Config) ->
    {KeyId, Token} = stub_key(Config, ~"openai", ~"team-so"),
    {Code, Resp} = post("/openai/v1/chat/completions", Token, #{
        ~"model" => ~"gpt", ~"messages" => [], ~"stream" => true, ~"stream_options" => ~"x"
    }),
    ?assertEqual(400, Code),
    ?assertEqual(#{~"error" => ~"invalid stream_options"}, json:decode(Resp)),
    ?assertEqual([], ledger_rows(KeyId)).

logprobs_flood_charged(Config) ->
    {KeyId, Token} = stub_key(Config, ~"openai", ~"team-logprobs"),
    Sampler = spawn_link(fun() -> sample(0) end),
    {Code, _CT, Resp} = post_stream("/openai/v1/chat/completions", Token, #{
        ~"model" => ~"gpt",
        ~"messages" => [],
        ~"stream" => true,
        ~"logprobs" => true,
        ~"top_logprobs" => 20,
        ~"sekisho_test_logprobs" => 20_000
    }),
    Sampler ! {stop, self()},
    MaxHeap =
        receive
            {heap, Words} -> Words
        end,
    ?assertEqual(200, Code),
    ?assert(byte_size(Resp) > 20_000_000),
    ?assertMatch([#{input_tokens := 13, output_tokens := 20_000}], ledger_rows(KeyId)),
    ct:pal("stream process peak heap: ~p words", [MaxHeap]),
    ?assert(MaxHeap > 0),
    ?assert(MaxHeap < 2_097_152).

sample(Max) ->
    Heaps = [W || P <- streaming(), {total_heap_size, W} <- [process_info(P, total_heap_size)]],
    receive
        {stop, From} -> From ! {heap, lists:max([Max | Heaps])}
    after 5 ->
        sample(lists:max([Max | Heaps]))
    end.

large_embeddings_charged(Config) ->
    {KeyId, Token} = stub_key(Config, ~"openai", ~"team-big-emb"),
    {Code, Resp} = post("/openai/v1/embeddings", Token, #{
        ~"model" => ~"emb", ~"input" => [~"a"], ~"sekisho_test_embeddings" => [2048, 1536]
    }),
    ?assertEqual(200, Code),
    ?assert(byte_size(Resp) > 2048 * 1536 * 12),
    ?assertMatch(<<"{\"object\":\"list\",\"data\":[", _/binary>>, Resp),
    ?assertMatch([#{input_tokens := 9, output_tokens := 0}], ledger_rows(KeyId)).

undecodable_response_estimated(Config) ->
    {KeyId, Token} = stub_key(Config, ~"openai", ~"team-garbage"),
    BodyMap = #{
        ~"model" => ~"gpt",
        ~"messages" => [],
        ~"n" => 3,
        ~"max_completion_tokens" => 10,
        ~"sekisho_test_garbage" => true
    },
    ok = logger:add_handler(key_capture, ?MODULE, #{config => #{pid => self()}}),
    try
        {Code, Resp} = post("/openai/v1/chat/completions", Token, BodyMap),
        ?assertEqual(200, Code),
        ?assertEqual(~"<html>not json</html>", Resp),
        ?assertEqual([], [E || E <- logged(), contains_marker(E, ~"not json")])
    after
        logger:remove_handler(key_capture)
    end,
    [Row] = ledger_rows(KeyId),
    ?assertEqual(iolist_size(json:encode(BodyMap)) div 4, maps:get(input_tokens, Row)),
    ?assertEqual(30, maps:get(output_tokens, Row)),
    {ok, AuditRows} = sekisho_repo:all(kura_query:from(sekisho_audit_schema)),
    ?assertMatch(
        [_],
        [R || #{event := ~"usage_estimated", virtual_key_id := Id} = R <- AuditRows, Id =:= KeyId]
    ).

invalid_n_rejected(Config) ->
    {KeyId, Token} = stub_key(Config, ~"openai", ~"team-n"),
    Chat = #{~"model" => ~"gpt", ~"messages" => []},
    [
        begin
            {Code, Resp} = post("/openai/v1/chat/completions", Token, Chat#{~"n" => N}),
            ?assertEqual(400, Code),
            ?assertEqual(#{~"error" => ~"invalid n"}, json:decode(Resp))
        end
     || N <- [0, 129, -1, ~"2", 1.5, null]
    ],
    ?assertEqual([], ledger_rows(KeyId)),
    ?assertMatch({200, _}, post("/openai/v1/chat/completions", Token, Chat#{~"n" => 128})).

stream_not_boolean_rejected(Config) ->
    {KeyId, Token} = stub_key(Config, ~"openai", ~"team-stream-type"),
    [
        begin
            {Code, Resp} = post("/openai/v1/chat/completions", Token, #{
                ~"model" => ~"gpt", ~"messages" => [], ~"stream" => S
            }),
            ?assertEqual(400, Code),
            ?assertEqual(#{~"error" => ~"invalid stream"}, json:decode(Resp))
        end
     || S <- [~"true", 1, null]
    ],
    ?assertEqual([], ledger_rows(KeyId)).

trickle(_Sock, 0) ->
    ok;
trickle(Sock, N) ->
    _ = gen_tcp:send(Sock, ~" "),
    timer:sleep(200),
    trickle(Sock, N - 1).

with_body_timeout(Fun) ->
    Prev = application:get_env(sekisho, body_timeout_ms),
    application:set_env(sekisho, body_timeout_ms, 1000),
    try
        Fun()
    after
        restore_env(body_timeout_ms, Prev)
    end.

headers(Path, Token, Length) ->
    [
        ~"POST ",
        Path,
        ~" HTTP/1.1\r\nhost: localhost\r\nauthorization: Bearer ",
        Token,
        ~"\r\ncontent-type: application/json\r\ncontent-length: ",
        integer_to_binary(Length),
        ~"\r\n\r\n"
    ].

stub_key(Config, Format, Team) ->
    {ok, UpId} = sekisho_upstreams:create(#{
        name => Team,
        format => Format,
        base_url => ?config(stub_base, Config),
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    {ok, #{id := KeyId, token := Token}} = sekisho_keys:issue(Team, UpId, infinity),
    {KeyId, Token}.

raw_post(Path, Token, Body) ->
    {ok, Sock} = gen_tcp:connect("127.0.0.1", 8080, [binary, {active, false}]),
    Sender = spawn(fun() -> gen_tcp:send(Sock, request(Path, Token, Body)) end),
    try
        recv_until(Sock, ~"\r\n\r\n", <<>>)
    after
        exit(Sender, kill),
        gen_tcp:close(Sock)
    end.

request(Path, Token, Body) ->
    [
        ~"POST ",
        Path,
        ~" HTTP/1.1\r\nhost: localhost\r\nauthorization: Bearer ",
        Token,
        ~"\r\ncontent-type: application/json\r\ncontent-length: ",
        integer_to_binary(byte_size(Body)),
        ~"\r\n\r\n",
        Body
    ].

wait_for(Fun) ->
    wait_for(Fun, 50).

wait_for(Fun, 0) ->
    Fun();
wait_for(Fun, N) ->
    case Fun() of
        [] ->
            timer:sleep(100),
            wait_for(Fun, N - 1);
        Found ->
            Found
    end.

restore_env(Key, {ok, V}) -> application:set_env(sekisho, Key, V);
restore_env(Key, undefined) -> application:unset_env(sekisho, Key).

log(Event, #{config := #{pid := Pid}}) ->
    Pid ! {logged, Event}.

logged() ->
    receive
        {logged, Event} -> [Event | logged()]
    after 500 -> []
    end.

recv_until(Sock, End, Acc) ->
    case binary:match(Acc, End) of
        nomatch ->
            {ok, <<Data/binary>>} = gen_tcp:recv(Sock, 0, 5000),
            recv_until(Sock, End, <<Acc/binary, Data/binary>>);
        _ ->
            Acc
    end.

%% HTTPS_PROXY routes the upstream call through the proxy as a CONNECT to the
%% upstream's host (ADR 0016). The fake proxy refuses the tunnel, so the client
%% gets a 5xx, but the CONNECT line shows where the call went.
upstream_call_goes_through_proxy(_Config) ->
    with_fake_proxy(fun() ->
        Token = proxied_key(~"via-proxy", ~"https://upstream.example/v1"),
        {Code, _} = post("/openai/v1/chat/completions", Token, #{
            ~"model" => ~"m", ~"messages" => []
        }),
        ?assert(Code >= 500),
        receive
            {connect, Data} ->
                [Line | _] = binary:split(Data, ~"\r\n"),
                ?assertEqual(~"CONNECT upstream.example:443 HTTP/1.1", Line),
                ?assertEqual(nomatch, binary:match(Data, ~"sk-proxy"))
        after 5000 -> ct:fail(no_connect_seen)
        end
    end).

%% Without SNI the upstream's certificate would be checked against the proxy's
%% address, so an IP-literal upstream is never sent through the proxy.
ip_upstream_not_proxied(_Config) ->
    with_fake_proxy(fun() ->
        Token = proxied_key(~"via-proxy-ip", ~"https://203.0.113.9/v1"),
        {Code, Body} = post("/openai/v1/chat/completions", Token, #{
            ~"model" => ~"m", ~"messages" => []
        }),
        ?assertEqual({502, #{~"error" => ~"upstream error"}}, {Code, json:decode(Body)}),
        receive
            {connect, _} -> ct:fail(ip_upstream_proxied)
        after 500 -> ok
        end
    end).

%% The proxy belongs to sekisho's HTTP client: when its manager dies, the
%% supervisor starts it again with the proxy, so calls never go out direct.
proxy_survives_client_restart(_Config) ->
    with_fake_proxy(fun() ->
        Manager = persistent_term:get({sekisho_http, profile}),
        exit(Manager, kill),
        ok = await_restart(Manager, 50),
        Token = proxied_key(~"via-proxy-restart", ~"https://upstream.example/v1"),
        {Code, _} = post("/openai/v1/chat/completions", Token, #{
            ~"model" => ~"m", ~"messages" => []
        }),
        ?assert(Code >= 500),
        receive
            {connect, Data} ->
                ?assertMatch(
                    [~"CONNECT upstream.example:443 HTTP/1.1" | _], binary:split(Data, ~"\r\n")
                )
        after 5000 -> ct:fail(no_connect_after_restart)
        end
    end).

await_restart(_Old, 0) ->
    {error, not_restarted};
await_restart(Old, N) ->
    case persistent_term:get({sekisho_http, profile}) of
        Pid when Pid =/= Old -> ok;
        _ ->
            timer:sleep(20),
            await_restart(Old, N - 1)
    end.

proxied_key(Name, BaseUrl) ->
    {ok, UpId} = sekisho_upstreams:create(#{
        name => Name,
        format => ~"openai",
        base_url => BaseUrl,
        auth_mode => ~"api_key",
        credential => ~"sk-proxy"
    }),
    {ok, #{token := Token}} = sekisho_keys:issue(<<Name/binary, "-team">>, UpId, infinity),
    Token.

%% Runs Fun with HTTPS_PROXY pointing at a fake proxy that reports what it
%% receives and refuses every tunnel. sekisho's HTTP client is restarted so it
%% reads the variable, and again afterwards without it.
with_fake_proxy(Fun) ->
    Self = self(),
    {ok, Listen} = gen_tcp:listen(0, [
        binary, {active, false}, {reuseaddr, true}, {ip, {127, 0, 0, 1}}
    ]),
    {ok, Port} = inet:port(Listen),
    Proxy = spawn_link(fun() -> fake_proxy(Listen, Self) end),
    ok = gen_tcp:controlling_process(Listen, Proxy),
    os:putenv("HTTPS_PROXY", "http://127.0.0.1:" ++ integer_to_list(Port)),
    try
        ok = restart_http(),
        Fun()
    after
        os:unsetenv("HTTPS_PROXY"),
        ok = restart_http(),
        unlink(Proxy),
        exit(Proxy, kill)
    end.

restart_http() ->
    ok = supervisor:terminate_child(sekisho_sup, sekisho_http),
    {ok, _} = supervisor:restart_child(sekisho_sup, sekisho_http),
    ok.

fake_proxy(Listen, Parent) ->
    case gen_tcp:accept(Listen, 10000) of
        {ok, Sock} ->
            {ok, Data} = gen_tcp:recv(Sock, 0, 5000),
            Parent ! {connect, Data},
            ok = gen_tcp:send(Sock, ~"HTTP/1.1 403 Forbidden\r\ncontent-length: 0\r\n\r\n"),
            gen_tcp:close(Sock),
            fake_proxy(Listen, Parent);
        {error, _} ->
            ok
    end.

%% --- helpers ---

admin_get(Path, Token) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Headers = [{"authorization", "Bearer " ++ binary_to_list(Token)}],
    {ok, {{_, Code, _}, _H, Resp}} =
        httpc:request(get, {Url, Headers}, [], [{body_format, binary}]),
    {Code, Resp}.

post_stream(Path, Token, BodyMap) ->
    post_stream(Path, Token, BodyMap, []).

post_stream(Path, Token, BodyMap, Extra) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Body = iolist_to_binary(json:encode(BodyMap)),
    Headers = [{"x-api-key", binary_to_list(Token)} | Extra],
    {ok, {{_, Code, _}, RespHeaders, Resp}} =
        httpc:request(post, {Url, Headers, "application/json", Body}, [], [{body_format, binary}]),
    {Code, content_type(RespHeaders), Resp}.

content_type(Headers) ->
    case lists:keyfind("content-type", 1, Headers) of
        {_, Value} when is_list(Value) -> list_to_binary(Value);
        false -> ~""
    end.

admin_post(Path, Token, BodyMap) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Body = iolist_to_binary(json:encode(BodyMap)),
    Headers = [{"authorization", "Bearer " ++ binary_to_list(Token)}],
    {ok, {{_, Code, _}, _H, Resp}} =
        httpc:request(post, {Url, Headers, "application/json", Body}, [], [{body_format, binary}]),
    {Code, Resp}.

post(Path, Token, BodyMap) ->
    post(Path, Token, BodyMap, []).

post(Path, Token, BodyMap, Extra) ->
    Url = "http://127.0.0.1:8080" ++ Path,
    Body = iolist_to_binary(json:encode(BodyMap)),
    Headers = [{"x-api-key", binary_to_list(Token)} | Extra],
    {ok, {{_, Code, _}, _H, Resp}} =
        httpc:request(post, {Url, Headers, "application/json", Body}, [], [{body_format, binary}]),
    {Code, Resp}.

spend_msg() ->
    #{~"model" => ~"claude", ~"messages" => [], ~"max_tokens" => 10}.

with_spend_pricing(Fun) ->
    Prev = application:get_env(sekisho, pricing),
    Rate = 1_000_000_000,
    %% A 12-token context window keeps each worst case at 22_000 (12 input and
    %% 10 output tokens at 1_000 micros each); a request is charged 18_000.
    Rates = #{
        input => Rate,
        output => Rate,
        cache_creation => Rate,
        cache_read => Rate,
        context_tokens => 12
    },
    application:set_env(sekisho, pricing, #{
        ~"claude" => Rates,
        ~"slow-claude" => Rates,
        ~"timeout-claude" => Rates,
        ~"garbage-claude" => Rates#{context_tokens => 100},
        ~"wide-claude" => Rates#{context_tokens => 1_000_000, request_sized_hold => true},
        ~"wide-plain" => Rates#{context_tokens => 1_000_000},
        ~"m" => Rates
    }),
    try
        Fun()
    after
        case Prev of
            {ok, V} -> application:set_env(sekisho, pricing, V);
            undefined -> application:unset_env(sekisho, pricing)
        end
    end.

audit_rows(Event, KeyId) ->
    Q0 = kura_query:from(sekisho_audit_schema),
    Q1 = kura_query:where(kura_query:where(Q0, {event, '=', Event}), {virtual_key_id, '=', KeyId}),
    {ok, Rows} = sekisho_repo:all(Q1),
    [R#{detail => decode_detail(maps:get(detail, R, #{}))} || R <- Rows].

reservations(KeyId) ->
    {ok, [Row]} = sekisho_repo:query(
        ~"SELECT COUNT(*)::bigint AS n FROM sekisho_spend_reservations WHERE virtual_key_id = $1", [
            KeyId
        ]
    ),
    [N] = maps:values(Row),
    N.

decode_detail(D) when is_binary(D) -> json:decode(D);
decode_detail(D) -> D.

stub_upstream(Config, Name) ->
    {ok, UpId} = sekisho_upstreams:create(#{
        name => Name,
        format => ~"anthropic",
        base_url => ?config(stub_base, Config),
        auth_mode => ~"api_key",
        credential => ~"sk-stub"
    }),
    UpId.

ledger_rows(KeyId) ->
    Q0 = kura_query:from(sekisho_usage_schema),
    Q1 = kura_query:where(Q0, {virtual_key_id, '=', KeyId}),
    {ok, Rows} = sekisho_repo:all(Q1),
    Rows.

sekisho_upstreams_get_key(KeyId) ->
    sekisho_repo:get(sekisho_virtual_key_schema, KeyId).
