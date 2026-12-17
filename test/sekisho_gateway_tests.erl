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
        {ok, #{input => 11, output => 7, cache_creation => 0, cache_read => 0}},
        sekisho_gateway:usage(~"anthropic", chat, #{
            ~"usage" => #{~"input_tokens" => 11, ~"output_tokens" => 7}
        })
    ).

usage_anthropic_cached_test() ->
    ?assertEqual(
        {ok, #{input => 11, output => 7, cache_creation => 30, cache_read => 120}},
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
        {ok, #{input => 13, output => 5, cache_creation => 0, cache_read => 0}},
        sekisho_gateway:usage(~"openai", chat, #{
            ~"usage" => #{~"prompt_tokens" => 13, ~"completion_tokens" => 5}
        })
    ).

usage_openai_cached_test() ->
    Usage = fun(Details) ->
        sekisho_gateway:usage(~"openai", chat, #{
            ~"usage" => #{
                ~"prompt_tokens" => 100,
                ~"completion_tokens" => 5,
                ~"prompt_tokens_details" => Details
            }
        })
    end,
    ?assertEqual(
        {ok, #{input => 30, output => 5, cache_creation => 0, cache_read => 70}},
        Usage(#{~"cached_tokens" => 70})
    ),
    ?assertEqual(
        {ok, #{input => 0, output => 5, cache_creation => 0, cache_read => 100}},
        Usage(#{~"cached_tokens" => 100})
    ),
    [
        ?assertEqual(
            {ok, #{input => 100, output => 5, cache_creation => 0, cache_read => 0}},
            Usage(Bad)
        )
     || Bad <- [
            #{~"cached_tokens" => 101},
            #{~"cached_tokens" => -1},
            #{~"cached_tokens" => ~"70"},
            #{~"cached_tokens" => null},
            #{},
            null
        ]
    ].

stream_usage_openai_cached_test() ->
    Bin =
        ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":5,\"prompt_tokens_details\":{\"cached_tokens\":60}}}\n\n",
    ?assertEqual(
        #{input => 40, output => 5, cache_creation => 0, cache_read => 60, estimated => false},
        charged(~"openai", #{~"max_tokens" => 50}, Bin)
    ).

usage_openai_embeddings_test() ->
    %% embeddings carry only prompt_tokens; output is 0
    ?assertEqual(
        {ok, #{input => 9, output => 0, cache_creation => 0, cache_read => 0}},
        sekisho_gateway:usage(~"openai", embeddings, #{
            ~"usage" => #{~"prompt_tokens" => 9, ~"total_tokens" => 9}
        })
    ).

usage_missing_test() ->
    ?assertEqual(error, sekisho_gateway:usage(~"anthropic", chat, #{~"content" => []})).

usage_not_count_test() ->
    ?assertEqual(
        error,
        sekisho_gateway:usage(~"openai", chat, #{
            ~"usage" => #{~"prompt_tokens" => -1, ~"completion_tokens" => 5}
        })
    ),
    ?assertEqual(
        error,
        sekisho_gateway:usage(~"openai", embeddings, #{~"usage" => #{~"prompt_tokens" => ~"9"}})
    ).

usage_only_marks_floats_test() ->
    Bin =
        ~"{\"data\":[{\"embedding\":[0.1,0.2]}],\"x\":1.5,\"usage\":{\"prompt_tokens\":9}}\n",
    ?assertEqual(
        #{~"data" => [], ~"x" => float, ~"usage" => #{~"prompt_tokens" => 9}},
        sekisho_gateway:usage_only(Bin)
    ),
    ?assertError(_, sekisho_gateway:usage_only(~"{\"a\":1} trailing")),
    ?assertError(_, sekisho_gateway:usage_only(~"data: x")).

float_counts_are_not_counts_test() ->
    Body = ~"{\"usage\":{\"prompt_tokens\":1.0e5,\"completion_tokens\":5}}",
    ?assertEqual(
        error, sekisho_gateway:usage(~"openai", chat, sekisho_gateway:usage_only(Body))
    ),
    Cached =
        ~"{\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":5,\"prompt_tokens_details\":{\"cached_tokens\":90.0}}}",
    ?assertEqual(
        {ok, #{input => 100, output => 5, cache_creation => 0, cache_read => 0}},
        sekisho_gateway:usage(~"openai", chat, sekisho_gateway:usage_only(Cached))
    ).

float_cache_counts_are_not_counts_test() ->
    Body =
        ~"{\"usage\":{\"input_tokens\":10,\"output_tokens\":5,\"cache_creation_input_tokens\":1.0e5}}",
    ?assertEqual(
        error, sekisho_gateway:usage(~"anthropic", chat, sekisho_gateway:usage_only(Body))
    ),
    Null =
        ~"{\"usage\":{\"input_tokens\":10,\"output_tokens\":5,\"cache_read_input_tokens\":null}}",
    ?assertEqual(
        {ok, #{input => 10, output => 5, cache_creation => 0, cache_read => 0}},
        sekisho_gateway:usage(~"anthropic", chat, sekisho_gateway:usage_only(Null))
    ).

float_cache_read_is_not_a_count_test() ->
    Body =
        ~"{\"usage\":{\"input_tokens\":10,\"output_tokens\":5,\"cache_read_input_tokens\":1.0e5}}",
    ?assertEqual(
        error, sekisho_gateway:usage(~"anthropic", chat, sekisho_gateway:usage_only(Body))
    ),
    Stream =
        ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":10,\"cache_read_input_tokens\":1.0e5}}}\n\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":5}}\n\n",
    ?assertMatch(#{estimated := true}, charged(~"anthropic", #{~"max_tokens" => 50}, Stream)).

later_malformed_start_drops_input_test() ->
    Bin =
        ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":10}}}\n\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":9.0e5}}}\n\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":5}}\n\n",
    Est = iolist_size(json:encode(#{~"max_tokens" => 50})) div 4,
    ?assertMatch(
        #{input := Est, estimated := true}, charged(~"anthropic", #{~"max_tokens" => 50}, Bin)
    ).

stream_float_cache_counts_are_estimated_test() ->
    Bin =
        ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":10,\"cache_creation_input_tokens\":1.0e5}}}\n\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":5}}\n\n",
    ?assertMatch(#{estimated := true}, charged(~"anthropic", #{~"max_tokens" => 50}, Bin)).

stream_later_float_drops_earlier_count_test() ->
    OpenAI =
        ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5}}\n\ndata: {\"choices\":[],\"usage\":{\"prompt_tokens\":9.0e5,\"completion_tokens\":9.0e5}}\n\n",
    ?assertMatch(
        #{estimated := true, output := 50}, charged(~"openai", #{~"max_tokens" => 50}, OpenAI)
    ),
    Anthropic =
        ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":10}}}\n\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":9.0e5}}\n\n",
    ?assertMatch(
        #{estimated := true, output := 50}, charged(~"anthropic", #{~"max_tokens" => 50}, Anthropic)
    ).

stream_float_counts_are_estimated_test() ->
    Bin = ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":1.0e5,\"completion_tokens\":5}}\n\n",
    ?assertMatch(
        #{estimated := true, output := 50},
        charged(~"openai", #{~"max_tokens" => 50}, Bin)
    ).

stream_usage_anthropic_cached_test() ->
    Body =
        ~"event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":11,\"cache_creation_input_tokens\":30,\"cache_read_input_tokens\":120,\"output_tokens\":1}}}\n\nevent: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\n",
    ?assertEqual(
        #{input => 11, output => 7, cache_creation => 30, cache_read => 120, estimated => false},
        charged(~"anthropic", #{~"max_tokens" => 100}, Body)
    ).

%% A stream cut before the provider reported usage is charged as estimated.
stream_usage_unreported_estimated_test() ->
    Body =
        ~"event: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\n",
    ?assertMatch(#{estimated := true}, charged(~"anthropic", #{~"max_tokens" => 100}, Body)).

unserved_test() ->
    [?assert(sekisho_gateway:unserved(C)) || C <- [400, 401, 404, 429, 500, 501, 503, 505, 529]],
    [?assertNot(sekisho_gateway:unserved(C)) || C <- [502, 504, 520, 524, 598, 599]].

%% --- retryable (ADR 0009) ---

%% Only a request that never connected is retried; anything else may have
%% reached the provider and been billed (ADR 0015).
retryable_on_connect_failure_test() ->
    ?assert(sekisho_gateway:retryable({error, {failed_connect, []}})),
    ?assertNot(sekisho_gateway:retryable({error, timeout})),
    ?assertNot(sekisho_gateway:retryable({error, socket_closed_remotely})),
    [
        ?assertNot(sekisho_gateway:retryable({ok, {{~"HTTP/1.1", C, ~"x"}, [], ~"{}"}}))
     || C <- [501, 502, 504, 520, 524]
    ].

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

%% --- streamed usage ---

-define(START,
    ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\n"
).
-define(DELTA, ~"data: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\n").
-define(OPENAI_USAGE,
    ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":13,\"completion_tokens\":5}}\n\n"
).

charged(Format, Body, Bin) ->
    charged(Format, Body, Bin, sekisho_gateway:sse_new()).

charged(Format, Body, Bin, Sse) ->
    Est = iolist_size(json:encode(Body)) div 4,
    Scanned = sekisho_gateway:sse_scan(Format, Bin, Sse),
    sekisho_gateway:sse_usage(Format, Body, Est, Scanned#{finished => true}).

%% A stream cut short, even after it reported both counters, may have been
%% billed for more than they say.
stream_usage_unfinished_estimated_test() ->
    Body =
        ~"event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\nevent: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\n",
    Sse = sekisho_gateway:sse_scan(~"anthropic", Body, sekisho_gateway:sse_new()),
    ?assertMatch(
        #{input := 11, output := 7, estimated := true},
        sekisho_gateway:sse_usage(~"anthropic", #{~"max_tokens" => 100}, 3, Sse)
    ).

%% A stream that sent its terminal event is complete, even if the client closed
%% before the provider's body ended; one that reported usage on the way but
%% never finished is not.
stream_usage_terminal_event_test() ->
    Anthropic =
        ~"event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\nevent: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\nevent: message_stop\r\ndata: {\"type\":\"message_stop\"}\n\n",
    ?assertMatch(#{output := 7, estimated := false}, unended(~"anthropic", Anthropic)),
    Usage = ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":9,\"completion_tokens\":4}}\n\n",
    ?assertMatch(#{output := 4, estimated := true}, unended(~"openai", Usage)),
    ?assertMatch(
        #{output := 4, estimated := false}, unended(~"openai", <<Usage/binary, "data: [DONE]\n\n">>)
    ).

unended(Format, Bin) ->
    Sse = sekisho_gateway:sse_scan(Format, Bin, sekisho_gateway:sse_new()),
    sekisho_gateway:sse_usage(Format, #{~"max_tokens" => 100}, 3, Sse).

unsent_test() ->
    [
        ?assert(sekisho_gateway:unsent(R))
     || R <- [
            {failed_connect, []},
            {could_not_establish_ssl_tunnel, {"HTTP/1.1", 503, "Service Unavailable"}},
            untunnelable_host,
            http_client_unavailable
        ]
    ],
    [
        ?assertNot(sekisho_gateway:unsent(R))
     || R <- [timeout, http_client_failed, socket_closed_remotely]
    ],
    ?assertNot(sekisho_gateway:retryable({error, http_client_failed})).

bytewise(_Format, <<>>, Sse) ->
    Sse;
bytewise(Format, <<Byte, Rest/binary>>, Sse) ->
    bytewise(Format, Rest, sekisho_gateway:sse_scan(Format, <<Byte>>, Sse)).

partial_anthropic_charges_max_tokens_test() ->
    Usage = charged(~"anthropic", #{~"max_tokens" => 100}, ?START),
    ?assertMatch(#{input := 11, output := 100}, Usage).

partial_anthropic_reported_output_kept_test() ->
    Usage = charged(~"anthropic", #{~"max_tokens" => 100}, <<?START/binary, ?DELTA/binary>>),
    ?assertMatch(#{input := 11, output := 7}, Usage).

anthropic_last_delta_wins_test() ->
    Late = ~"data: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":9}}\n\n",
    Usage = charged(
        ~"anthropic", #{~"max_tokens" => 100}, <<?START/binary, ?DELTA/binary, Late/binary>>
    ),
    ?assertMatch(#{input := 11, output := 9}, Usage).

partial_nothing_seen_estimates_test() ->
    Body = #{~"model" => ~"gemini", ~"messages" => [], ~"max_completion_tokens" => 50},
    Usage = charged(~"openai", Body, <<>>),
    ?assertEqual(iolist_size(json:encode(Body)) div 4, maps:get(input, Usage)),
    ?assertEqual(50, maps:get(output, Usage)).

partial_no_max_tokens_charges_default_test() ->
    Acc = ~"data: {\"choices\":[{\"delta\":{\"content\":\"hello there\"}}]}\n\n",
    ?assertEqual(4096, maps:get(output, charged(~"openai", #{~"model" => ~"gemini"}, Acc))).

partial_no_max_tokens_uses_relayed_bytes_test() ->
    Acc = binary:copy(~"data: {\"choices\":[{\"delta\":{\"content\":\"hello there\"}}]}\n\n", 1000),
    Usage = charged(~"openai", #{~"model" => ~"gemini"}, Acc),
    ?assertEqual(byte_size(Acc) div 4, maps:get(output, Usage)).

partial_both_caps_charges_larger_test() ->
    Body = #{~"max_tokens" => 100, ~"max_completion_tokens" => 300},
    ?assertEqual(300, maps:get(output, charged(~"openai", Body, <<>>))),
    Swapped = Body#{~"max_tokens" => 300, ~"max_completion_tokens" => 100},
    ?assertEqual(300, maps:get(output, charged(~"openai", Swapped, <<>>))).

partial_default_cap_configurable_test() ->
    application:set_env(sekisho, default_max_output_tokens, 8000),
    try
        ?assertEqual(8000, maps:get(output, charged(~"openai", #{}, <<>>)))
    after
        application:unset_env(sekisho, default_max_output_tokens)
    end.

partial_openai_usage_reported_test() ->
    Usage = charged(~"openai", #{~"max_tokens" => 100}, ?OPENAI_USAGE),
    ?assertMatch(#{input := 13, output := 5}, Usage).

n_multiplies_cap_test() ->
    ?assertEqual(
        400, maps:get(output, charged(~"openai", #{~"max_tokens" => 100, ~"n" => 4}, <<>>))
    ),
    ?assertEqual(4096 * 3, maps:get(output, charged(~"openai", #{~"n" => 3}, <<>>))).

split_across_chunks_test() ->
    Sse = bytewise(~"anthropic", <<?START/binary, ?DELTA/binary>>, sekisho_gateway:sse_new()),
    ?assertMatch(
        #{input := 11, output := 7}, charged(~"anthropic", #{~"max_tokens" => 100}, <<>>, Sse)
    ).

unterminated_last_line_read_test() ->
    Bin = ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":13,\"completion_tokens\":5}}",
    ?assertMatch(#{input := 13, output := 5}, charged(~"openai", #{~"max_tokens" => 100}, Bin)).

null_usage_chunks_ignored_test() ->
    Chunk =
        ~"data: {\"choices\":[{\"delta\":{\"content\":\"x\"},\"logprobs\":{\"content\":[{\"logprob\":-0.5}]}}],\"usage\":null}\n\n",
    Bin = <<Chunk/binary, ?OPENAI_USAGE/binary, Chunk/binary>>,
    ?assertMatch(#{input := 13, output := 5}, charged(~"openai", #{~"max_tokens" => 100}, Bin)).

long_line_skipped_test() ->
    Pad = binary:copy(~"x", 1_100_000),
    Fake =
        <<"data: {\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1},\"p\":\"", Pad/binary,
            "\"}\n\n">>,
    ?assertMatch(#{output := 100}, charged(~"openai", #{~"max_tokens" => 100}, Fake)),
    Sse = sekisho_gateway:sse_scan(~"openai", Fake, sekisho_gateway:sse_new()),
    ?assertMatch(
        #{input := 13, output := 5}, charged(~"openai", #{~"max_tokens" => 100}, ?OPENAI_USAGE, Sse)
    ).

long_line_across_chunks_skipped_test() ->
    Head = <<"data: {\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1},\"p\":\"">>,
    Sse0 = sekisho_gateway:sse_scan(~"openai", Head, sekisho_gateway:sse_new()),
    Sse1 = sekisho_gateway:sse_scan(~"openai", binary:copy(~"x", 1_100_000), Sse0),
    ?assertMatch(#{carry := skip}, Sse1),
    Sse2 = sekisho_gateway:sse_scan(~"openai", ~"\"}\n\n", Sse1),
    ?assertMatch(#{carry := <<>>}, Sse2),
    ?assertMatch(
        #{input := 13, output := 5},
        charged(~"openai", #{~"max_tokens" => 100}, ?OPENAI_USAGE, Sse2)
    ).

negative_counters_ignored_test() ->
    Bad = ~"data: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":-7}}\n\n",
    ?assertMatch(#{output := 100}, charged(~"anthropic", #{~"max_tokens" => 100}, Bad)).

%% --- valid_model ---

vertex_model_test() ->
    [
        ?assert(sekisho_gateway:valid_model(~"anthropic", ~"gcp_oauth", M))
     || M <- [~"claude-sonnet-4-5@20250929", ~"claude-x.1_a", binary:copy(~"m", 128)]
    ],
    [
        ?assertNot(sekisho_gateway:valid_model(~"anthropic", ~"gcp_oauth", M))
     || M <- [
            ~"a/b",
            ~"a?b",
            ~"a#b",
            ~"a b",
            ~"a%2Fb",
            ~"a:b",
            ~"a\nb",
            ~"",
            binary:copy(~"m", 129),
            undefined,
            42
        ]
    ].

body_model_test() ->
    Lanes = [{~"openai", ~"api_key"}, {~"openai", ~"gcp_oauth"}, {~"anthropic", ~"api_key"}],
    [
        ?assert(sekisho_gateway:valid_model(F, A, M))
     || {F, A} <- Lanes,
        M <- [
            ~"google/gemini-2.0-flash-001",
            ~"ft:gpt-4o-mini-2024-07-18:org:custom:abc123",
            ~"meta-llama/Llama-3.3-70B-Instruct",
            ~"llama3:8b",
            binary:copy(~"m", 255)
        ]
    ],
    [
        ?assertNot(sekisho_gateway:valid_model(F, A, M))
     || {F, A} <- Lanes,
        M <- [
            ~"",
            ~"a b",
            ~"a\tb",
            ~"a\nb",
            <<"caf", 16#C3, 16#A9>>,
            <<"a", 127>>,
            binary:copy(~"m", 256),
            null,
            42
        ]
    ].

%% --- run_id ---

run_id_test() ->
    ?assertEqual({ok, undefined}, sekisho_gateway:run_id(#{}, #{})),
    ?assertEqual({ok, undefined}, sekisho_gateway:run_id(#{}, #{require_run_id => false})),
    ?assertEqual(
        {error, ~"run id required"}, sekisho_gateway:run_id(#{}, #{require_run_id => true})
    ),
    [
        ?assertEqual({ok, Id}, sekisho_gateway:run_id(#{~"x-sekisho-run-id" => Id}, #{}))
     || Id <- [~"r", ~"run-1", ~"2026-12-13T16:00:00Z", ~"a.b_c:d-e", binary:copy(~"r", 128)]
    ],
    [
        ?assertEqual(
            {error, ~"invalid run id"},
            sekisho_gateway:run_id(#{~"x-sekisho-run-id" => Id}, #{require_run_id => true})
        )
     || Id <- [
            ~"", ~"a b", ~"a/b", ~"a\nb", ~"abc\n", ~"caf\x{e9}", ~"a,b", binary:copy(~"r", 129)
        ]
    ].

run_id_required_by_run_limit_test() ->
    ?assertEqual(
        {error, ~"run id required"}, sekisho_gateway:run_id(#{}, #{run_cost_limit_micros => 0})
    ),
    ?assertEqual(
        {ok, undefined}, sekisho_gateway:run_id(#{}, #{run_cost_limit_micros => undefined})
    ).

%% --- limited_request (ADR 0015) ---

limited_request_test() ->
    Prev = application:get_env(sekisho, pricing),
    application:set_env(sekisho, pricing, #{
        ~"m" => #{
            input => 1, output => 1, cache_creation => 1, cache_read => 1, context_tokens => 8
        },
        ~"half" => #{input => 1, output => 1}
    }),
    try
        Ok = #{~"max_tokens" => 10},
        ?assertEqual(ok, sekisho_gateway:limited_request(~"anthropic", chat, ~"m", Ok)),
        ?assertEqual(ok, sekisho_gateway:limited_request(~"anthropic", chat, ~"m", #{})),
        ?assertMatch(
            {refuse, ~"model_unpriced", _},
            sekisho_gateway:limited_request(~"anthropic", chat, ~"x", Ok)
        ),
        [
            ?assertMatch(
                {refuse, ~"spend_request_refused", _},
                sekisho_gateway:limited_request(~"anthropic", chat, ~"m", B)
            )
         || B <- [
                #{~"max_tokens" => 0},
                #{~"max_completion_tokens" => -1},
                #{~"max_tokens" => ~"10"},
                #{~"tools" => [#{~"type" => ~"web_fetch_20250910"}]},
                #{~"tools" => [~"not a map"]},
                #{~"tools" => null},
                #{~"mcp_servers" => [#{}]},
                #{~"container" => #{}}
            ]
        ],
        ?assertEqual(
            ok,
            sekisho_gateway:limited_request(~"anthropic", chat, ~"m", #{
                ~"tools" => [#{~"type" => ~"function"}, #{~"type" => ~"custom"}, #{~"name" => ~"t"}]
            })
        ),
        ?assertMatch(
            {refuse, ~"model_unpriced", _},
            sekisho_gateway:limited_request(~"anthropic", chat, ~"half", Ok)
        ),
        ?assertMatch(
            {refuse, ~"spend_request_refused", _},
            sekisho_gateway:limited_request(~"openai", chat, ~"m", #{
                ~"tools" => [#{~"name" => ~"t"}]
            })
        ),
        ?assertMatch(
            {refuse, ~"spend_request_refused", _},
            sekisho_gateway:limited_request(~"openai", chat, ~"m", #{~"service_tier" => ~"priority"})
        ),
        ?assertEqual(
            ok,
            sekisho_gateway:limited_request(~"openai", embeddings, ~"m", #{
                ~"input" => ~"x", ~"dimensions" => 8
            })
        ),
        ?assertMatch(
            {refuse, ~"spend_request_refused", _},
            sekisho_gateway:limited_request(~"openai", embeddings, ~"m", #{~"messages" => []})
        ),
        Text = #{~"type" => ~"text", ~"text" => ~"hi"},
        Long = Text#{~"cache_control" => #{~"type" => ~"ephemeral", ~"ttl" => ~"1h"}},
        Short = Text#{~"cache_control" => #{~"type" => ~"ephemeral", ~"ttl" => ~"5m"}},
        Msg = fun(Parts) -> #{~"messages" => [#{~"role" => ~"user", ~"content" => Parts}]} end,
        [
            ?assertMatch(
                {refuse, ~"spend_request_refused", _},
                sekisho_gateway:limited_request(F, chat, ~"m", B)
            )
         || {F, B} <- [
                {~"anthropic", Msg([Long])},
                {~"anthropic", #{~"system" => [Long]}},
                {~"anthropic", #{
                    ~"tools" => [#{~"name" => ~"t", ~"cache_control" => #{~"ttl" => ~"1h"}}]
                }},
                {
                    ~"anthropic",
                    Msg([#{~"type" => ~"tool_result", ~"content" => [#{~"type" => ~"audio"}]}])
                },
                {~"openai", Msg([#{~"type" => ~"input_audio"}])},
                {~"openai", (Msg([Text]))#{~"n" => 8.0}}
            ]
        ],
        [
            ?assertEqual(ok, sekisho_gateway:limited_request(F, chat, ~"m", B))
         || {F, B} <- [
                {~"anthropic", Msg([Short, #{~"type" => ~"image"}, #{~"type" => ~"document"}])},
                {~"anthropic", (Msg([Text]))#{~"max_tokens" => 5}},
                {~"openai", Msg([Text, #{~"type" => ~"image_url"}])},
                {~"openai", #{~"messages" => [#{~"role" => ~"user", ~"content" => ~"plain"}]}}
            ]
        ]
    after
        case Prev of
            {ok, V} -> application:set_env(sekisho, pricing, V);
            undefined -> application:unset_env(sekisho, pricing)
        end
    end.

nest(0) -> #{};
nest(N) -> #{~"a" => nest(N - 1)}.

msg(M) -> #{~"messages" => [M]}.

text_only_test_() ->
    Call = #{
        ~"id" => ~"c1",
        ~"type" => ~"function",
        ~"function" => #{~"name" => ~"f", ~"arguments" => ~"{}"}
    },
    Text = [
        msg(#{~"role" => ~"user", ~"content" => ~"hi"}),
        msg(#{~"role" => ~"assistant", ~"content" => null, ~"tool_calls" => [Call]}),
        msg(#{~"role" => ~"assistant", ~"tool_calls" => [Call]}),
        msg(#{~"role" => ~"assistant", ~"content" => ~"x", ~"audio" => null}),
        msg(#{~"role" => ~"tool", ~"tool_call_id" => ~"c1", ~"content" => ~"ok"}),
        msg(#{~"role" => ~"user", ~"content" => [#{~"type" => ~"text", ~"text" => ~"hi"}]}),
        msg(#{
            ~"role" => ~"user",
            ~"content" => [
                #{
                    ~"type" => ~"tool_result",
                    ~"tool_use_id" => ~"t",
                    ~"content" => [#{~"type" => ~"text", ~"text" => ~"x"}]
                }
            ]
        }),
        msg(#{
            ~"role" => ~"assistant",
            ~"content" => [#{~"type" => ~"tool_use", ~"id" => ~"t", ~"input" => nest(31)}]
        }),
        #{~"messages" => [], ~"system" => [#{~"type" => ~"text", ~"text" => ~"s"}]},
        #{~"messages" => [], ~"tools" => [nest(31)]},
        #{~"messages" => [], ~"response_format" => nest(32)}
    ],
    Window = [
        msg(#{~"role" => ~"assistant", ~"content" => ~"x", ~"audio" => #{~"id" => ~"a1"}}),
        msg(#{~"role" => ~"user", ~"content" => [#{~"type" => ~"image_url"}]}),
        msg(#{~"role" => ~"user", ~"content" => [#{~"type" => ~"file"}]}),
        msg(#{~"role" => ~"user", ~"content" => [#{~"type" => ~"document"}]}),
        msg(#{~"role" => ~"assistant", ~"content" => [#{~"type" => ~"thinking"}]}),
        msg(#{
            ~"role" => ~"user",
            ~"content" => [#{~"type" => ~"tool_result", ~"content" => [#{~"type" => ~"image"}]}]
        }),
        msg(#{
            ~"role" => ~"assistant",
            ~"content" => [#{~"type" => ~"tool_use", ~"id" => ~"t", ~"input" => nest(33)}]
        }),
        #{~"messages" => [], ~"system" => [#{~"type" => ~"image"}]},
        #{~"messages" => [], ~"system" => null},
        #{~"messages" => [], ~"tools" => [nest(32)]},
        #{~"messages" => [], ~"response_format" => nest(33)}
    ],
    [?_assert(sekisho_gateway:text_only(B)) || B <- Text] ++
        [?_assertNot(sekisho_gateway:text_only(B)) || B <- Window].

seen_input_test_() ->
    Seen = fun(Chunks) ->
        lists:map(
            fun(C) -> maps:get(input, maps:get(seen, C), none) end,
            scan_all(Chunks, sse_scan_start())
        )
    end,
    Start =
        ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":900,\"cache_read_input_tokens\":50}}}\n",
    Bad = ~"data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":\"x\"}}}\n",
    [
        ?_assertEqual([{900, 0, 50}], Seen([Start])),
        ?_assertEqual([{900, 0, 50}, none], Seen([Start, Bad]))
    ].

sse_scan_start() -> sekisho_gateway:sse_new().

scan_all([], _Sse) ->
    [];
scan_all([C | Rest], Sse) ->
    Next = sekisho_gateway:sse_scan(~"anthropic", C, Sse),
    [Next | scan_all(Rest, Next)].
