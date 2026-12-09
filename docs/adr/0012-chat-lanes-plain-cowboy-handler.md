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

- Nova 0.19 has `protocol => cowboy` routes, but its handler middleware
  runs the handler's `init/2` inside a `try` and, on an exit, replies 404 after
  the stream has finished: the same late-reply crash as above. So the handler
  is a middleware instead, placed first in the listener's `middleware_handlers`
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
  checked against `content-length` up front). The whole body must arrive within
  30 s (`body_timeout_ms`), counted across all chunks, so a client that stalls
  or trickles a byte at a time gets a 408 instead of holding the connection past
  the idle timeout. The embeddings lane goes through the same `forward/3`. A
  `model` that is not a string or is longer than the ledger column (255 bytes)
  is refused with a 400, and so is a `stream_options` that is neither an object
  nor `null`.
- The request process caps its own heap at 16 Mi words (128 MiB) before it
  reads the body (`max_heap_size` with `kill => true`). 32 MiB of dense JSON
  such as `[0,0,0,...]` decodes to about 2 GB of terms; the cap kills the
  process instead, Cowboy answers 500 and the memory is freed. A realistic body
  of the same size, a base64 image, decodes to one binary held off the heap and
  passes. The 32 MiB default stays: it matches the request size the Anthropic
  Messages API accepts, so a lower default would refuse requests the provider
  takes, and the heap cap, not the body limit, is what bounds memory.
- Every chat request reaches the upstream with an output cap. Anthropic
  requires `max_tokens`; on the OpenAI lane, when neither
  `max_completion_tokens` nor `max_tokens` is a positive integer, the gateway
  sets `max_completion_tokens` to `default_max_output_tokens` (default 4096).
  The cap is what an abandoned stream is charged, so it must exist.
- If the client disconnects mid-stream, Cowboy shuts the request process down.
  The process traps exits while it streams: on the exit it cancels the upstream
  request, accounts the partial usage, and exits with the same reason. Counters
  the stream already reported are charged as-is. An unreported output count is
  charged as the request's output cap (the larger of `max_tokens` and
  `max_completion_tokens` when both are set), else as the relayed bytes divided
  by four or `default_max_output_tokens`, whichever is larger; an unreported
  input count as the request body's bytes divided by four. Both fallbacks
  overestimate on purpose, so disconnecting is never cheaper than finishing.
- A client that stops reading and then closes leaves the request process
  blocked in `cowboy_req:stream_body/3`, waiting for an acknowledgement that
  never comes; it never sees the exit and Cowboy kills it after
  `shutdown_timeout`. A guard process, spawned unlinked when the stream starts,
  monitors it. If the request process dies before it has settled, the guard
  cancels the upstream request and charges an estimate computed before the
  stream began: the request body's bytes divided by four as input and the
  output cap as output. The guard holds the key row, the model and that
  estimate, never the request body or the upstream credential. A request
  process that settles releases the guard first and then writes, so a process
  killed mid-write is never charged twice; the cost is that one killed in that
  window is not charged at all.
- The guard does not receive the upstream chunks itself (httpc `{stream, Pid}`
  pointed at the guard, which would forward them). That would let it charge the
  output actually generated rather than the cap, but it adds a hop to every
  chunk and a second process whose crash ends the stream. The cap is an upper
  bound on what finishing would have cost, which is the property needed.
- A non-streamed request runs the upstream call and its accounting in a worker
  started with `spawn_monitor`, unlinked, with the same heap cap. A client that
  disconnects kills the request process but not the worker, so a 200 from the
  upstream is still charged. The request process waits for the worker's result,
  and answers 502 if the worker dies.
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
  that changes its defaults needs the list updated by hand. A test checks that
  both shipped configs carry the list, not that it still matches Nova's
  default. A custom `sys.config` that drops `middleware_handlers` sends the chat
  lanes to Nova, which no longer routes them: they answer 404.
- OpenAI-format chat requests without an output cap are now capped at
  `default_max_output_tokens`. A client that wants longer output sets
  `max_completion_tokens` itself. An upstream that ignores the field is still
  charged the cap when abandoned, which may be less than it generated.
- An abandoned stream is charged the cap, not what was generated, so it can be
  charged more than the same request would have cost had it finished early.
- httpc holds back a response chunk that arrives in the same packet as the
  upstream's headers until the next packet arrives.
