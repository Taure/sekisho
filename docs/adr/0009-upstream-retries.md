# 9. Bounded upstream retries with backoff

Date: 2026-06-01

## Status

Accepted (v0.1). Refines the forward path from
[ADR 0001](0001-gateway-security-model.md). Amended by
[ADR 0015](0015-spend-limits.md): only a request that never connected is
retried, along with `429`, `500`, `503` and `529`; other transport errors and
other `5xx` are charged and not retried, and requests carry `connection: close`.

## Context

A single transient upstream failure (a `429 Too Many Requests`, a `500`/`503`
from the provider, or a dropped TCP/TLS connection) was surfaced straight to the
client as a `502`/the upstream status. Providers return these routinely under
load, and the conventional, safe response is a short bounded retry with backoff -
without it, the gateway is less reliable than calling the provider directly.

## Decision

Retry the **non-streaming** forward on retryable outcomes, bounded, with
exponential backoff and jitter, using only OTP (`httpc`, `timer`, `rand`) - no
new dependency.

- **Retryable** means a transport `{error, _}`, HTTP `429`, or any `5xx`. A `2xx`
  or any other `4xx` is returned immediately (a `4xx` is the client's problem; a
  retry would not help and could leak rate-limit budget).
- Bounded by `max_attempts` (default 3). Backoff is
  `min(max_delay_ms, base_delay_ms * 2^(attempt-1)) + jitter`, configured via
  `{sekisho, [{retry, #{max_attempts, base_delay_ms, max_delay_ms}}]}`.
- The retried request is a **byte-identical re-send** of the same buffered
  request. Usage is accounted only on the final `200`, so a retry can never
  double-charge a budget or write a duplicate ledger row.
- **Streaming is never retried.** Once the streaming handler has begun relaying
  chunks to the client a retry would corrupt the stream; the non-2xx-before-
  stream case (ADR 0004) is passed through as today.

No request or response body is logged on retry - only the event and the upstream
status, preserving the security posture.

## Consequences

**Positive.**

- Transient provider blips are absorbed transparently; the client sees a success
  that would otherwise have been a spurious error.
- Bounded and jittered, so retries cannot become an amplification or thundering-
  herd against an already-struggling upstream.

**Negative.**

- A retried request adds latency (bounded by `max_attempts` and `max_delay_ms`).
- Retries apply to the buffered (non-streaming) path only; streaming requests get
  a single attempt by design.
- The retry budget is per-key-agnostic; the RPM/TPM limiter (ADR 0010) governs
  how often a key can drive retries.
