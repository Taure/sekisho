-module(sekisho_stream_handler).
-moduledoc """
The two chat lanes, `POST /anthropic/v1/messages` and
`POST /openai/v1/chat/completions`, served by a plain Cowboy handler.

Either may stream, and a streamed response must not pass back through Nova:
Nova replies once a controller returns, or once it catches one that exits, and
a reply after the stream has finished crashes the connection. The handler is
reached as the first middleware on the listener (`middleware_handlers` in
`cowboy_configuration`), which stops the chain once it has answered. See
ADR 0012.
""".
-behaviour(cowboy_middleware).
-behaviour(cowboy_handler).

-include_lib("kernel/include/logger.hrl").

-export([execute/2, init/2]).

-spec execute(cowboy_req:req(), cowboy_middleware:env()) ->
    {ok, cowboy_req:req(), cowboy_middleware:env()} | {stop, cowboy_req:req()}.
execute(Req0, Env) ->
    case lane(cowboy_req:method(Req0), cowboy_req:path(Req0)) of
        none ->
            {ok, Req0, Env};
        Lane ->
            {ok, Req, Lane} = init(Req0, Lane),
            {stop, Req}
    end.

-spec init(cowboy_req:req(), anthropic | openai) -> {ok, cowboy_req:req(), anthropic | openai}.
init(Req0, Lane) ->
    try serve(Lane, Req0) of
        Req -> {ok, Req, Lane}
    catch
        Class:Reason ->
            ?LOG_ERROR(#{event => gateway_crashed, lane => Lane, class => Class, reason => Reason}),
            Body = iolist_to_binary(json:encode(#{error => ~"internal error"})),
            {ok, cowboy_req:reply(500, #{~"content-type" => ~"application/json"}, Body, Req0), Lane}
    end.

serve(Lane, Req0) ->
    case sekisho_gateway:forward(Lane, chat, Req0) of
        {stream, Code, Headers, Spec} -> sekisho_gateway:stream(Code, Headers, Spec, Req0);
        {status, Code, Headers, Body} -> cowboy_req:reply(Code, Headers, Body, Req0)
    end.

lane(~"POST", ~"/anthropic/v1/messages") -> anthropic;
lane(~"POST", ~"/openai/v1/chat/completions") -> openai;
lane(_Method, _Path) -> none.
