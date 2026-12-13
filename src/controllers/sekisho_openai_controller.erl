-module(sekisho_openai_controller).
-moduledoc """
OpenAI-format embeddings lane: `POST /openai/v1/embeddings`. Chat completions
are served by `sekisho_stream_handler`.
""".

-export([embeddings/1]).

embeddings(Req) ->
    sekisho_gateway:forward(openai, embeddings, Req).
