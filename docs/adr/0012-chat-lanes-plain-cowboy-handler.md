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
  nor `null`, a `stream` that is not a boolean, and an `n` that is not an
  integer from 1 to 128.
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
  The cap is what an abandoned stream is charged, so it must exist. A request
  for `n` choices can generate `n` times the cap, so every output estimate
  below is multiplied by `n`.
- The stream body is never kept. The request process holds a running usage
  state, updated from each chunk as it is relayed: the counters seen so far,
  the bytes relayed, and the unterminated last line. Only complete `data:`
  lines that mention `"usage"` are decoded (Anthropic `message_start` and
  `message_delta`, OpenAI chunks), and they are decoded with every array
  discarded and every float replaced by a marker that is not a count, so
  logprobs and content never become terms. A line longer
  than 1 MiB is skipped, not decoded. Before this, the whole body was
  accumulated and decoded at the end, and a long stream with `top_logprobs`
  decoded past the heap cap: the process was killed after releasing its guard
  and the finished stream was charged nothing.
- Every stream, finished or not, is charged the same way. Counters the stream
  reported are charged as-is; a counter that arrives malformed (not a
  non-negative integer, such as a float) counts as unreported, even when an
  earlier chunk reported it validly. An unreported output count is charged as the
  request's output cap (the larger of `max_tokens` and `max_completion_tokens`
  when both are set), else as the relayed bytes divided by four or
  `default_max_output_tokens`, whichever is larger, times `n`; an unreported
  input count as the request body's bytes divided by four. Both fallbacks
  overestimate on purpose, so disconnecting, or an upstream that omits its
  usage chunk, is never cheaper than a stream that reports it.
- If the client disconnects mid-stream, Cowboy shuts the request process down.
  The process traps exits from before it sends the upstream request: on the
  exit it cancels the upstream request, charges the usage so far, and exits
  with the same reason. Trapping before the request, not after, means a
  shutdown that arrives while the request is being sent is still seen.
- A client that stops reading and then closes leaves the request process
  blocked in `cowboy_req:stream_body/3`, waiting for an acknowledgement that
  never comes; it never sees the exit and Cowboy kills it after
  `shutdown_timeout`. A guard process, spawned unlinked once the upstream
  request is sent, monitors it, and is the only writer of the stream's usage.
  The request process never writes: it sends `{self(), usage, Usage}` to the
  guard and waits (up to 30 s) for the guard to finish, so usage is still
  durable before `fin`. If the guard gets the request process's `'DOWN'`
  first, it cancels the upstream request and charges an estimate computed
  before the stream began: the request body's bytes divided by four as input
  and the output cap times `n` as output. Input counters the stream has
  already reported (Anthropic `message_start`) replace the estimated input:
  the request process sends them to the guard whenever they change, before
  relaying the chunk, so a killed stream is charged the provider's input count
  as a settled one is (sekisho#41). Under a spend limit the charge is still
  floored at the hold. Messages between two processes
  arrive in order, so usage sent just before a kill is seen before the
  `'DOWN'`. There is no window in which a stream is charged twice or not at
  all. An upstream error status before the stream starts releases the guard
  without a charge. The guard holds the key row, the model, that estimate and
  the reported input counters, never the request body or the upstream
  credential.
- The guard does not receive the upstream chunks themselves, only the input
  counters when they change (httpc `{stream, Pid}`
  pointed at the guard, which would forward them). That would let it charge the
  output actually generated rather than the cap, but it adds a hop to every
  chunk and a second process whose crash ends the stream. The cap is an upper
  bound on what finishing would have cost, which is the property needed.
- A non-streamed request runs the upstream call and its accounting in a worker
  started with `spawn_monitor`, unlinked, with the same heap cap. A client that
  disconnects kills the request process but not the worker, so a 200 from the
  upstream is still charged. The request process waits for the worker's result,
  and answers 502 if the worker dies.
- The worker reads usage from a 200 without decoding the response: a usage-only
  decode (OTP `json:decode/3` with an array decoder that discards and a float
  decoder that leaves a marker that is not a count) runs
  in its own process under the same heap cap. A 2048 x 1536 embeddings response
  decoded whole passes the cap, which killed the worker: the client got a 502
  and nothing was charged. The response is relayed to the client as the raw
  binary either way. A 200 whose usage cannot be read (not JSON, over the cap
  even without its arrays, no usage counters, or a counter, including an
  Anthropic cache counter, that is not a non-negative integer) is charged the estimate (the
  request body's bytes divided by four, plus the output cap times `n` for chat;
  embeddings have no output) and written to the audit log as
  `usage_estimated`.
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
- A finished stream or a 200 that reports no usage is charged the estimate, not
  zero. An upstream that never reports usage is overcharged for every request.
- A usage line over 1 MiB is skipped, so its counters fall back to the
  estimate. No provider sends one.
