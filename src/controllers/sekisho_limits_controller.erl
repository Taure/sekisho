-module(sekisho_limits_controller).
-moduledoc "`GET /v1/limits`: what remains of the calling key's own spend limits (ADR 0018).".

-export([show/1]).

show(Req) ->
    sekisho_gateway:limits(Req).
