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
by `sekisho_stream_handler`, a Cowboy middleware. Any other method on those two
paths gets a 405 with `allow: POST`.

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
- A crash is caught in the handler and logged with its class and a reason tag
  (the reason itself if it is an atom, the leading atom of a tagged tuple, else
  `other`), never the raw reason or stack: either can carry the request, its
  key, or request bytes. A crash before the response starts is answered with a
  500; once `stream_reply` has gone out (a per-request `streamed` flag), nothing
  more is sent.
- The key is authenticated before the body is read, so an unauthenticated
  request gets a 401 without being buffered. The body is then read in chunks of
  at most 1 MiB, refused with a 413 above `max_body_bytes` (default 32 MiB, also
  checked against `content-length` up front), 408 when the client stalls. The
  embeddings lane goes through the same `forward/3`. A `model` that is not a
  string or is longer than the ledger column (255 bytes) is refused with a 400.
- If the client disconnects mid-stream, Cowboy shuts the request process down.
  The process traps exits while it streams: on the exit it cancels the upstream
  request, accounts the partial usage, and exits with the same reason. Counters
  the stream already reported are charged as-is. An unreported output count is
  charged as the request's `max_tokens` (or `max_completion_tokens`), else as
  the relayed bytes divided by four; an unreported input count as the request
  body's bytes divided by four. Both fallbacks overestimate on purpose, so
  disconnecting is never cheaper than finishing.
- Accounting adds the tokens to the rate-limit window first (ETS, cannot fail
  on the database), then records the ledger row. A ledger failure is logged
  and written to the audit log as `accounting_failed` with the token counts, so
  usage that missed the ledger is still visible.
- The return-handler, its registration and the two Nova routes are removed.
  Embeddings stay a Nova controller; they never stream.

Once sekisho runs on a Nova that routes `protocol => cowboy`, the two routes can
move into `sekisho_router` (with an `init/2` added back) and the middleware
entry can go.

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
- A process killed while blocked in `cowboy_req:stream_body/3` (a client that
  stops reading, then closes) gets no exit message before Cowboy's
  `shutdown_timeout` kills it, so that stream is not accounted.
- httpc holds back a response chunk that arrives in the same packet as the
  upstream's headers until the next packet arrives.
