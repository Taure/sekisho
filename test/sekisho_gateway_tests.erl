-module(sekisho_gateway_tests).
-include_lib("eunit/include/eunit.hrl").

%% --- key_from_headers ---

key_from_bearer_test() ->
    ?assertEqual(
        {ok, ~"vk123"}, sekisho_gateway:key_from_headers(#{~"authorization" => ~"Bearer vk123"})
    ).

key_from_x_api_key_test() ->
    ?assertEqual({ok, ~"vk456"}, sekisho_gateway:key_from_headers(#{~"x-api-key" => ~"vk456"})).

key_absent_test() ->
    ?assertEqual(error, sekisho_gateway:key_from_headers(#{~"accept" => ~"application/json"})).

%% --- target_url ---

target_anthropic_public_test() ->
    ?assertEqual(
        ~"https://api.anthropic.com/v1/messages",
        sekisho_gateway:target_url(
            ~"anthropic", chat, ~"api_key", ~"https://api.anthropic.com", #{}, false
        )
    ).

target_openai_public_test() ->
    ?assertEqual(
        ~"https://gen.googleapis.com/v1beta/openai/chat/completions",
        sekisho_gateway:target_url(
            ~"openai", chat, ~"api_key", ~"https://gen.googleapis.com/v1beta/openai", #{}, false
        )
    ).

target_openai_embeddings_test() ->
    ?assertEqual(
        ~"https://gen.googleapis.com/v1beta/openai/embeddings",
        sekisho_gateway:target_url(
            ~"openai",
            embeddings,
            ~"api_key",
            ~"https://gen.googleapis.com/v1beta/openai",
            #{},
            false
        )
    ).

target_anthropic_vertex_test() ->
    Base = ~"https://eu-aiplatform.googleapis.com/v1/projects/p/locations/eu",
    ?assertEqual(
        <<Base/binary, "/publishers/anthropic/models/claude-x:rawPredict">>,
        sekisho_gateway:target_url(
            ~"anthropic", chat, ~"gcp_oauth", Base, #{~"model" => ~"claude-x"}, false
        )
    ).

target_anthropic_vertex_stream_test() ->
    Base = ~"https://eu-aiplatform.googleapis.com/v1/projects/p/locations/eu",
    Url = sekisho_gateway:target_url(
        ~"anthropic", chat, ~"gcp_oauth", Base, #{~"model" => ~"claude-x"}, true
    ),
    ?assertEqual(nomatch =/= binary:match(Url, ~":streamRawPredict"), true).

%% --- rewrite_body ---

rewrite_vertex_anthropic_test() ->
    Out = sekisho_gateway:rewrite_body(
        ~"anthropic", ~"gcp_oauth", #{~"model" => ~"claude-x", ~"max_tokens" => 10}, false
    ),
    ?assertNot(maps:is_key(~"model", Out)),
    ?assertEqual(~"vertex-2023-10-16", maps:get(~"anthropic_version", Out)).

rewrite_openai_stream_injects_usage_test() ->
    Out = sekisho_gateway:rewrite_body(~"openai", ~"api_key", #{~"model" => ~"gemini"}, true),
    ?assertEqual(true, maps:get(~"include_usage", maps:get(~"stream_options", Out))).

rewrite_noop_test() ->
    In = #{~"model" => ~"claude", ~"max_tokens" => 5},
    ?assertEqual(In, sekisho_gateway:rewrite_body(~"anthropic", ~"api_key", In, false)).

%% --- usage ---

usage_anthropic_test() ->
    ?assertEqual(
        #{input => 11, output => 7, cache_creation => 0, cache_read => 0},
        sekisho_gateway:usage(~"anthropic", chat, #{
            ~"usage" => #{~"input_tokens" => 11, ~"output_tokens" => 7}
        })
    ).

usage_anthropic_cached_test() ->
    ?assertEqual(
        #{input => 11, output => 7, cache_creation => 30, cache_read => 120},
        sekisho_gateway:usage(~"anthropic", chat, #{
            ~"usage" => #{
                ~"input_tokens" => 11,
                ~"output_tokens" => 7,
                ~"cache_creation_input_tokens" => 30,
                ~"cache_read_input_tokens" => 120
            }
        })
    ).

usage_openai_test() ->
    ?assertEqual(
        #{input => 13, output => 5, cache_creation => 0, cache_read => 0},
        sekisho_gateway:usage(~"openai", chat, #{
            ~"usage" => #{~"prompt_tokens" => 13, ~"completion_tokens" => 5}
        })
    ).

usage_openai_embeddings_test() ->
    %% embeddings carry only prompt_tokens; output is 0
    ?assertEqual(
        #{input => 9, output => 0, cache_creation => 0, cache_read => 0},
        sekisho_gateway:usage(~"openai", embeddings, #{
            ~"usage" => #{~"prompt_tokens" => 9, ~"total_tokens" => 9}
        })
    ).

usage_missing_test() ->
    ?assertEqual(
        #{input => 0, output => 0, cache_creation => 0, cache_read => 0},
        sekisho_gateway:usage(~"anthropic", chat, #{~"content" => []})
    ).

stream_usage_anthropic_cached_test() ->
    Body =
        ~"event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":11,\"cache_creation_input_tokens\":30,\"cache_read_input_tokens\":120,\"output_tokens\":1}}}\n\nevent: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\n",
    ?assertEqual(
        #{input => 11, output => 7, cache_creation => 30, cache_read => 120},
        sekisho_gateway:stream_usage(~"anthropic", Body)
    ).

%% --- retryable (ADR 0009) ---

retryable_on_transport_error_test() ->
    ?assert(sekisho_gateway:retryable({error, timeout})).

retryable_on_429_test() ->
    ?assert(sekisho_gateway:retryable({ok, {{~"HTTP/1.1", 429, ~"Too Many Requests"}, [], ~"{}"}})).

retryable_on_5xx_test() ->
    ?assert(sekisho_gateway:retryable({ok, {{~"HTTP/1.1", 503, ~"x"}, [], ~"{}"}})),
    ?assert(sekisho_gateway:retryable({ok, {{~"HTTP/1.1", 500, ~"x"}, [], ~"{}"}})).

not_retryable_on_2xx_test() ->
    ?assertNot(sekisho_gateway:retryable({ok, {{~"HTTP/1.1", 200, ~"OK"}, [], ~"{}"}})).

not_retryable_on_4xx_except_429_test() ->
    ?assertNot(sekisho_gateway:retryable({ok, {{~"HTTP/1.1", 400, ~"x"}, [], ~"{}"}})),
    ?assertNot(sekisho_gateway:retryable({ok, {{~"HTTP/1.1", 404, ~"x"}, [], ~"{}"}})).

%% --- upstream_error_body (ADR 0004) ---

upstream_error_passthrough_default_test() ->
    application:unset_env(sekisho, mask_upstream_errors),
    Raw = ~"{\"error\":{\"type\":\"not_found_error\",\"message\":\"model: x\"}}",
    ?assertEqual(Raw, sekisho_gateway:upstream_error_body(404, Raw)).

upstream_error_masked_when_enabled_test() ->
    application:set_env(sekisho, mask_upstream_errors, true),
    try
        Raw = ~"{\"error\":{\"message\":\"provider detail\"}}",
        Masked = sekisho_gateway:upstream_error_body(404, Raw),
        ?assertNotEqual(Raw, Masked),
        ?assertEqual(nomatch, binary:match(Masked, ~"provider detail")),
        ?assertNotEqual(nomatch, binary:match(Masked, ~"upstream error"))
    after
        application:unset_env(sekisho, mask_upstream_errors)
    end.

%% --- reason_tag ---

reason_tag_test() ->
    ?assertEqual(timeout, sekisho_gateway:reason_tag(timeout)),
    ?assertEqual(badmatch, sekisho_gateway:reason_tag({badmatch, {more, ~"secret", #{}}})),
    ?assertEqual(other, sekisho_gateway:reason_tag(~"Bearer sk-sekisho-x")),
    ?assertEqual(other, sekisho_gateway:reason_tag({})),
    ?assertEqual(other, sekisho_gateway:reason_tag([badarg])).

%% --- partial_usage ---

-define(START,
    ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\n"
).
-define(DELTA, ~"data: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\n").

partial_anthropic_charges_max_tokens_test() ->
    Usage = sekisho_gateway:partial_usage(~"anthropic", #{~"max_tokens" => 100}, ?START),
    ?assertMatch(#{input := 11, output := 100}, Usage).

partial_anthropic_reported_output_kept_test() ->
    Acc = <<?START/binary, ?DELTA/binary>>,
    Usage = sekisho_gateway:partial_usage(~"anthropic", #{~"max_tokens" => 100}, Acc),
    ?assertMatch(#{input := 11, output := 7}, Usage).

partial_nothing_seen_estimates_test() ->
    Body = #{~"model" => ~"gemini", ~"messages" => [], ~"max_completion_tokens" => 50},
    Usage = sekisho_gateway:partial_usage(~"openai", Body, <<>>),
    ?assertEqual(iolist_size(json:encode(Body)) div 4, maps:get(input, Usage)),
    ?assertEqual(50, maps:get(output, Usage)).

partial_no_max_tokens_charges_default_test() ->
    Acc = ~"data: {\"choices\":[{\"delta\":{\"content\":\"hello there\"}}]}\n\n",
    Usage = sekisho_gateway:partial_usage(~"openai", #{~"model" => ~"gemini"}, Acc),
    ?assertEqual(4096, maps:get(output, Usage)).

partial_no_max_tokens_uses_relayed_bytes_test() ->
    Acc = binary:copy(~"data: {\"choices\":[{\"delta\":{\"content\":\"hello there\"}}]}\n\n", 1000),
    Usage = sekisho_gateway:partial_usage(~"openai", #{~"model" => ~"gemini"}, Acc),
    ?assertEqual(byte_size(Acc) div 4, maps:get(output, Usage)).

partial_both_caps_charges_larger_test() ->
    Body = #{~"max_tokens" => 100, ~"max_completion_tokens" => 300},
    ?assertEqual(300, maps:get(output, sekisho_gateway:partial_usage(~"openai", Body, <<>>))),
    ?assertEqual(
        300,
        maps:get(
            output,
            sekisho_gateway:partial_usage(
                ~"openai", Body#{~"max_tokens" => 300, ~"max_completion_tokens" => 100}, <<>>
            )
        )
    ).

partial_default_cap_configurable_test() ->
    application:set_env(sekisho, default_max_output_tokens, 8000),
    try
        ?assertEqual(8000, maps:get(output, sekisho_gateway:partial_usage(~"openai", #{}, <<>>)))
    after
        application:unset_env(sekisho, default_max_output_tokens)
    end.

partial_openai_usage_reported_test() ->
    Acc = ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":13,\"completion_tokens\":5}}\n\n",
    Usage = sekisho_gateway:partial_usage(~"openai", #{~"max_tokens" => 100}, Acc),
    ?assertMatch(#{input := 13, output := 5}, Usage).
