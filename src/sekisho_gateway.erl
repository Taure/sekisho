-module(sekisho_gateway).
-moduledoc """
The forward path shared by both lanes. Authenticates the virtual key, enforces
the budget, resolves the upstream, forwards the request (rewriting only what the
upstream needs), accounts the usage, and returns the provider's response.

Non-streaming requests are forwarded by a worker the client cannot kill, which
accounts a 200 before handing the buffered body back. Streaming requests (`stream: true`) use true SSE passthrough through
`stream/4`, called from `sekisho_stream_handler`, a plain Cowboy handler, so
Nova never replies after the stream. The stream-vs-error decision is made
before `stream_reply`, so an upstream that errors still yields a clean status.
See ADR 0012.
""".

-include_lib("kernel/include/logger.hrl").

-export([forward/3, stream/4, limits/1, check_config/0]).
%% Pure helpers, exported for unit tests.
-export([limited_request/4, unserved/1, unsent/1]).
-export([key_from_headers/1, run_id/2, target_url/6, rewrite_body/4, usage/3, usage_only/1]).
-export([sse_new/0, sse_scan/3, sse_usage/4, reason_tag/1, streamed/0]).
-export([valid_model/3, text_only/1]).
-export([upstream_error_body/2, retryable/1]).

-export_type([result/0]).

-type result() ::
    {status, cowboy:http_status(), cowboy:http_headers(), binary()}
    | {stream, cowboy:http_status(), cowboy:http_headers(), map()}.

-define(UPSTREAM_TIMEOUT, 120_000).
-define(MAX_BODY, 33_554_432).
-define(BODY_CHUNK, 1_048_576).
-define(BODY_PERIOD, 15_000).
-define(BODY_TIMEOUT, 30_000).
-define(MAX_HEAP, 16_777_216).
-define(MAX_OUTPUT, 4096).
-define(MAX_N, 128).
-define(MAX_LINE, 1_048_576).
-define(SETTLE_TIMEOUT, 30_000).
-define(IS_COUNT(N), (is_integer(N) andalso N >= 0)).
-define(LIMITS_RPM, 60).
%% A present non-count makes the whole usage unreadable, so it is charged high,
%% never as 0.
-define(IS_OPT_COUNT(K, M),
    (not is_map_key(K, M) orelse map_get(K, M) =:= null orelse ?IS_COUNT(map_get(K, M)))
).
-define(STREAMED, sekisho_streamed).
-define(VERTEX_ANTHROPIC_VERSION, ~"vertex-2023-10-16").

-doc "Forward a request for a given operation (`chat` or `embeddings`).".
-spec forward(anthropic | openai, chat | embeddings, cowboy_req:req()) -> result().
forward(Lane, Op, Req) ->
    case authenticate(Req) of
        {error, _} ->
            {status, 401, json_headers(), json(#{error => ~"invalid api key"})};
        {ok, Key} ->
            case run_id(cowboy_req:headers(Req), Key) of
                {ok, RunId} -> admit(Lane, Op, Key#{run_id => RunId}, Req);
                {error, Message} -> bad_request(Message)
            end
    end.

-doc """
`GET /v1/limits`: the calling key's own spend limits and what remains of each
(`sekisho_spend:remaining/1`). An optional `x-sekisho-run-id` measures the run
limit for that run. Counts against the key's request rate. See ADR 0018.
""".
-spec limits(cowboy_req:req()) -> result().
limits(Req) ->
    case authenticate(Req) of
        {error, _} ->
            {status, 401, json_headers(), json(#{error => ~"invalid api key"})};
        {ok, Key} ->
            case run_id(cowboy_req:headers(Req), #{}) of
                {ok, RunId} -> read_limits(Key#{run_id => RunId});
                {error, Message} -> bad_request(Message)
            end
    end.

%% Limit reads have their own bucket, capped even for a key with no request
%% rate, so a body-less read cannot be looped to hold the database pool.
read_limits(#{id := KeyId} = Key) ->
    Cap =
        case maps:get(rpm_limit, Key, undefined) of
            N when is_integer(N) -> min(N, ?LIMITS_RPM);
            _ -> ?LIMITS_RPM
        end,
    case sekisho_ratelimit:allow_request(<<KeyId/binary, ":limits">>, Cap) of
        {error, _} ->
            {status, 429, json_headers(), json(#{error => ~"rate limit exceeded"})};
        ok ->
            case sekisho_spend:remaining(Key) of
                {ok, Limits} ->
                    {status, 200, json_headers(), json(#{limits => Limits})};
                {error, Reason} ->
                    ?LOG_ERROR(#{event => limits_read_failed, reason => reason_tag(Reason)}),
                    {status, 503, json_headers(), json(#{error => ~"limits unavailable"})}
            end
    end.

admit(Lane, Op, Key, Req) ->
    case over_budget(Key) of
        true ->
            _ = sekisho_audit:write(#{
                event => ~"budget_exceeded",
                virtual_key_id => maps:get(id, Key),
                team => maps:get(team, Key),
                detail => sekisho_ledger:with_run_id(Key, #{})
            }),
            {status, 429, json_headers(), json(#{error => ~"token budget exceeded"})};
        false ->
            check_rate_limit(Lane, Op, Key, Req)
    end.

check_rate_limit(Lane, Op, Key, Req) ->
    KeyId = maps:get(id, Key),
    Rpm = maps:get(rpm_limit, Key, undefined),
    Tpm = maps:get(tpm_limit, Key, undefined),
    case
        {sekisho_ratelimit:allow_tokens(KeyId, Tpm), sekisho_ratelimit:allow_request(KeyId, Rpm)}
    of
        {ok, ok} ->
            with_body(Lane, Op, Key, Req);
        _ ->
            _ = sekisho_audit:write(#{
                event => ~"rate_limited",
                virtual_key_id => KeyId,
                team => maps:get(team, Key),
                detail => sekisho_ledger:with_run_id(Key, #{})
            }),
            {status, 429, json_headers(), json(#{error => ~"rate limit exceeded"})}
    end.

with_body(Lane, Op, Key, Req) ->
    _ = process_flag(max_heap_size, heap_cap()),
    case read_body(Req) of
        {ok, Body} ->
            with_request(Lane, Op, Key, Body);
        {error, too_large} ->
            {status, 413, json_headers(), json(#{error => ~"request body too large"})};
        {error, timeout} ->
            {status, 408, json_headers(), json(#{error => ~"request body timeout"})};
        {error, bad_body} ->
            bad_request(~"invalid request body")
    end.

with_request(Lane, Op, Key, Body) ->
    case decode(Body) of
        {ok, #{~"stream_options" := Opts}} when not is_map(Opts), Opts =/= null ->
            bad_request(~"invalid stream_options");
        {ok, #{~"stream" := Stream}} when not is_boolean(Stream) ->
            bad_request(~"invalid stream");
        {ok, #{~"n" := N}} when not is_integer(N); N < 1; N > ?MAX_N ->
            bad_request(~"invalid n");
        {ok, BodyMap} ->
            forward_authorized(Lane, Op, Key, BodyMap);
        error ->
            bad_request(~"invalid json")
    end.

decode(Body) ->
    try json:decode(Body) of
        Map when is_map(Map) -> {ok, Map};
        _ -> error
    catch
        error:_ -> error
    end.

bad_request(Message) ->
    {status, 400, json_headers(), json(#{error => Message})}.

%% Kills the request process, freeing its heap, before a dense JSON body decodes
%% into gigabytes of terms. 16 Mi words is 128 MiB on a 64-bit VM.
heap_cap() ->
    #{size => ?MAX_HEAP, kill => true, error_logger => false}.

-doc """
Read the request body in bounded chunks, refusing more than `max_body_bytes`
(default 32 MiB). A declared `content-length` over the limit is refused before
any byte is read. The whole body must arrive within `body_timeout_ms` (default
30 s), however slowly it trickles in.
""".
-spec read_body(cowboy_req:req()) -> {ok, binary()} | {error, too_large | timeout | bad_body}.
read_body(Req) ->
    Max = max_body(),
    case cowboy_req:body_length(Req) of
        Len when is_integer(Len), Len > Max ->
            {error, too_large};
        _ ->
            Deadline = erlang:monotonic_time(millisecond) + body_timeout(),
            try
                read_chunks(Req, Max, Deadline, [])
            catch
                exit:timeout -> {error, timeout};
                exit:{request_error, payload_too_large, _} -> {error, too_large};
                exit:{request_error, _, _} -> {error, bad_body}
            end
    end.

max_body() ->
    case application:get_env(sekisho, max_body_bytes) of
        {ok, Max} when is_integer(Max), Max >= 0 -> Max;
        _ -> ?MAX_BODY
    end.

body_timeout() ->
    case application:get_env(sekisho, body_timeout_ms) of
        {ok, Ms} when is_integer(Ms), Ms > 0 -> Ms;
        _ -> ?BODY_TIMEOUT
    end.

-spec read_chunks(cowboy_req:req(), non_neg_integer(), integer(), [binary()]) ->
    {ok, binary()} | {error, too_large | timeout}.
read_chunks(Req0, Left, Deadline, Acc) ->
    case Deadline - erlang:monotonic_time(millisecond) of
        Remaining when Remaining =< 0 ->
            {error, timeout};
        Remaining ->
            Opts = #{length => min(Left + 1, ?BODY_CHUNK), period => min(?BODY_PERIOD, Remaining)},
            case cowboy_req:read_body(Req0, Opts) of
                {_, Data, _} when byte_size(Data) > Left ->
                    {error, too_large};
                {ok, Data, _} ->
                    {ok, iolist_to_binary([lists:reverse(Acc), Data])};
                {more, Data, Req} ->
                    read_chunks(Req, Left - byte_size(Data), Deadline, [Data | Acc])
            end
    end.

%% The model is checked against the stored upstream's auth mode before
%% `resolve/1`, so a refused request never mints a GCP token.
forward_authorized(Lane, Op, Key, BodyMap) ->
    Model = maps:get(~"model", BodyMap, undefined),
    {ok, #{auth_mode := AuthMode} = Upstream} = sekisho_upstreams:get(maps:get(upstream_id, Key)),
    Format = atom_to_binary(Lane),
    case valid_model(Format, AuthMode, Model) of
        true ->
            case spend(Format, Op, Key, Model, BodyMap) of
                {ok, Held} -> forward_model(Format, Op, Held, BodyMap, Model, Upstream);
                {status, _, _, _} = Refused -> Refused
            end;
        false ->
            {status, 400, json_headers(), json(#{error => ~"invalid model"})}
    end.

%% Spend limits (ADR 0015) are enforced before the credential is resolved. The
%% request's worst case - its model's whole context window as input (or, for a
%% text-only request on an opted-in model, its size; ADR 0017) plus its output
%% cap - is held against every limit until the request is charged, so neither
%% one request nor many in flight can run past a limit.
spend(Format, Op, Key, Model, BodyMap) ->
    case sekisho_spend:applies(Key) of
        false -> {ok, Key};
        true -> spend_limited(Format, Op, Key, Model, BodyMap)
    end.

spend_limited(Format, Op, Key, Model, BodyMap) ->
    case limited_request(Format, Op, Model, BodyMap) of
        ok ->
            {Inputs, Output} =
                case Op of
                    chat -> {1, max_output(output_cap(Format, Op, BodyMap), 0)};
                    embeddings -> {inputs(BodyMap), 0}
                end,
            spend_reserved(Key, Model, worst_case(Op, Model, BodyMap, Inputs, Output));
        {refuse, Event, Message} ->
            spend_audit(Event, Key, Model, #{}),
            bad_request(Message)
    end.

%% A text-only chat request may be held by its size (ADR 0017); anything else,
%% and every embeddings request, holds whole windows as before.
worst_case(chat, Model, BodyMap, Inputs, Output) ->
    case sekisho_pricing:sized_hold(Model) andalso text_only(BodyMap) of
        true ->
            Bytes = byte_size(iolist_to_binary(json:encode(BodyMap))),
            sekisho_pricing:chat_worst_case_micros(Model, Bytes, Output);
        false ->
            sekisho_pricing:worst_case_micros(Model, Inputs, Output)
    end;
worst_case(embeddings, Model, _BodyMap, Inputs, Output) ->
    sekisho_pricing:worst_case_micros(Model, Inputs, Output).

-doc """
Whether a chat request's input is plain text a token never covers less than a
byte of: every message's content is text, tool calls or tool results of those,
no message carries a stored-audio reference, and its tools and response format
nest at most 32 levels, so a template that indents them cannot multiply their
size. Images, documents, files and thinking blocks (billed on an opaque
signature) are not, and fall back to the window hold.
""".
-spec text_only(map()) -> boolean().
text_only(Body) ->
    lists:all(fun text_message/1, messages(Body)) andalso
        text_system(maps:get(~"system", Body, ~"")) andalso
        not too_deep(maps:get(~"tools", Body, []), 0) andalso
        not too_deep(maps:get(~"response_format", Body, #{}), 0).

text_message(#{~"audio" := Audio}) when Audio =/= null -> false;
text_message(#{~"content" := Parts}) when is_list(Parts) -> lists:all(fun text_part/1, Parts);
text_message(#{~"content" := Content}) -> is_binary(Content) orelse Content =:= null;
text_message(Message) -> is_map(Message).

text_system(System) when is_binary(System) -> true;
text_system(Blocks) when is_list(Blocks) -> lists:all(fun text_part/1, Blocks);
text_system(_System) -> false.

text_part(#{~"type" := ~"tool_result", ~"content" := Inner}) when is_list(Inner) ->
    lists:all(fun text_part/1, Inner);
text_part(#{~"type" := ~"tool_use"} = Part) ->
    not too_deep(maps:get(~"input", Part, #{}), 0);
text_part(#{~"type" := Type}) ->
    lists:member(Type, [~"text", ~"tool_result"]);
text_part(_Part) ->
    false.

too_deep(Value, Depth) when Depth > 32 -> is_map(Value) orelse is_list(Value);
too_deep(Map, Depth) when is_map(Map) ->
    lists:any(fun(V) -> too_deep(V, Depth + 1) end, maps:values(Map));
too_deep(List, Depth) when is_list(List) -> lists:any(fun(V) -> too_deep(V, Depth + 1) end, List);
too_deep(_Value, _Depth) ->
    false.

-doc """
Whether a request can be priced in advance, which a spend limit needs: a model
with a complete price entry of its own, output caps that are positive integers,
only the top-level fields `allowed_fields/2` lists, and no provider-side tools.
Any other field may change the rate or add fees the price table cannot express
(a priority service tier, audio output, predicted outputs, web search options),
and provider-side tools (web search, MCP, code execution) add input and fees the
worst case cannot include.
""".
-spec limited_request(binary(), chat | embeddings, binary(), map()) ->
    ok | {refuse, binary(), binary()}.
limited_request(Format, Op, Model, BodyMap) ->
    Unknown = maps:keys(maps:without(allowed_fields(Format, Op), BodyMap)),
    Checks = {
        sekisho_pricing:priced(Model),
        caps_valid(BodyMap),
        Unknown,
        server_side(Format, BodyMap),
        rate_changing(Format, BodyMap)
    },
    case Checks of
        {false, _, _, _, _} ->
            {refuse, ~"model_unpriced", ~"model not priced"};
        {_, false, _, _, _} ->
            {refuse, ~"spend_request_refused", ~"invalid output cap"};
        {_, _, [_ | _], _, _} ->
            {refuse, ~"spend_request_refused", ~"field not allowed under a spend limit"};
        {_, _, _, true, _} ->
            {refuse, ~"spend_request_refused", ~"server-side tools not allowed"};
        {_, _, _, _, true} ->
            {refuse, ~"spend_request_refused", ~"content not allowed under a spend limit"};
        {true, true, [], false, false} ->
            ok
    end.

%% Embedding inputs are billed per item, each up to the context window.
inputs(#{~"input" := [First | _] = Items}) when not is_integer(First) -> length(Items);
inputs(_Body) -> 1.

%% Content billed at a rate the price table does not hold: cache writes kept
%% for an hour (twice the input rate), and audio or other content types.
rate_changing(Format, Body) ->
    Parts = [maps:get(K, Body, []) || K <- [~"messages", ~"system", ~"tools"]],
    long_cache(Parts) orelse lists:any(fun(M) -> odd_content(Format, M) end, messages(Body)).

long_cache(#{~"cache_control" := #{~"ttl" := Ttl}}) when Ttl =/= ~"5m" -> true;
long_cache(#{~"cache_control" := Control}) when not is_map(Control) -> true;
long_cache(Map) when is_map(Map) -> long_cache(maps:values(Map));
long_cache(List) when is_list(List) -> lists:any(fun long_cache/1, List);
long_cache(_Value) -> false.

messages(#{~"messages" := Messages}) when is_list(Messages) -> Messages;
messages(_Body) -> [].

odd_content(Format, #{~"content" := Parts}) when is_list(Parts) ->
    lists:any(fun(Part) -> odd_part(Format, Part) end, Parts);
odd_content(_Format, _Message) ->
    false.

odd_part(~"anthropic", #{~"type" := ~"tool_result", ~"content" := Inner}) when is_list(Inner) ->
    lists:any(fun(Part) -> odd_part(~"anthropic", Part) end, Inner);
odd_part(Format, #{~"type" := Type}) ->
    not lists:member(Type, content_types(Format));
odd_part(_Format, _Part) ->
    true.

content_types(~"anthropic") ->
    [
        ~"text",
        ~"image",
        ~"document",
        ~"tool_use",
        ~"tool_result",
        ~"thinking",
        ~"redacted_thinking"
    ];
content_types(_Format) ->
    [~"text", ~"image_url", ~"file"].

allowed_fields(~"anthropic", _Op) ->
    [
        ~"model",
        ~"messages",
        ~"max_tokens",
        ~"system",
        ~"temperature",
        ~"top_p",
        ~"top_k",
        ~"stop_sequences",
        ~"stream",
        ~"metadata",
        ~"tools",
        ~"tool_choice",
        ~"thinking"
    ];
allowed_fields(_Format, embeddings) ->
    [~"model", ~"input", ~"encoding_format", ~"dimensions", ~"user"];
allowed_fields(_Format, chat) ->
    [
        ~"model",
        ~"messages",
        ~"max_tokens",
        ~"max_completion_tokens",
        ~"temperature",
        ~"top_p",
        ~"n",
        ~"stop",
        ~"stream",
        ~"stream_options",
        ~"tools",
        ~"tool_choice",
        ~"parallel_tool_calls",
        ~"response_format",
        ~"seed",
        ~"user",
        ~"presence_penalty",
        ~"frequency_penalty",
        ~"logprobs",
        ~"top_logprobs",
        ~"reasoning_effort"
    ].

caps_valid(Body) ->
    [] =:=
        [
            Cap
         || Cap <- [~"max_tokens", ~"max_completion_tokens", ~"n"],
            not cap_valid(maps:get(Cap, Body, absent))
        ].

cap_valid(absent) -> true;
cap_valid(N) -> is_integer(N) andalso N > 0.

%% Anthropic tools without a `type` are client tools; on the OpenAI format every
%% tool names its type.
server_side(Format, #{~"tools" := Tools}) when is_list(Tools) ->
    lists:any(fun(Tool) -> server_tool(Format, Tool) end, Tools);
server_side(_Format, #{~"tools" := _}) ->
    true;
server_side(_Format, _Body) ->
    false.

server_tool(_Format, #{~"type" := Type}) -> not lists:member(Type, [~"custom", ~"function"]);
server_tool(~"anthropic", Tool) -> not is_map(Tool);
server_tool(_Format, _Tool) -> true.

spend_reserved(Key, Model, WorstCase) ->
    case sekisho_spend:reserve(Key, Model, WorstCase) of
        {ok, Held} ->
            {ok, Held};
        {exceeded, Scope} ->
            Limit = atom_to_binary(Scope),
            spend_audit(~"spend_limit_exceeded", Key, Model, #{limit => Limit}),
            {status, 429, spend_headers(Scope),
                json(#{error => ~"spend limit exceeded", limit => Limit})};
        {error, Reason} ->
            ?LOG_ERROR(#{
                event => spend_check_failed,
                virtual_key_id => maps:get(id, Key),
                reason => reason_tag(Reason)
            }),
            {status, 503, json_headers(), json(#{error => ~"spend check unavailable"})}
    end.

%% Only the daily limit frees up by itself: at the next 00:00 UTC.
spend_headers(daily) ->
    {_, Time} = calendar:universal_time(),
    Left = 86400 - calendar:time_to_seconds(Time),
    (json_headers())#{~"retry-after" => integer_to_binary(Left)};
spend_headers(_Scope) ->
    json_headers().

spend_audit(Event, Key, Model, Detail) ->
    _ = sekisho_audit:write(#{
        event => Event,
        virtual_key_id => maps:get(id, Key),
        team => maps:get(team, Key),
        model => Model,
        detail => sekisho_ledger:with_run_id(Key, Detail)
    }),
    ok.

forward_model(Format, Op, Key, BodyMap, Model, Upstream) ->
    case sekisho_upstreams:resolve(Upstream) of
        {ok, #{base_url := BaseUrl, auth_mode := AuthMode, headers := AuthHeaders}} ->
            %% Only chat streams; embeddings have no streaming semantics.
            Stream = (maps:get(~"stream", BodyMap, false) =:= true) andalso Op =:= chat,
            Sent = rewrite_body(Format, AuthMode, output_cap(Format, Op, BodyMap), Stream),
            %% From BodyMap, not Sent: the Vertex rewrite strips the model.
            Url = target_url(Format, Op, AuthMode, BaseUrl, BodyMap, Stream),
            case Stream of
                true ->
                    {stream, 200, sse_headers(), #{
                        url => Url,
                        auth_headers => AuthHeaders,
                        body => Sent,
                        format => Format,
                        key => Key,
                        model => Model
                    }};
                false ->
                    do_request(Format, Op, Key, Model, Url, AuthHeaders, Sent)
            end;
        {error, Reason} ->
            ?LOG_ERROR(#{event => upstream_resolve_failed, reason => Reason}),
            sekisho_spend:release(Key),
            {status, 502, json_headers(), json(#{error => ~"upstream unavailable"})}
    end.

%% Every chat request reaches the upstream with an output cap, so a stream the
%% client abandons is always charged at least that cap (see `sse_usage/4`).
%% Anthropic requires `max_tokens`; the OpenAI format makes it optional.
output_cap(~"openai", chat, Body) ->
    case output_caps(Body) of
        [] -> Body#{~"max_completion_tokens" => default_max_output()};
        _ -> Body
    end;
output_cap(_Format, _Op, Body) ->
    Body.

-spec output_caps(map()) -> [pos_integer()].
output_caps(Body) ->
    Caps = maps:with([~"max_tokens", ~"max_completion_tokens"], Body),
    [N || N <- maps:values(Caps), is_integer(N), N > 0].

%% How long a model call may take, or a stream may go quiet, before it is
%% abandoned and charged its estimate: `upstream_timeout_ms`, default 120 s.
%% An invalid value is logged once, at boot, by `check_config/0`.
upstream_timeout() ->
    case application:get_env(sekisho, upstream_timeout_ms) of
        {ok, N} when is_integer(N), N > 0, N =< 4294967295 -> N;
        _ -> ?UPSTREAM_TIMEOUT
    end.

-doc "Log, once at boot, an `upstream_timeout_ms` that is set but not usable.".
-spec check_config() -> ok.
check_config() ->
    case application:get_env(sekisho, upstream_timeout_ms) of
        {ok, N} when is_integer(N), N > 0, N =< 4294967295 ->
            ok;
        undefined ->
            ok;
        {ok, Bad} ->
            ?LOG_ERROR(#{event => invalid_upstream_timeout, value => Bad}),
            ok
    end.

default_max_output() ->
    case application:get_env(sekisho, default_max_output_tokens) of
        {ok, N} when is_integer(N), N > 0 -> N;
        _ -> ?MAX_OUTPUT
    end.

%% --- non-streaming forward ---

%% The request and its accounting run in an unlinked worker: a client that
%% disconnects kills the request process, not the worker, so a completed
%% upstream call is still charged.
do_request(Format, Op, Key, Model, Url, AuthHeaders, BodyMap) ->
    ensure_started(),
    Encoded = iolist_to_binary(json:encode(BodyMap)),
    Request = {binary_to_list(Url), http_headers(AuthHeaders), "application/json", Encoded},
    Estimate = estimate(Op, BodyMap, Encoded),
    Caller = self(),
    Tag = make_ref(),
    {Pid, Mon} = spawn_monitor(fun() ->
        _ = process_flag(max_heap_size, heap_cap()),
        Caller ! {Tag, request(Format, Op, Key, Model, Estimate, Request)}
    end),
    receive
        {Tag, Result} ->
            demonitor(Mon, [flush]),
            Result;
        {'DOWN', Mon, process, Pid, Reason} ->
            ?LOG_ERROR(#{event => upstream_request_crashed, reason => reason_tag(Reason)}),
            {status, 502, json_headers(), json(#{error => ~"upstream error"})}
    end.

request(Format, Op, Key, Model, Estimate, Request) ->
    HttpOpts = [{timeout, upstream_timeout()}, {ssl, sekisho_http:ssl_opts()}],
    case request_with_retries(Request, HttpOpts, 1) of
        {ok, {{_, Code, _}, _RespHeaders, RespBody}} when Code >= 200, Code < 300 ->
            account(Key, Model, response_usage(Format, Op, Key, Model, Estimate, RespBody)),
            {status, Code, json_headers(), RespBody};
        {ok, {{_, Code, _}, _RespHeaders, RespBody}} ->
            settled_error(Code, Key, Model, Estimate),
            {status, Code, json_headers(), upstream_error_body(Code, RespBody)};
        {error, Reason} ->
            ?LOG_ERROR(#{event => upstream_request_failed, reason => reason_tag(Reason)}),
            failed(Key, Model, Estimate, Reason),
            {status, 502, json_headers(), json(#{error => ~"upstream error"})}
    end.

%% Statuses the provider may have billed for are charged the estimate; see
%% `unserved/1`.
settled_error(Code, Key, Model, Estimate) ->
    case unserved(Code) of
        true -> sekisho_spend:release(Key);
        false -> account(Key, Model, estimated(Key, Model, Estimate))
    end.

-doc """
Whether an upstream error status means the request was not served, so it cost
nothing: a 4xx, or a 5xx the provider sends instead of running the request.
Any other 5xx (a gateway or edge timeout such as 502, 504, 520, 524) may come
after the provider ran it and is charged.
""".
-spec unserved(non_neg_integer()) -> boolean().
unserved(Code) ->
    Code < 500 orelse lists:member(Code, [500, 501, 503, 505, 529]).

%% A request that never connected cost nothing. Any other failure (a timeout,
%% a connection cut mid-response) may have reached the provider, which bills
%% what it generated, so it is charged the estimate.
failed(Key, Model, Estimate, Reason) ->
    case unsent(Reason) of
        true -> sekisho_spend:release(Key);
        false -> account(Key, Model, estimated(Key, Model, Estimate))
    end.

%% Errors raised before any byte reached the provider: no connection, an
%% upstream the proxy cannot carry safely, or the HTTP client restarting (ADR 0016).
unsent({failed_connect, _}) -> true;
%% The proxy refused the CONNECT, so the request itself was never sent.
unsent({could_not_establish_ssl_tunnel, _}) -> true;
unsent(untunnelable_host) -> true;
unsent(http_client_unavailable) -> true;
unsent(_Reason) -> false.

%% A 200 whose usage cannot be read is charged the estimate made before the
%% request, and audited.
response_usage(Format, Op, Key, Model, Estimate, RespBody) ->
    case decoded_usage(Format, Op, RespBody) of
        {ok, Usage} -> Usage;
        error -> estimated(Key, Model, Estimate)
    end.

%% Decoded in its own capped process, so a body too large to decode even
%% without its arrays falls back to the estimate instead of killing the worker.
%% A decode error is caught, so no crash report carries response bytes.
decoded_usage(Format, Op, RespBody) ->
    Caller = self(),
    Tag = make_ref(),
    {Pid, Mon} = spawn_monitor(fun() ->
        _ = process_flag(max_heap_size, heap_cap()),
        Result =
            try
                usage(Format, Op, usage_only(RespBody))
            catch
                error:_ -> error
            end,
        Caller ! {Tag, Result}
    end),
    receive
        {Tag, Result} ->
            demonitor(Mon, [flush]),
            Result;
        {'DOWN', Mon, process, Pid, _} ->
            error
    end.

estimated(#{id := KeyId} = Key, Model, #{input := In, output := Out} = Estimate) ->
    ?LOG_WARNING(#{event => usage_estimated, virtual_key_id => KeyId}),
    _ =
        try
            sekisho_audit:write(#{
                event => ~"usage_estimated",
                virtual_key_id => KeyId,
                team => maps:get(team, Key),
                model => Model,
                detail => sekisho_ledger:with_run_id(Key, #{
                    input_tokens => In, output_tokens => Out
                })
            })
        catch
            _:_ -> ok
        end,
    Estimate.

%% Charged when the real usage is unknown: the request body's bytes divided by
%% four as input, and the output cap as output. Embeddings produce no output.
%% Marked `estimated`: under a spend limit it is charged at least what the
%% request held (`sekisho_ledger:record/3`).
estimate(chat, Body, Encoded) ->
    (usage_map(byte_size(Encoded) div 4, max_output(Body, 0)))#{estimated => true};
estimate(embeddings, _Body, Encoded) ->
    (usage_map(byte_size(Encoded) div 4, 0))#{estimated => true}.

%% Bounded retry on transport errors and retryable statuses (429, 5xx) with
%% exponential backoff + jitter. The forward is an idempotent re-send of the same
%% buffered request, so a retry cannot duplicate a side effect the client sees -
%% usage is accounted only on the final 200. Streaming is never retried (a partial
%% stream may already have reached the client).
request_with_retries(Request, HttpOpts, Attempt) ->
    Result = sekisho_http:request(Request, HttpOpts, [{body_format, binary}]),
    case {retryable(Result), Attempt >= max_attempts()} of
        {true, false} ->
            backoff(Attempt),
            request_with_retries(Request, HttpOpts, Attempt + 1);
        {_, _} ->
            Result
    end.

%% Only a request that never connected is retried: any other error may have
%% reached the provider, and a retry would be billed again.
retryable({error, {failed_connect, _}}) -> true;
retryable({error, http_client_unavailable}) -> true;
retryable({ok, {{_, Code, _}, _, _}}) -> lists:member(Code, [429, 500, 503, 529]);
retryable(_) -> false.

backoff(Attempt) ->
    #{base_delay_ms := Base, max_delay_ms := Max} = retry_config(),
    Capped = min(Max, Base * (1 bsl (Attempt - 1))),
    Jitter = rand:uniform(Base),
    timer:sleep(Capped + Jitter).

max_attempts() ->
    maps:get(max_attempts, retry_config()).

retry_config() ->
    Defaults = #{max_attempts => 3, base_delay_ms => 200, max_delay_ms => 2000},
    maps:merge(Defaults, application:get_env(sekisho, retry, #{})).

%% --- streaming forward (true SSE passthrough) ---

-doc """
Serve a `{stream, Code, Headers, Spec}` from `forward/3`: relay the upstream SSE
stream to the client and return the finished `Req`. Upstream errors before the
first chunk are replied to with a buffered status. Nothing raises once the
stream has started, except the exit that ends the process when the client goes
away; the upstream request is cancelled and the partial usage accounted first
(see `sse_usage/4`).
""".
-spec stream(cowboy:http_status(), cowboy:http_headers(), map(), cowboy_req:req()) ->
    cowboy_req:req().
stream(Code, Headers, Spec, Req0) ->
    ensure_started(),
    #{url := Url, auth_headers := AuthHeaders, body := Body, key := Key, model := Model} = Spec,
    Encoded = iolist_to_binary(json:encode(Body)),
    Request = {
        binary_to_list(Url),
        [{"accept", "text/event-stream"} | http_headers(AuthHeaders)],
        "application/json",
        Encoded
    },
    HttpOpts = [{timeout, upstream_timeout()}, {ssl, sekisho_http:ssl_opts()}],
    AsyncOpts = [{sync, false}, {stream, self}, {body_format, binary}],
    _ = process_flag(trap_exit, true),
    case sekisho_http:request(Request, HttpOpts, AsyncOpts) of
        {ok, ReqId} ->
            Estimate = estimate(chat, Body, Encoded),
            Guard = guard(ReqId, Key, Model, Estimate),
            await_first(ReqId, Code, Headers, Req0, Spec#{estimate => Estimate, guard => Guard});
        {error, Reason} ->
            ?LOG_ERROR(#{event => upstream_stream_failed, reason => reason_tag(Reason)}),
            failed(Key, Model, estimate(chat, Body, Encoded), Reason),
            error_reply(Req0, 502, ~"upstream error")
    end.

%% Decide stream-vs-error from the first async message, before stream_reply.
await_first(ReqId, Code, Headers, Req0, Spec) ->
    receive
        {http, {ReqId, stream_start, _Hdrs}} ->
            put(?STREAMED, true),
            Req = cowboy_req:stream_reply(Code, Headers, Req0),
            relay(ReqId, Req, Spec, sse_new());
        {http, {ReqId, {{_, UpCode, _}, _Hdrs, UpBody}}} ->
            %% Non-2xx: httpc does not stream it. Pass the provider status + body
            %% through as a buffered reply (masked when configured).
            stream_error_status(Spec, UpCode),
            passthrough_reply(Req0, UpCode, upstream_error_body(UpCode, UpBody));
        {http, {ReqId, {error, Reason}}} ->
            stream_failed(Spec, Reason),
            ?LOG_ERROR(#{event => upstream_stream_error, reason => reason_tag(Reason)}),
            error_reply(Req0, 502, ~"upstream error");
        {'EXIT', _, Why} ->
            disconnected(ReqId, Spec, sse_new(), Why)
    after upstream_timeout() ->
        %% The provider may have been generating all along: charge the estimate.
        ok = sekisho_http:cancel_request(ReqId),
        settle(Spec, sse_new()),
        error_reply(Req0, 504, ~"upstream timeout")
    end.

%% As `settled_error/4`.
%% httpc streams only a 200, so any other 2xx arrives here, and is charged.
stream_error_status(Spec, Code) ->
    case Code >= 300 andalso unserved(Code) of
        true -> release(Spec);
        false -> settle(Spec, sse_new())
    end.

%% As `failed/4`: uncharged only if the request never connected.
stream_failed(Spec, Reason) ->
    case unsent(Reason) of
        true -> release(Spec);
        false -> settle(Spec, sse_new())
    end.

%% Relay each upstream chunk to the client, keeping only the usage it reports.
relay(ReqId, Req, #{format := Format} = Spec, Sse) ->
    receive
        {http, {ReqId, stream, Chunk}} ->
            Sse1 = sse_scan(Format, Chunk, Sse),
            ok = seen_input(Spec, Sse, Sse1),
            ok = cowboy_req:stream_body(Chunk, nofin, Req),
            relay(ReqId, Req, Spec, Sse1);
        {http, {ReqId, stream_end, _Hdrs}} ->
            %% Account before fin, so usage is durable before the client sees the
            %% stream complete.
            settle(Spec, Sse#{finished => true}),
            ok = cowboy_req:stream_body(<<>>, fin, Req),
            Req;
        {http, {ReqId, {error, Reason}}} ->
            ?LOG_ERROR(#{event => upstream_stream_interrupted, reason => reason_tag(Reason)}),
            settle(Spec, Sse),
            ok = cowboy_req:stream_body(<<>>, fin, Req),
            Req;
        {'EXIT', _, Why} ->
            disconnected(ReqId, Spec, Sse, Why)
    after upstream_timeout() ->
        ok = sekisho_http:cancel_request(ReqId),
        settle(Spec, Sse),
        ok = cowboy_req:stream_body(<<>>, fin, Req),
        Req
    end.

%% The client went away mid-request: stop the upstream generating, charge what
%% the request may have cost, and end the process.
-spec disconnected(reference(), map(), sse(), term()) -> no_return().
disconnected(ReqId, Spec, Sse, Why) ->
    ok = sekisho_http:cancel_request(ReqId),
    settle(Spec, Sse),
    exit(Why).

%% Tell the guard when the input counters the stream reported change, before
%% the chunk is relayed: a request process killed while relaying it is then
%% still charged the provider's count.
seen_input(#{guard := Guard}, #{seen := Before}, #{seen := After}) ->
    case {maps:get(input, Before, none), maps:get(input, After, none)} of
        {Same, Same} ->
            ok;
        {_, Input} ->
            Guard ! {self(), seen_input, Input},
            ok
    end.

%% The guard is the only writer of a stream's usage. The request process sends
%% it the usage to charge; if the request process dies first (a client that
%% stops reading leaves it blocked in `cowboy_req:stream_body/3` until Cowboy
%% kills it), the guard cancels the upstream request and charges the estimate
%% made before the stream started, with the input counters the stream already
%% reported in place of the estimated input. Messages
%% from one process arrive in order, so anything sent before a kill is seen
%% before the 'DOWN'. It holds the key row, the model, the estimate and those
%% counters, never the request body or the upstream credential.
guard(ReqId, Key, Model, Estimate) ->
    Owner = self(),
    spawn(fun() ->
        Ref = monitor(process, Owner),
        guard_loop(
            #{owner => Owner, ref => Ref, req => ReqId, key => Key, model => Model}, Estimate, none
        )
    end).

guard_loop(
    #{owner := Owner, ref := Ref, req := ReqId, key := Key, model := Model} = G, Estimate, Input
) ->
    receive
        {Owner, seen_input, Seen} ->
            guard_loop(G, Estimate, Seen);
        {Owner, usage, Usage} ->
            account(Key, Model, Usage);
        {Owner, release} ->
            sekisho_spend:release(Key);
        {'DOWN', Ref, process, Owner, _} ->
            %% Charging must not depend on the cancel succeeding.
            try
                sekisho_http:cancel_request(ReqId)
            catch
                _:_ -> ok
            end,
            account(Key, Model, with_input(Estimate, Input))
    end.

%% Fails closed: anything but three counts leaves the estimate.
with_input(Estimate, {In, Cc, Cr}) when ?IS_COUNT(In), ?IS_COUNT(Cc), ?IS_COUNT(Cr) ->
    Estimate#{input := In, cache_creation := Cc, cache_read := Cr};
with_input(Estimate, _Seen) ->
    Estimate.

%% Hand the usage to the guard and wait for it to finish writing.
settle(#{format := Format, key := Key, body := Body, guard := Guard} = Spec, Sse) ->
    #{estimate := #{input := InEst} = Estimate} = Spec,
    Usage =
        try
            sse_usage(Format, Body, InEst, Sse)
        catch
            Class:Reason ->
                ?LOG_ERROR(#{
                    event => stream_accounting_failed,
                    virtual_key_id => maps:get(id, Key),
                    class => Class,
                    reason => reason_tag(Reason)
                }),
                Estimate
        end,
    Mon = monitor(process, Guard),
    Guard ! {self(), usage, Usage},
    receive
        {'DOWN', Mon, process, Guard, _} -> ok
    after ?SETTLE_TIMEOUT ->
        demonitor(Mon, [flush]),
        ok
    end.

release(#{guard := Guard}) ->
    Guard ! {self(), release},
    ok.

-doc "Whether this request process has started a streamed response.".
-spec streamed() -> boolean().
streamed() ->
    get(?STREAMED) =:= true.

%% Rate-limit tokens first: they live in ETS and cannot fail on a database
%% error, so a ledger failure never also frees the TPM window.
account(#{id := KeyId} = Key, Model, Usage) ->
    try
        ok = sekisho_ratelimit:add_tokens(KeyId, total_tokens(Usage)),
        sekisho_ledger:record(Key, Model, Usage)
    of
        ok -> ok;
        {error, Reason} -> accounting_failed(Key, Model, Usage, error, Reason)
    catch
        Class:Reason -> accounting_failed(Key, Model, Usage, Class, Reason)
    end.

accounting_failed(#{id := KeyId} = Key, Model, Usage, Class, Reason) ->
    ?LOG_ERROR(#{
        event => accounting_failed,
        virtual_key_id => KeyId,
        class => Class,
        reason => reason_tag(Reason)
    }),
    #{input := In, output := Out, cache_creation := Cc, cache_read := Cr} = Usage,
    _ =
        try
            sekisho_audit:write(#{
                event => ~"accounting_failed",
                virtual_key_id => KeyId,
                team => maps:get(team, Key),
                model => Model,
                detail => sekisho_ledger:with_run_id(Key, #{
                    input_tokens => In,
                    output_tokens => Out,
                    cache_creation_tokens => Cc,
                    cache_read_tokens => Cr
                })
            })
        catch
            _:_ -> ok
        end,
    ok.

-doc """
A loggable tag for a crash reason: the atom itself, or the leading atom of a
tagged tuple, else `other`. Reasons can carry the request (and its key) or
request bytes, so they are never logged whole.
""".
-spec reason_tag(term()) -> atom().
reason_tag(Reason) when is_atom(Reason) -> Reason;
reason_tag(Reason) when is_tuple(Reason), tuple_size(Reason) > 0 ->
    case element(1, Reason) of
        Tag when is_atom(Tag) -> Tag;
        _ -> other
    end;
reason_tag(_) ->
    other.

total_tokens(#{input := In, output := Out, cache_creation := Cc, cache_read := Cr}) ->
    In + Out + Cc + Cr.

error_reply(Req0, Code, Message) ->
    passthrough_reply(Req0, Code, json(#{error => Message})).

passthrough_reply(Req0, Code, Body) ->
    cowboy_req:reply(Code, json_headers(), Body, Req0).

%% --- auth ---

authenticate(Req) ->
    case key_from_headers(cowboy_req:headers(Req)) of
        {ok, Token} -> sekisho_keys:verify(Token);
        error -> {error, no_key}
    end.

-doc "Extract the virtual key from `authorization: Bearer ...` or `x-api-key`.".
-spec key_from_headers(map()) -> {ok, binary()} | error.
key_from_headers(Headers) ->
    case Headers of
        #{~"authorization" := <<"Bearer ", Token/binary>>} -> {ok, Token};
        #{~"x-api-key" := Token} when is_binary(Token) -> {ok, Token};
        _ -> error
    end.

-doc """
The run a request belongs to, from the `x-sekisho-run-id` header: 1 to 128
characters of `A-Z a-z 0-9 . _ : -`. Absent is allowed unless the key has
`require_run_id` or a per-run spend limit. See ADR 0014 and ADR 0015.
""".
-spec run_id(map(), map()) -> {ok, binary() | undefined} | {error, binary()}.
run_id(#{~"x-sekisho-run-id" := Id}, _Key) ->
    case re:run(Id, ~"\\A[A-Za-z0-9._:-]{1,128}\\z", [{capture, none}]) of
        match -> {ok, Id};
        nomatch -> {error, ~"invalid run id"}
    end;
run_id(_Headers, #{require_run_id := true}) ->
    {error, ~"run id required"};
run_id(_Headers, #{run_cost_limit_micros := Limit}) when is_integer(Limit) ->
    {error, ~"run id required"};
run_id(_Headers, _Key) ->
    {ok, undefined}.

over_budget(#{budget_tokens := Budget, spent_tokens := Spent}) when is_integer(Budget) ->
    Spent >= Budget;
over_budget(_) ->
    false.

%% --- target + body rewriting (pure) ---

-doc "Build the upstream URL for a request (per format, operation, auth mode, and stream flag).".
-spec target_url(binary(), chat | embeddings, binary(), binary(), map(), boolean()) -> binary().
target_url(~"anthropic", chat, ~"api_key", Base, _Body, _Stream) ->
    <<Base/binary, "/v1/messages">>;
target_url(~"openai", chat, _AuthMode, Base, _Body, _Stream) ->
    <<Base/binary, "/chat/completions">>;
target_url(~"openai", embeddings, _AuthMode, Base, _Body, _Stream) ->
    <<Base/binary, "/embeddings">>;
target_url(~"anthropic", chat, ~"gcp_oauth", Base, Body, Stream) ->
    Model = maps:get(~"model", Body, ~""),
    Action =
        case Stream of
            true -> ~":streamRawPredict";
            false -> ~":rawPredict"
        end,
    <<Base/binary, "/publishers/anthropic/models/", Model/binary, Action/binary>>.

-doc """
Whether a request's `model` is safe to forward to an upstream of this format
and auth mode. The Vertex lane (`anthropic` with `gcp_oauth`) puts the model in
the URL path of a request that carries the operator's GCP token, so there it
must be 1 to 128 of `A-Z a-z 0-9 . _ @ -`: no `/`, `?`, `#`, `%` or `:` that
could steer the path or query on the Vertex host. Everywhere else the model only
travels in the JSON body, so it must be 1 to 255 bytes of printable ASCII
(`0x21` to `0x7E`), which admits `google/gemini-2.0-flash-001` and
`ft:gpt-4o-mini:org:custom:abc123`.
""".
-spec valid_model(binary(), binary(), term()) -> boolean().
valid_model(~"anthropic", ~"gcp_oauth", Model) when is_binary(Model) ->
    re:run(Model, ~"\\A[A-Za-z0-9._@-]{1,128}\\z", [{capture, none}]) =:= match;
valid_model(_Format, _AuthMode, Model) when is_binary(Model) ->
    re:run(Model, ~"\\A[\\x21-\\x7E]{1,255}\\z", [{capture, none}]) =:= match;
valid_model(_Format, _AuthMode, _Model) ->
    false.

-doc "Rewrite the request body only as the upstream requires.".
-spec rewrite_body(binary(), binary(), map(), boolean()) -> map().
rewrite_body(~"anthropic", ~"gcp_oauth", Body, _Stream) ->
    %% Vertex carries the version in the body and the model in the URL.
    (maps:remove(~"model", Body))#{~"anthropic_version" => ?VERTEX_ANTHROPIC_VERSION};
rewrite_body(~"openai", _AuthMode, Body, true) ->
    %% Without this, Gemini's OpenAI-compat stream omits the final usage chunk.
    Opts =
        case maps:get(~"stream_options", Body, #{}) of
            #{} = Map -> Map;
            null -> #{}
        end,
    Body#{~"stream_options" => Opts#{~"include_usage" => true}};
rewrite_body(_Format, _AuthMode, Body, _Stream) ->
    Body.

%% --- usage extraction ---

-doc """
Pull a usage map from a decoded (non-stream) provider response. The map carries
`input`, `output`, and the two prompt-cache counters (`cache_creation`,
`cache_read`); cache counters are 0 for providers that do not report them. On the
OpenAI format `prompt_tokens` includes cached tokens, reported in
`prompt_tokens_details.cached_tokens`; those are moved from `input` to
`cache_read`, so they are charged at the cache-read rate. Embeddings responses
carry only `prompt_tokens` (no completion), so output is 0. `error` when the
response reports no usable counters, or an Anthropic cache counter that is
present but not a count.
""".
-spec usage(binary(), chat | embeddings, term()) -> {ok, sekisho_ledger:usage()} | error.
usage(~"anthropic", chat, #{~"usage" := #{~"input_tokens" := In, ~"output_tokens" := Out} = U}) when
    ?IS_COUNT(In),
    ?IS_COUNT(Out),
    ?IS_OPT_COUNT(~"cache_creation_input_tokens", U),
    ?IS_OPT_COUNT(~"cache_read_input_tokens", U)
->
    {ok, #{
        input => In,
        output => Out,
        cache_creation => count(~"cache_creation_input_tokens", U),
        cache_read => count(~"cache_read_input_tokens", U)
    }};
usage(~"openai", chat, #{
    ~"usage" := #{~"prompt_tokens" := In, ~"completion_tokens" := Out} = U
}) when
    ?IS_COUNT(In), ?IS_COUNT(Out)
->
    Cached = cached(In, U),
    {ok, #{input => In - Cached, output => Out, cache_creation => 0, cache_read => Cached}};
usage(~"openai", embeddings, #{~"usage" := #{~"prompt_tokens" := In}}) when ?IS_COUNT(In) ->
    {ok, usage_map(In, 0)};
usage(_Format, _Op, _Other) ->
    error.

usage_map(In, Out) ->
    #{input => In, output => Out, cache_creation => 0, cache_read => 0}.

-doc """
Cached prompt tokens in an OpenAI-format usage object, from
`prompt_tokens_details.cached_tokens`. 0 when absent, not a count, or more than
`prompt_tokens`, so a malformed report is charged at the full input rate.
""".
-spec cached(non_neg_integer(), map()) -> non_neg_integer().
cached(Prompt, #{~"prompt_tokens_details" := #{~"cached_tokens" := N}}) when
    ?IS_COUNT(N), N =< Prompt
->
    N;
cached(_Prompt, _Usage) ->
    0.

count(Name, Map) ->
    case maps:get(Name, Map, 0) of
        N when ?IS_COUNT(N) -> N;
        _ -> 0
    end.

-doc """
Decode a JSON document keeping only what usage can be read from: every array
decodes to `[]` and every float to the atom `float`, so content, embeddings and
logprobs are never built as terms, and a float where a token count belongs is
not a count. Raises on anything that is not a single JSON value.
""".
-spec usage_only(binary()) -> term().
usage_only(Bin) ->
    Decoders = #{
        array_start => fun(_) -> [] end,
        array_push => fun(_, Acc) -> Acc end,
        array_finish => fun(_, Old) -> {[], Old} end,
        float => fun(_) -> float end
    },
    {Term, ok, <<>>} = json:decode(Bin, ok, Decoders),
    Term.

%% --- streamed usage ---

-type sse() :: #{
    carry := binary() | skip,
    seen := #{
        input => {non_neg_integer(), non_neg_integer(), non_neg_integer()},
        output => non_neg_integer(),
        finished => true
    },
    bytes := non_neg_integer(),
    finished => true
}.

-doc """
A stream's usage state: the counters seen so far, the bytes relayed, and the
unterminated last line. The stream body itself is never kept.
""".
-spec sse_new() -> sse().
sse_new() ->
    #{carry => <<>>, seen => #{}, bytes => 0}.

-doc """
Fold one upstream chunk into the usage state. Only complete `data:` lines that
mention `"usage"` are decoded, with `usage_only/1`. A line longer than 1 MiB is
skipped, not decoded. OpenAI reports both counters in its usage chunk (the last
one wins); Anthropic reports input and prompt-cache counters in
`message_start` and output in each `message_delta` (the last one wins). A
counter that is present but not a count clears what was seen for it, so the
estimate applies instead of an earlier, lower value.
""".
-spec sse_scan(binary(), binary(), sse()) -> sse().
sse_scan(Format, Chunk, #{carry := Carry, seen := Seen, bytes := Bytes} = Sse) ->
    {Rest, Seen1} = lines(Format, Carry, Chunk, Seen),
    Sse#{carry := Rest, seen := Seen1, bytes := Bytes + byte_size(Chunk)}.

lines(Format, Carry, Chunk, Seen) ->
    case binary:split(Chunk, ~"\n") of
        [Partial] ->
            {append(Carry, Partial), Seen};
        [Tail, Rest] ->
            lines(Format, <<>>, Rest, line(Format, append(Carry, Tail), Seen))
    end.

append(skip, _Data) ->
    skip;
append(Carry, Data) when byte_size(Carry) + byte_size(Data) > ?MAX_LINE ->
    skip;
append(Carry, Data) ->
    <<Carry/binary, Data/binary>>.

%% The provider's terminal event: the stream is complete even if the client
%% closes before the body ends. Model output is JSON-escaped, so it cannot forge
%% one of these lines.
line(~"openai", <<"data: [DONE]", _/binary>>, Seen) ->
    Seen#{finished => true};
line(~"openai", <<"data:[DONE]", _/binary>>, Seen) ->
    Seen#{finished => true};
line(~"anthropic", <<"event: message_stop", _/binary>>, Seen) ->
    Seen#{finished => true};
line(Format, <<"data:", Data/binary>>, Seen) ->
    case binary:match(Data, ~"\"usage\"") of
        nomatch ->
            Seen;
        _ ->
            try usage_only(Data) of
                Obj -> seen(Format, Obj, Seen)
            catch
                error:_ -> Seen
            end
    end;
line(_Format, _Line, Seen) ->
    Seen.

seen(~"anthropic", #{~"message" := #{~"usage" := #{~"input_tokens" := In} = U}}, Seen) when
    ?IS_COUNT(In),
    ?IS_OPT_COUNT(~"cache_creation_input_tokens", U),
    ?IS_OPT_COUNT(~"cache_read_input_tokens", U)
->
    Input = {In, count(~"cache_creation_input_tokens", U), count(~"cache_read_input_tokens", U)},
    maps:merge(#{input => Input}, Seen);
seen(~"anthropic", #{~"message" := #{~"usage" := #{~"input_tokens" := _}}}, Seen) ->
    maps:remove(input, Seen);
seen(~"anthropic", #{~"usage" := #{~"output_tokens" := Out}}, Seen) when ?IS_COUNT(Out) ->
    Seen#{output => Out};
seen(~"anthropic", #{~"usage" := #{~"output_tokens" := _}}, Seen) ->
    maps:remove(output, Seen);
seen(
    ~"openai", #{~"usage" := #{~"prompt_tokens" := In, ~"completion_tokens" := Out} = U}, Seen
) when
    ?IS_COUNT(In), ?IS_COUNT(Out)
->
    Cached = cached(In, U),
    Seen#{input => {In - Cached, 0, Cached}, output => Out};
seen(~"openai", #{~"usage" := #{~"prompt_tokens" := _, ~"completion_tokens" := _}}, Seen) ->
    maps:without([input, output], Seen);
seen(_Format, _Obj, Seen) ->
    Seen.

-doc """
Usage to charge for a stream, finished or cut short. Counters the stream
reported are used as-is. An unreported output count is charged as the request's
`max_tokens` or `max_completion_tokens` (the larger when both are set), else as
the relayed bytes divided by four or `default_max_output_tokens`, whichever is
larger, times `n`; an unreported input count as `InputEstimate`, the request
body's bytes divided by four. Both fallbacks overestimate on purpose: a stream
that hides its usage or is abandoned must never be cheaper than one that
reports it.
""".
-spec sse_usage(binary(), map(), non_neg_integer(), sse()) -> sekisho_ledger:usage().
sse_usage(Format, Body, InputEstimate, #{carry := Carry, seen := Seen0, bytes := Bytes} = Sse) ->
    Seen =
        case Carry of
            skip -> Seen0;
            _ -> line(Format, Carry, Seen0)
        end,
    {In, Cc, Cr} = maps:get(input, Seen, {InputEstimate, 0, 0}),
    #{
        input => In,
        output => maps:get(output, Seen, max_output(Body, Bytes)),
        cache_creation => Cc,
        cache_read => Cr,
        %% Counters from a stream that did not finish may be partial.
        estimated =>
            not ((is_map_key(finished, Seen) orelse is_map_key(finished, Sse)) andalso
                is_map_key(input, Seen) andalso is_map_key(output, Seen))
    }.

max_output(Body, Bytes) ->
    N = choices(Body),
    case largest(output_caps(Body), 0) of
        0 -> max(Bytes div 4, default_max_output() * N);
        Cap -> Cap * N
    end.

largest([], Max) -> Max;
largest([N | Rest], Max) -> largest(Rest, max(N, Max)).

choices(#{~"n" := N}) when is_integer(N), N > 0 -> N;
choices(_Body) -> 1.

%% --- helpers ---

%% `connection: close` stops httpc re-sending a request by itself when a reused
%% connection drops after the provider received it: the provider would bill
%% both, and a stream would splice two generations together.
http_headers(AuthHeaders) ->
    [{"connection", "close"} | [{binary_to_list(K), binary_to_list(V)} || {K, V} <- AuthHeaders]].

sse_headers() ->
    #{~"content-type" => ~"text/event-stream", ~"cache-control" => ~"no-cache"}.

json_headers() ->
    #{~"content-type" => ~"application/json"}.

json(Map) ->
    iolist_to_binary(json:encode(Map)).

-doc """
The body to return for a non-2xx upstream response. Passthrough (the provider's
raw body) by default; a generic masked body when `mask_upstream_errors` is set.
See ADR 0004. The upstream status code is preserved by the caller either way.
""".
-spec upstream_error_body(non_neg_integer(), binary()) -> binary().
upstream_error_body(Code, RawBody) ->
    case application:get_env(sekisho, mask_upstream_errors, false) of
        true ->
            ?LOG_INFO(#{event => upstream_error_masked, status => Code}),
            json(#{error => ~"upstream error"});
        false ->
            RawBody
    end.

ensure_started() ->
    _ = inets:start(),
    _ = ssl:start(),
    ok.
