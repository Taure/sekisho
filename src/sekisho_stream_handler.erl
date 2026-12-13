-module(sekisho_stream_handler).
-moduledoc """
The two chat lanes, `POST /anthropic/v1/messages` and
`POST /openai/v1/chat/completions`, served by a Cowboy middleware.

Either may stream, and a streamed response must not pass back through Nova:
Nova replies once a controller returns, or once it catches one that exits, and
a reply after the stream has finished crashes the connection. The middleware
runs first on the listener (`middleware_handlers` in `cowboy_configuration`)
and stops the chain once it has answered. Any other method on the two paths
gets a 405. See ADR 0012.
""".
-behaviour(cowboy_middleware).

-include_lib("kernel/include/logger.hrl").

-export([execute/2]).

-spec execute(cowboy_req:req(), cowboy_middleware:env()) ->
    {ok, cowboy_req:req(), cowboy_middleware:env()} | {stop, cowboy_req:req()}.
execute(Req, Env) ->
    case {lane(cowboy_req:path(Req)), cowboy_req:method(Req)} of
        {none, _} ->
            {ok, Req, Env};
        {Lane, ~"POST"} ->
            {stop, handle(Lane, Req)};
        {_Lane, _Method} ->
            {stop, cowboy_req:reply(405, #{~"allow" => ~"POST"}, Req)}
    end.

handle(Lane, Req) ->
    try
        serve(Lane, Req)
    catch
        exit:shutdown ->
            exit(shutdown);
        exit:{shutdown, _} = Why ->
            exit(Why);
        Class:Reason ->
            ?LOG_ERROR(#{
                event => gateway_crashed,
                lane => Lane,
                class => Class,
                reason => sekisho_gateway:reason_tag(Reason)
            }),
            crashed(sekisho_gateway:streamed(), Req)
    end.

crashed(true, Req) ->
    Req;
crashed(false, Req) ->
    Body = iolist_to_binary(json:encode(#{error => ~"internal error"})),
    cowboy_req:reply(500, #{~"content-type" => ~"application/json"}, Body, Req).

serve(Lane, Req) ->
    case sekisho_gateway:forward(Lane, chat, Req) of
        {stream, Code, Headers, Spec} -> sekisho_gateway:stream(Code, Headers, Spec, Req);
        {status, Code, Headers, Body} -> cowboy_req:reply(Code, Headers, Body, Req)
    end.

lane(~"/anthropic/v1/messages") -> anthropic;
lane(~"/openai/v1/chat/completions") -> openai;
lane(_Path) -> none.
