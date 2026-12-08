# 12. Chat lanes served by a plain Cowboy handler

Date: 2026-12-08

## Status

Proposed. Supersedes [ADR 0002](0002-true-sse-streaming.md) on how a stream is
served; the streaming behaviour itself (stream-vs-error decided before
`stream_reply`, usage accounted before `fin`) is unchanged.

## Context

ADR 0002 streamed from a Nova return-handler that ended the request process with
`exit(normal)` so Nova's `render_response` would not reply a second time. Nova
runs the controller and its return-handler inside a `try`, so the exit is caught.
Nova then logs "Controller crashed" and calls `cowboy_req:reply(500, Req)` on the
original request after the stream has already finished. `cowboy_http` crashes on
the late response with `function_clause`, the connection dies (a keep-alive
client loses it), and the Ranch error report carries the request Nova stored,
including the `authorization` header: a live virtual key in the logs.

A streamed response cannot pass back through Nova's controller path in any form:
a normal return replies again, and an exit is caught and replied to.

## Decision

`POST /anthropic/v1/messages` and `POST /openai/v1/chat/completions` are served
by `sekisho_stream_handler`, a plain Cowboy handler (`init/2`).

- The Nova version sekisho runs on cannot route a plain Cowboy handler over
  HTTP, so the handler is placed first in the listener's `middleware_handlers`
  (`cowboy_configuration` in `sys.config`). For those two method and path pairs
  it answers and returns `{stop, Req}`, ending the chain before `nova_router`.
  Every other request passes through to Nova unchanged.
- `sekisho_gateway:forward/3` still decides auth, budget, rate limit and the
  upstream. For a stream, `sekisho_gateway:stream/4` relays it and returns the
  finished `Req`; errors before the first chunk are answered with
  `cowboy_req:reply/4`. Nothing raises once `stream_reply` has been sent:
  accounting at the end of a stream is caught and logged.
- A crash before the response starts is caught in `init/2`, logged with its
  class and reason but no stack (whose arguments hold the request), and
  answered with a 500.
- The return-handler, its registration and the two Nova routes are removed.
  Embeddings stay a Nova controller; they never stream.

Once sekisho runs on a Nova that routes `protocol => cowboy`, the two routes can
move into `sekisho_router` and the middleware entry can go.

## Consequences

**Positive.**

- No reply after a stream: the keep-alive connection survives and no request
  (with its key) reaches a crash report.
- The streaming path returns normally, like any Cowboy handler.

**Negative.**

- The two lanes bypass Nova plugins and security. Both routes ran with
  `security => false` and no plugins, so nothing is lost today; a plugin added
  later will not see them.
- `sys.config` repeats Nova's default middleware list after the handler. A Nova
  that changes its defaults needs the list updated; a test pins it.
