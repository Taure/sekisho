# 17. A text-only chat request can be held by its size

Date: 2026-12-17

## Status

Proposed. Amends ADR 0015's worst case for chat requests.

## Context

ADR 0015 holds every request at its model's whole context window as input,
because the input a request costs cannot be known from its size: an image, a
document fetched by URL, a short base64 image or text of one-character tokens
can cost far more than its bytes / 4.

That hold is expensive with long-context models. With a 327,680-token window
at EUR 3 per million, every call holds about EUR 1.14, even when a typical call
sends about 30,000 tokens. The last EUR 1.14 of every run
limit can never be used, and a call that times out is charged the whole hold.

Images, documents and files still pass the spend checks, and so do thinking
blocks. Plain text is different: a text token is never shorter than one byte,
because byte-level BPE tokens cover at least one byte and a tokenizer with byte
fallback spends at most one token per byte. What the provider adds around the
text, its chat template and tool preamble, is outside the request's bytes, and
a template can multiply it: one that renders tool schemas with indentation
grows a deeply nested schema quadratically, one that re-serialises JSON with
ASCII escapes grows non-ASCII text, and a normalising tokenizer can lengthen
some characters.

## Decision

- **Opt-in per model.** A price entry may set `request_sized_hold => true`. The
  operator sets it only after checking the model's chat template and tokenizer
  against the provider's token counts. Without it, a request holds the whole
  window, as before.
- **Only for a text-only chat request.** Every message's content is text, tool
  calls or tool results of those (as is the system prompt), no message carries a
  stored-audio reference, and its tools, response format and Anthropic tool-call
  inputs nest at most 32 levels. The cap bounds how far an indenting template
  can grow them (about 64 spaces a line at depth 32); it does not remove the
  growth, which the margin and the operator's check must cover. OpenAI
  tool-call arguments are a JSON string that some servers parse and re-render,
  so the operator's check covers how the template renders them. Images, documents, files and thinking blocks (billed on an opaque
  signature) fall back to the window hold.
- **The input part is then the encoded body's bytes plus 4,096 tokens**, capped
  at the context window. The margin covers the chat template and a tool
  preamble. The rate stays the dearest of input, cache write and cache read, and
  the output part is unchanged (output cap times `n`).
- **Embeddings keep one window per input item**, as in ADR 0015.
- **The upstream timeout is configurable**, as `upstream_timeout_ms` (default
  120,000, at most 4,294,967,295; an invalid value is logged and the default
  used once and logged at boot). It bounds a whole non-streaming call, and for a
  stream both its total duration (the HTTP client's request timer runs until
  the stream ends) and the quiet time between events. A deployment that raises
  it keeps Cowboy's `idle_timeout` above it, with `reset_idle_timeout_on_send`,
  so a long stream is not cut off by Cowboy. The shipped config now sets both.

## Consequences

- On an opted-in model, a small text request holds a small amount, so a run
  limit can be spent almost to the end, and a failed call is charged in
  proportion to its size.
- The guarantee of ADR 0015, that a limit is never exceeded by the input a
  request sends, now also rests on the operator's check of an opted-in model's
  template and tokenizer. A request whose outcome is unknown is charged at least
  its hold, so a wrong opt-in undercharges repeatably, not once.
- A content type that becomes text-like later must be added to the text-only
  check deliberately; anything unknown falls back to the window.
