-module(sekisho_stub_upstream).
-behaviour(cowboy_handler).

-export([init/2]).

init(Req0, State) ->
    {ok, Body, Req1} = cowboy_req:read_body(Req0),
    Path = cowboy_req:path(Req1),
    Req =
        case is_stream(Body) of
            true -> stream_sse(Path, slow_key(Body), Req1);
            false -> json_reply(Path, Body, Req1)
        end,
    {ok, Req, State}.

is_stream(Body) ->
    try json:decode(Body) of
        #{~"stream" := true} -> true;
        _ -> false
    catch
        _:_ -> false
    end.

json_reply(~"/v1/messages", Body, Req) ->
    case transient_fail(Body) of
        true ->
            cowboy_req:reply(503, json_ct(), ~"{\"error\":\"overloaded\"}", Req);
        false ->
            Resp =
                case wants_cache(Body) of
                    true ->
                        ~"{\"id\":\"msg_1\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"}],\"usage\":{\"input_tokens\":11,\"output_tokens\":7,\"cache_creation_input_tokens\":30,\"cache_read_input_tokens\":120}}";
                    false ->
                        ~"{\"id\":\"msg_1\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"}],\"usage\":{\"input_tokens\":11,\"output_tokens\":7}}"
                end,
            cowboy_req:reply(200, json_ct(), Resp, Req)
    end;
json_reply(~"/chat/completions", _Body, Req) ->
    Resp =
        ~"{\"id\":\"chatcmpl_1\",\"choices\":[],\"usage\":{\"prompt_tokens\":13,\"completion_tokens\":5}}",
    cowboy_req:reply(200, json_ct(), Resp, Req);
json_reply(~"/embeddings", _Body, Req) ->
    Resp =
        ~"{\"object\":\"list\",\"data\":[{\"object\":\"embedding\",\"index\":0,\"embedding\":[0.1,0.2,0.3]}],\"usage\":{\"prompt_tokens\":9,\"total_tokens\":9}}",
    cowboy_req:reply(200, json_ct(), Resp, Req);
json_reply(_Path, _Body, Req) ->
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

stream_sse(Path, SlowKey, Req0) ->
    Req = cowboy_req:stream_reply(200, #{~"content-type" => ~"text/event-stream"}, Req0),
    %% two chunks, to exercise the gateway's chunk relay loop
    {Head, Tail} = sse(Path),
    ok = cowboy_req:stream_body(Head, nofin, Req),
    hold(SlowKey, Req),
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
