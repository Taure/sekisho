-module(sekisho_stub_upstream).
-behaviour(cowboy_handler).

-export([init/2]).

init(Req0, State) ->
    {ok, Body, Req1} = cowboy_req:read_body(Req0),
    Path = cowboy_req:path(Req1),
    Req =
        case is_stream(Body) of
            true -> stream_sse(Path, Req1);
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
json_reply(~"/token", _Body, Req) ->
    _ = ets:update_counter(sekisho_stub_state, token_requests, 1, {token_requests, 0}),
    cowboy_req:reply(200, json_ct(), ~"{\"access_token\":\"ya29.stub\",\"expires_in\":3600}", Req);
json_reply(<<"/publishers/anthropic/models/", _/binary>> = Path, _Body, Req) ->
    _ = ets:update_counter(sekisho_stub_state, {vertex, Path}, 1, {{vertex, Path}, 0}),
    Resp =
        ~"{\"id\":\"msg_1\",\"content\":[],\"usage\":{\"input_tokens\":11,\"output_tokens\":7}}",
    cowboy_req:reply(200, json_ct(), Resp, Req);
json_reply(_Path, _Body, Req) ->
    cowboy_req:reply(200, json_ct(), ~"{}", Req).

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

stream_sse(Path, Req0) ->
    Req = cowboy_req:stream_reply(200, #{~"content-type" => ~"text/event-stream"}, Req0),
    %% two chunks, to exercise the gateway's chunk relay loop
    {Head, Tail} = sse(Path),
    ok = cowboy_req:stream_body(Head, nofin, Req),
    ok = cowboy_req:stream_body(Tail, fin, Req),
    Req.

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
