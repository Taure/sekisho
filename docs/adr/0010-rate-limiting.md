# 10. Per-key RPM/TPM rate limiting

Date: 2026-06-01

## Status

Accepted (v0.1). Adds an enforcement layer alongside the lifetime budget from
[ADR 0001](0001-gateway-security-model.md).

## Context

The only spend control was a **lifetime** token budget. A leaked virtual key
could be used as fast as the upstream allows and drain its entire budget in
seconds; a key with an `infinity` budget had no throughput ceiling at all. For a
control plane sold on its security posture, "a leaked key can exhaust the budget
instantly" is a real exposure - the lifetime budget bounds *total* spend but not
the *rate* of damage.

## Decision

Add optional **per-key, per-minute** caps, enforced before the upstream call,
independent of the lifetime budget:

- `rpm_limit` - requests per minute.
- `tpm_limit` - tokens per minute (input + output + cache-creation + cache-read).

Both are nullable columns on the keys table (`null` = unlimited) and can be set
at issue time (`issue/4` options; `rpm_limit`/`tpm_limit` in the issue endpoint
body).

Enforcement lives in `sekisho_ratelimit`, a supervised gen_server that owns a
public ETS table of fixed one-minute-window counters (`SystemSeconds div 60`).
The hot path uses atomic `ets:update_counter` and never calls the gen_server,
which only owns the table and periodically prunes expired buckets. This keeps the
limiter on the request's own process with no added serialisation point.

- **RPM** is counted-and-checked atomically on entry; the request over the limit
  gets `429`.
- **TPM** is *pre-checked* against tokens already spent in the current window
  (the exact token count of a request is only known after the response), and the
  spent tokens are added after accounting. So a key is admitted while under the
  cap and blocked once the window's spend reaches it - bounding rate without ever
  needing the response size up front.

A throttled request returns `429` with a generic `rate limit exceeded` body and a
`rate_limited` audit entry (no token, no body). Limits are in-process state, so
this is a **single-node** control consistent with sekisho's single-deployable-
service model; it is a throughput guardrail, not a distributed quota.

## Consequences

**Positive.**

- A leaked or runaway key is bounded to `rpm_limit` requests and `tpm_limit`
  tokens per minute, shrinking the blast radius from "whole budget" to "one
  minute's worth".
- The limiter adds no gen_server round-trip on the hot path and no new dependency
  (ETS + a gen_server table owner).

**Negative.**

- A persistence change (two new columns) and a new runtime component - hence this
  ADR.
- Counters are per-node and reset on restart; this is a guardrail, not a
  cluster-wide quota. A multi-node deployment would need a shared store (out of
  scope; sekisho is single-node by design).
- Fixed (not sliding) windows allow a short burst across a window boundary; the
  conservative, low-overhead choice. A sliding window can supersede it later.
