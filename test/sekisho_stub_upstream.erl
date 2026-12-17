-module(sekisho_stub_upstream).
-behaviour(cowboy_handler).

-export([init/2]).

init(Req0, State) ->
    {ok, Body, Req1} = read_all(Req0, <<>>),
    Path = cowboy_req:path(Req1),
    record(Body),
    Req =
        case {is_stream(Body), flood(Body), field(~"sekisho_test_logprobs", Body)} of
            {true, true, _} -> stream_flood(Req1);
            {true, false, N} when is_integer(N) -> stream_logprobs(N, Req1);
            {true, false, _} -> stream_sse(Path, Body, Req1);
            {false, _, _} -> json_reply(Path, Body, Req1)
        end,
    {ok, Req, State}.

read_all(Req0, Acc) ->
    case cowboy_req:read_body(Req0) of
        {ok, Data, Req} when is_binary(Data) -> {ok, <<Acc/binary, Data/binary>>, Req};
        {more, Data, Req} when is_binary(Data) -> read_all(Req, <<Acc/binary, Data/binary>>)
    end.

%% Keeps the body the gateway sent under the request's record key, so a test
%% can check what reached the upstream.
record(Body) ->
    try json:decode(Body) of
        #{~"sekisho_test_record_key" := Key} = Sent ->
            ets:insert(sekisho_stub_state, {{sent, Key}, Sent});
        _ ->
            ok
    catch
        _:_ -> ok
    end.

flood(Body) ->
    try json:decode(Body) of
        #{~"sekisho_test_flood" := true} -> true;
        _ -> false
    catch
        _:_ -> false
    end.

%% 16 MiB of output with no usage chunk, more than the gateway can hand to a
%% client that does not read.
stream_flood(Req0) ->
    Req = cowboy_req:stream_reply(200, #{~"content-type" => ~"text/event-stream"}, Req0),
    Text = binary:copy(~"x", 65_000),
    Chunk = <<"data: {\"choices\":[{\"delta\":{\"content\":\"", Text/binary, "\"}}]}\n\n">>,
    _ = [ok = cowboy_req:stream_body(Chunk, nofin, Req) || _ <- lists:seq(1, 256)],
    ok = cowboy_req:stream_body(~"data: [DONE]\n\n", fin, Req),
    Req.

field(Name, Body) ->
    try json:decode(Body) of
        #{Name := Value} -> Value;
        _ -> undefined
    catch
        _:_ -> undefined
    end.

%% An OpenAI stream with `logprobs` and `top_logprobs: 20`: every chunk carries
%% twenty alternatives and `"usage":null`, then one usage chunk.
stream_logprobs(N, Req0) ->
    Req = cowboy_req:stream_reply(200, #{~"content-type" => ~"text/event-stream"}, Req0),
    Alt = ~"{\"token\":\"tok\",\"logprob\":-1.2345678,\"bytes\":[116,111,107]}",
    Top = <<(binary:copy(<<Alt/binary, ",">>, 19))/binary, Alt/binary>>,
    Chunk = <<
        "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"tok\"},\"logprobs\":{\"content\":[",
        "{\"token\":\"tok\",\"logprob\":-0.5,\"bytes\":[116,111,107],\"top_logprobs\":[",
        Top/binary,
        "]}]}}],\"usage\":null}\n\n"
    >>,
    _ = [ok = cowboy_req:stream_body(Chunk, nofin, Req) || _ <- lists:seq(1, N)],
    Usage = iolist_to_binary([
        ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":13,\"completion_tokens\":",
        integer_to_binary(N),
        ~"}}\n\ndata: [DONE]\n\n"
    ]),
    ok = cowboy_req:stream_body(Usage, fin, Req),
    Req.

is_stream(Body) ->
    try json:decode(Body) of
        #{~"stream" := true} -> true;
        _ -> false
    catch
        _:_ -> false
    end.

json_reply(Path, Body, Req) ->
    timer:sleep(delay(Body)),
    Garbage =
        field(~"sekisho_test_garbage", Body) =:= true orelse
            field(~"model", Body) =:= ~"garbage-claude",
    case {Garbage, field(~"sekisho_test_embeddings", Body)} of
        {true, _} -> cowboy_req:reply(200, json_ct(), ~"<html>not json</html>", Req);
        {_, [Rows, Dims]} -> cowboy_req:reply(200, json_ct(), embeddings(Rows, Dims), Req);
        _ -> reply(Path, Body, Req)
    end.

embeddings(Rows, Dims) ->
    Row = <<"[", (binary:copy(~"0.0123456789,", Dims - 1))/binary, "0.0123456789]">>,
    Item = <<"{\"object\":\"embedding\",\"index\":0,\"embedding\":", Row/binary, "}">>,
    Data = <<(binary:copy(<<Item/binary, ",">>, Rows - 1))/binary, Item/binary>>,
    <<"{\"object\":\"list\",\"data\":[", Data/binary,
        "],\"usage\":{\"prompt_tokens\":9,\"total_tokens\":9}}">>.

delay(Body) ->
    try json:decode(Body) of
        #{~"sekisho_test_delay_ms" := Ms} when is_integer(Ms) -> Ms;
        #{~"model" := <<"slow-", _/binary>>} -> 500;
        _ -> 0
    catch
        _:_ -> 0
    end.

reply(~"/v1/messages", Body, Req) ->
    case {gateway_timeout(Body), transient_fail(Body)} of
        {true, _} ->
            cowboy_req:reply(504, json_ct(), ~"{\"error\":\"gateway timeout\"}", Req);
        {false, true} ->
            cowboy_req:reply(503, json_ct(), ~"{\"error\":\"overloaded\"}", Req);
        {false, false} ->
            Resp =
                case wants_cache(Body) of
                    true ->
                        ~"{\"id\":\"msg_1\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"}],\"usage\":{\"input_tokens\":11,\"output_tokens\":7,\"cache_creation_input_tokens\":30,\"cache_read_input_tokens\":120}}";
                    false ->
                        ~"{\"id\":\"msg_1\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"}],\"usage\":{\"input_tokens\":11,\"output_tokens\":7}}"
                end,
            cowboy_req:reply(200, json_ct(), Resp, Req)
    end;
reply(~"/chat/completions", _Body, Req) ->
    Resp =
        ~"{\"id\":\"chatcmpl_1\",\"choices\":[],\"usage\":{\"prompt_tokens\":13,\"completion_tokens\":5}}",
    cowboy_req:reply(200, json_ct(), Resp, Req);
reply(~"/embeddings", _Body, Req) ->
    Resp =
        ~"{\"object\":\"list\",\"data\":[{\"object\":\"embedding\",\"index\":0,\"embedding\":[0.1,0.2,0.3]}],\"usage\":{\"prompt_tokens\":9,\"total_tokens\":9}}",
    cowboy_req:reply(200, json_ct(), Resp, Req);
reply(~"/token", _Body, Req) ->
    _ = ets:update_counter(sekisho_stub_state, token_requests, 1, {token_requests, 0}),
    cowboy_req:reply(200, json_ct(), ~"{\"access_token\":\"ya29.stub\",\"expires_in\":3600}", Req);
reply(<<"/publishers/anthropic/models/", _/binary>> = Path, _Body, Req) ->
    _ = ets:update_counter(sekisho_stub_state, {vertex, Path}, 1, {{vertex, Path}, 0}),
    Resp =
        ~"{\"id\":\"msg_1\",\"content\":[],\"usage\":{\"input_tokens\":11,\"output_tokens\":7}}",
    cowboy_req:reply(200, json_ct(), Resp, Req);
reply(_Path, _Body, Req) ->
    cowboy_req:reply(200, json_ct(), ~"{}", Req).

slow_key(Body) ->
    try json:decode(Body) of
        #{~"sekisho_test_slow_key" := Key} -> Key;
        _ -> undefined
    catch
        _:_ -> undefined
    end.

wants_cache(Body) ->
    try json:decode(Body) of
        #{~"sekisho_test_cache" := true} -> true;
        _ -> false
    catch
        _:_ -> false
    end.

%% Fail with 503 for the first N requests carrying the same fail-key, then
%% succeed - exercising the gateway's bounded retry. State lives in a named ETS
%% table created lazily on first use.
transient_fail(Body) ->
    try json:decode(Body) of
        #{~"sekisho_test_fail_times" := N, ~"sekisho_test_fail_key" := KeyBin} when is_integer(N) ->
            Key = {fail, KeyBin},
            Seen = ets:update_counter(sekisho_stub_state, Key, 1, {Key, 0}),
            Seen =< N;
        _ ->
            false
    catch
        _:_ -> false
    end.

stream_sse(Path, Body, Req0) ->
    Req = cowboy_req:stream_reply(200, #{~"content-type" => ~"text/event-stream"}, Req0),
    %% two chunks, to exercise the gateway's chunk relay loop
    {Head, Tail} = sse(Path),
    ok = cowboy_req:stream_body(start(Head, Body), nofin, Req),
    bad_start(Body, Req),
    hold(slow_key(Body), Req),
    ok = cowboy_req:stream_body(Tail, fin, Req),
    Req.

%% A slow stream keeps sending pings, as a provider still generating would, and
%% records when the gateway closes the upstream connection. The pings also
%% matter because httpc holds back a chunk that arrives in the same packet as
%% the headers until the next packet.
hold(undefined, _Req) ->
    ok;
hold(Key, Req) ->
    _ = process_flag(trap_exit, true),
    ping(Key, Req, 100).

ping(_Key, _Req, 0) ->
    ok;
ping(Key, Req, N) ->
    receive
        {'EXIT', _, Why} ->
            ets:insert(sekisho_stub_state, {{closed, Key}, true}),
            exit(Why)
    after 100 ->
        ok = cowboy_req:stream_body(~"event: ping\ndata: {\"type\":\"ping\"}\n\n", nofin, Req),
        ping(Key, Req, N - 1)
    end.

%% `sekisho_test_cache` adds prompt-cache counters to `message_start`.
start(Head, Body) ->
    Cached =
        case wants_cache(Body) of
            true ->
                binary:replace(
                    Head,
                    ~"\"input_tokens\":11,",
                    ~"\"input_tokens\":11,\"cache_creation_input_tokens\":30,\"cache_read_input_tokens\":120,"
                );
            false ->
                Head
        end,
    Cached.

%% A second start whose count is not a count, in its own chunk after the first
%% has been relayed: it clears the input the gateway has seen.
bad_start(Body, Req) ->
    case binary:match(Body, ~"sekisho_test_bad_start") of
        nomatch ->
            ok;
        _ ->
            %% httpc holds a chunk that came with the headers until the next
            %% packet: the ping releases the first start on its own.
            ok = cowboy_req:stream_body(~"event: ping\ndata: {\"type\":\"ping\"}\n\n", nofin, Req),
            timer:sleep(300),
            cowboy_req:stream_body(
                ~"event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":\"x\"}}}\n\n",
                nofin,
                Req
            )
    end.

sse(~"/v1/messages") ->
    {
        ~"event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":11,\"output_tokens\":1}}}\n\n",
        ~"event: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":7}}\n\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
    };
sse(_OpenAI) ->
    {
        ~"data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\n",
        ~"data: {\"choices\":[],\"usage\":{\"prompt_tokens\":13,\"completion_tokens\":5}}\n\ndata: [DONE]\n\n"
    }.

json_ct() -> #{~"content-type" => ~"application/json"}.

gateway_timeout(Body) ->
    try json:decode(Body) of
        #{~"model" := ~"timeout-claude"} -> true;
        _ -> false
    catch
        _:_ -> false
    end.
