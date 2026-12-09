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

-export([forward/3, stream/4]).
%% Pure helpers, exported for unit tests.
-export([key_from_headers/1, target_url/6, rewrite_body/4, usage/3, stream_usage/2]).
-export([partial_usage/3, reason_tag/1, streamed/0]).
-export([upstream_error_body/2, retryable/1]).

-export_type([result/0]).

-type result() ::
    {status, cowboy:http_status(), cowboy:http_headers(), binary()}
    | {stream, cowboy:http_status(), cowboy:http_headers(), map()}.

-define(TIMEOUT, 120_000).
-define(MAX_BODY, 33_554_432).
-define(BODY_CHUNK, 1_048_576).
-define(BODY_PERIOD, 15_000).
-define(BODY_TIMEOUT, 30_000).
-define(MAX_HEAP, 16_777_216).
-define(MAX_OUTPUT, 4096).
-define(MAX_MODEL, 255).
-define(STREAMED, sekisho_streamed).
-define(VERTEX_ANTHROPIC_VERSION, ~"vertex-2023-10-16").

-doc "Forward a request for a given operation (`chat` or `embeddings`).".
-spec forward(anthropic | openai, chat | embeddings, cowboy_req:req()) -> result().
forward(Lane, Op, Req) ->
    case authenticate(Req) of
        {error, _} ->
            {status, 401, json_headers(), json(#{error => ~"invalid api key"})};
        {ok, Key} ->
            case over_budget(Key) of
                true ->
                    _ = sekisho_audit:write(#{
                        event => ~"budget_exceeded",
                        virtual_key_id => maps:get(id, Key),
                        team => maps:get(team, Key)
                    }),
                    {status, 429, json_headers(), json(#{error => ~"token budget exceeded"})};
                false ->
                    check_rate_limit(Lane, Op, Key, Req)
            end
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
                team => maps:get(team, Key)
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
        {ok, #{~"model" := Model}} when not is_binary(Model); byte_size(Model) > ?MAX_MODEL ->
            bad_request(~"invalid model");
        {ok, #{~"stream_options" := Opts}} when not is_map(Opts), Opts =/= null ->
            bad_request(~"invalid stream_options");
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

forward_authorized(Lane, Op, Key, BodyMap) ->
    {ok, Upstream} = sekisho_upstreams:get(maps:get(upstream_id, Key)),
    Format = atom_to_binary(Lane),
    case sekisho_upstreams:resolve(Upstream) of
        {ok, #{base_url := BaseUrl, auth_mode := AuthMode, headers := AuthHeaders}} ->
            Model = maps:get(~"model", BodyMap, ~"unknown"),
            %% Only chat streams; embeddings have no streaming semantics.
            Stream = (maps:get(~"stream", BodyMap, false) =:= true) andalso Op =:= chat,
            Sent = rewrite_body(Format, AuthMode, output_cap(Format, Op, BodyMap), Stream),
            Url = target_url(Format, Op, AuthMode, BaseUrl, Sent, Stream),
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
            {status, 502, json_headers(), json(#{error => ~"upstream unavailable"})}
    end.

%% Every chat request reaches the upstream with an output cap, so a stream the
%% client abandons is always charged at least that cap (see `partial_usage/3`).
%% Anthropic requires `max_tokens`; the OpenAI format makes it optional.
output_cap(~"openai", chat, Body) ->
    case output_caps(Body) of
        [] -> Body#{~"max_completion_tokens" => default_max_output()};
        _ -> Body
    end;
output_cap(_Format, _Op, Body) ->
    Body.

output_caps(Body) ->
    Caps = maps:with([~"max_tokens", ~"max_completion_tokens"], Body),
    [N || N <- maps:values(Caps), is_integer(N), N > 0].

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
    Request = {
        binary_to_list(Url),
        http_headers(AuthHeaders),
        "application/json",
        iolist_to_binary(json:encode(BodyMap))
    },
    Caller = self(),
    Tag = make_ref(),
    {Pid, Mon} = spawn_monitor(fun() ->
        _ = process_flag(max_heap_size, heap_cap()),
        Caller ! {Tag, request(Format, Op, Key, Model, Request)}
    end),
    receive
        {Tag, Result} ->
            demonitor(Mon, [flush]),
            Result;
        {'DOWN', Mon, process, Pid, Reason} ->
            ?LOG_ERROR(#{event => upstream_request_crashed, reason => reason_tag(Reason)}),
            {status, 502, json_headers(), json(#{error => ~"upstream error"})}
    end.

request(Format, Op, Key, Model, Request) ->
    HttpOpts = [{timeout, ?TIMEOUT}, {ssl, sekisho_http:ssl_opts()}],
    case request_with_retries(Request, HttpOpts, 1) of
        {ok, {{_, 200, _}, _RespHeaders, RespBody}} ->
            account(Key, Model, usage(Format, Op, json:decode(RespBody))),
            {status, 200, json_headers(), RespBody};
        {ok, {{_, Code, _}, _RespHeaders, RespBody}} ->
            {status, Code, json_headers(), upstream_error_body(Code, RespBody)};
        {error, Reason} ->
            ?LOG_ERROR(#{event => upstream_request_failed, reason => reason_tag(Reason)}),
            {status, 502, json_headers(), json(#{error => ~"upstream error"})}
    end.

%% Bounded retry on transport errors and retryable statuses (429, 5xx) with
%% exponential backoff + jitter. The forward is an idempotent re-send of the same
%% buffered request, so a retry cannot duplicate a side effect the client sees -
%% usage is accounted only on the final 200. Streaming is never retried (a partial
%% stream may already have reached the client).
request_with_retries(Request, HttpOpts, Attempt) ->
    Result = httpc:request(post, Request, HttpOpts, [{body_format, binary}]),
    case {retryable(Result), Attempt >= max_attempts()} of
        {true, false} ->
            backoff(Attempt),
            request_with_retries(Request, HttpOpts, Attempt + 1);
        {_, _} ->
            Result
    end.

retryable({error, _}) -> true;
retryable({ok, {{_, 429, _}, _, _}}) -> true;
retryable({ok, {{_, Code, _}, _, _}}) when Code >= 500, Code =< 599 -> true;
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
(see `partial_usage/3`).
""".
-spec stream(cowboy:http_status(), cowboy:http_headers(), map(), cowboy_req:req()) ->
    cowboy_req:req().
stream(Code, Headers, Spec, Req0) ->
    ensure_started(),
    #{url := Url, auth_headers := AuthHeaders, body := Body} = Spec,
    Encoded = iolist_to_binary(json:encode(Body)),
    Request = {
        binary_to_list(Url),
        [{"accept", "text/event-stream"} | http_headers(AuthHeaders)],
        "application/json",
        Encoded
    },
    HttpOpts = [{timeout, ?TIMEOUT}, {ssl, sekisho_http:ssl_opts()}],
    AsyncOpts = [{sync, false}, {stream, self}, {body_format, binary}],
    case httpc:request(post, Request, HttpOpts, AsyncOpts) of
        {ok, ReqId} ->
            _ = process_flag(trap_exit, true),
            Estimate = usage_map(byte_size(Encoded) div 4, max_output(Body, <<>>)),
            await_first(ReqId, Code, Headers, Req0, Spec#{estimate => Estimate});
        {error, Reason} ->
            ?LOG_ERROR(#{event => upstream_stream_failed, reason => reason_tag(Reason)}),
            error_reply(Req0, 502, ~"upstream error")
    end.

%% Decide stream-vs-error from the first async message, before stream_reply.
await_first(ReqId, Code, Headers, Req0, Spec) ->
    receive
        {http, {ReqId, stream_start, _Hdrs}} ->
            put(?STREAMED, true),
            #{key := Key, model := Model, estimate := Estimate} = Spec,
            Guard = guard(ReqId, Key, Model, Estimate),
            Req = cowboy_req:stream_reply(Code, Headers, Req0),
            relay(ReqId, Req, Spec#{guard => Guard}, <<>>);
        {http, {ReqId, {{_, UpCode, _}, _Hdrs, UpBody}}} ->
            %% Non-2xx: httpc does not stream it. Pass the provider status + body
            %% through as a buffered reply (masked when configured).
            passthrough_reply(Req0, UpCode, upstream_error_body(UpCode, UpBody));
        {http, {ReqId, {error, Reason}}} ->
            ?LOG_ERROR(#{event => upstream_stream_error, reason => reason_tag(Reason)}),
            error_reply(Req0, 502, ~"upstream error");
        {'EXIT', _, Why} ->
            disconnected(ReqId, Spec, <<>>, Why)
    after ?TIMEOUT ->
        _ = httpc:cancel_request(ReqId),
        error_reply(Req0, 504, ~"upstream timeout")
    end.

%% Relay each upstream chunk to the client, accumulating for usage accounting.
relay(ReqId, Req, Spec, Acc) ->
    receive
        {http, {ReqId, stream, Chunk}} ->
            ok = cowboy_req:stream_body(Chunk, nofin, Req),
            relay(ReqId, Req, Spec, <<Acc/binary, Chunk/binary>>);
        {http, {ReqId, stream_end, _Hdrs}} ->
            %% Account before fin, so usage is durable before the client sees the
            %% stream complete.
            settle(Spec, full, Acc),
            ok = cowboy_req:stream_body(<<>>, fin, Req),
            Req;
        {http, {ReqId, {error, Reason}}} ->
            ?LOG_ERROR(#{event => upstream_stream_interrupted, reason => reason_tag(Reason)}),
            settle(Spec, partial, Acc),
            ok = cowboy_req:stream_body(<<>>, fin, Req),
            Req;
        {'EXIT', _, Why} ->
            disconnected(ReqId, Spec, Acc, Why)
    after ?TIMEOUT ->
        _ = httpc:cancel_request(ReqId),
        settle(Spec, partial, Acc),
        ok = cowboy_req:stream_body(<<>>, fin, Req),
        Req
    end.

%% The client went away mid-request: stop the upstream generating, charge what
%% the request may have cost, and end the process.
-spec disconnected(reference(), map(), binary(), term()) -> no_return().
disconnected(ReqId, Spec, Acc, Why) ->
    _ = httpc:cancel_request(ReqId),
    settle(Spec, partial, Acc),
    exit(Why).

%% A request process blocked in `cowboy_req:stream_body/3` when its client goes
%% away never sees the exit signal; Cowboy kills it. The guard charges such a
%% stream the estimate made before it started (the request body's bytes divided
%% by four, and the output cap), unless the process settled first. It holds
%% neither the request body nor the upstream credential.
guard(ReqId, Key, Model, Estimate) ->
    Owner = self(),
    spawn(fun() ->
        Ref = monitor(process, Owner),
        receive
            {Owner, settled} ->
                ok;
            {'DOWN', Ref, process, Owner, _} ->
                _ = httpc:cancel_request(ReqId),
                account(Key, Model, Estimate)
        end
    end).

%% Release the guard before writing, so a process killed mid-write is never
%% charged a second time by its guard.
settle(#{format := Format, key := Key, model := Model, body := Body} = Spec, Kind, Acc) ->
    release(Spec),
    try charged(Kind, Format, Body, Acc) of
        Usage -> account(Key, Model, Usage)
    catch
        Class:Reason ->
            ?LOG_ERROR(#{
                event => stream_accounting_failed,
                virtual_key_id => maps:get(id, Key),
                class => Class,
                reason => reason_tag(Reason)
            })
    end.

charged(full, Format, _Body, Acc) -> stream_usage(Format, Acc);
charged(partial, Format, Body, Acc) -> partial_usage(Format, Body, Acc).

release(#{guard := Guard}) ->
    Guard ! {self(), settled},
    ok;
release(_Spec) ->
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
                detail => #{
                    input_tokens => In,
                    output_tokens => Out,
                    cache_creation_tokens => Cc,
                    cache_read_tokens => Cr
                }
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
`input`, `output`, and the two Anthropic prompt-cache counters
(`cache_creation`, `cache_read`); cache counters are 0 for providers that do not
report them. Embeddings responses carry only `prompt_tokens` (no completion), so
output is 0.
""".
-spec usage(binary(), chat | embeddings, map()) -> sekisho_ledger:usage().
usage(~"anthropic", chat, #{~"usage" := #{~"input_tokens" := In, ~"output_tokens" := Out} = U}) ->
    #{
        input => In,
        output => Out,
        cache_creation => maps:get(~"cache_creation_input_tokens", U, 0),
        cache_read => maps:get(~"cache_read_input_tokens", U, 0)
    };
usage(~"openai", chat, #{~"usage" := #{~"prompt_tokens" := In, ~"completion_tokens" := Out}}) ->
    usage_map(In, Out);
usage(~"openai", embeddings, #{~"usage" := #{~"prompt_tokens" := In}}) ->
    usage_map(In, 0);
usage(_Format, _Op, _Other) ->
    usage_map(0, 0).

usage_map(In, Out) ->
    #{input => In, output => Out, cache_creation => 0, cache_read => 0}.

-doc """
Pull a usage map from an accumulated SSE stream body. OpenAI puts the counters in
the final usage chunk; Anthropic splits them across `message_start` (input and
prompt-cache counters) and the last `message_delta` (output).
""".
-spec stream_usage(binary(), binary()) -> sekisho_ledger:usage().
stream_usage(~"openai", Body) ->
    usage(~"openai", chat, last_with_usage(sse_objects(Body), #{}));
stream_usage(~"anthropic", Body) ->
    Objects = sse_objects(Body),
    {In, Cc, Cr} = anthropic_input(Objects),
    #{
        input => In,
        output => anthropic_output(Objects, 0),
        cache_creation => Cc,
        cache_read => Cr
    };
stream_usage(_Format, _Body) ->
    usage_map(0, 0).

-doc """
Usage to charge for a stream cut short by the client. Counters the stream has
already reported are used as-is. An unreported output count is charged as the
request's `max_tokens` or `max_completion_tokens` (the larger when both are
set), else as the relayed bytes divided by four or `default_max_output_tokens`,
whichever is larger; an unreported input count as the request body's bytes divided
by four. Both fallbacks overestimate on purpose: disconnecting must never be
cheaper than finishing.
""".
-spec partial_usage(binary(), map(), binary()) -> sekisho_ledger:usage().
partial_usage(Format, Body, Acc) ->
    Usage = stream_usage(Format, Acc),
    {InSeen, OutSeen} = seen(Format, sse_objects(Acc)),
    Usage#{
        input := pick(InSeen, maps:get(input, Usage), body_estimate(Body)),
        output := pick(OutSeen, maps:get(output, Usage), max_output(Body, Acc))
    }.

seen(~"anthropic", Objects) ->
    {lists:any(fun start_usage/1, Objects), lists:any(fun output_usage/1, Objects)};
seen(_Format, Objects) ->
    Seen = lists:any(fun usage_chunk/1, Objects),
    {Seen, Seen}.

start_usage(#{~"message" := #{~"usage" := #{~"input_tokens" := _}}}) -> true;
start_usage(_) -> false.

output_usage(#{~"usage" := #{~"output_tokens" := _}}) -> true;
output_usage(_) -> false.

usage_chunk(#{~"usage" := #{~"prompt_tokens" := _, ~"completion_tokens" := _}}) -> true;
usage_chunk(_) -> false.

pick(true, Seen, _Fallback) -> Seen;
pick(false, _Seen, Fallback) -> Fallback.

body_estimate(Body) ->
    iolist_size(json:encode(Body)) div 4.

max_output(Body, Acc) ->
    case output_caps(Body) of
        [] -> max(byte_size(Acc) div 4, default_max_output());
        Caps -> lists:max(Caps)
    end.

sse_objects(Body) ->
    [decode_data(L) || L <- binary:split(Body, ~"\n", [global]), is_data_line(L)].

is_data_line(<<"data:", _/binary>>) -> true;
is_data_line(_) -> false.

decode_data(<<"data:", Rest/binary>>) ->
    try
        json:decode(string:trim(Rest))
    catch
        _:_ -> #{}
    end.

last_with_usage([], Acc) -> Acc;
last_with_usage([#{~"usage" := U} = Obj | Rest], _Acc) when is_map(U) -> last_with_usage(Rest, Obj);
last_with_usage([_ | Rest], Acc) -> last_with_usage(Rest, Acc).

anthropic_input([#{~"message" := #{~"usage" := #{~"input_tokens" := N} = U}} | _]) ->
    {N, maps:get(~"cache_creation_input_tokens", U, 0), maps:get(~"cache_read_input_tokens", U, 0)};
anthropic_input([_ | Rest]) ->
    anthropic_input(Rest);
anthropic_input([]) ->
    {0, 0, 0}.

anthropic_output([#{~"usage" := #{~"output_tokens" := M}} | Rest], _Acc) ->
    anthropic_output(Rest, M);
anthropic_output([_ | Rest], Acc) ->
    anthropic_output(Rest, Acc);
anthropic_output([], Acc) ->
    Acc.

%% --- helpers ---

http_headers(AuthHeaders) ->
    [{binary_to_list(K), binary_to_list(V)} || {K, V} <- AuthHeaders].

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
