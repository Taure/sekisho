# 18. A key reads what remains of its own spend limits

Date: 2026-12-17

## Status

Proposed.

## Context

An agent with spend limits (ADR 0015) learns it has reached one only when a
request is refused. A long task started with little of its day left is cut off
partway, and what it spent buys nothing. The agent could wait for the next
window instead, but only the admin read API (ADR 0006) shows spend, and an
agent must not hold the admin token.

## Decision

- **`GET /v1/limits`**, authenticated by the virtual key like the chat lanes,
  returns the key's own limits: for each of `key`, `daily` and `run` that is
  set, `limit_micros`, `committed_micros` (spent, plus held by requests in
  flight) and `remaining_micros` (never below 0).
- **`run`** is measured for the `x-sekisho-run-id` header, validated as on the
  chat lanes. Without one it is the whole limit, as for a run not yet started.
- **The gateway-wide limit is left out.** What remains of it would tell a key
  holder what every other key has spent. A request refused by it still names
  it (`limit: global`).
- `daily` resets at 00:00 UTC, as in ADR 0015; `key` and `run` never reset.
- Reads have their own rate: the key's request rate, at most 60 a minute, and
  60 a minute for a key with no request rate, so a body-less read cannot be
  looped to hold the shared database pool. A key without limits gets an empty
  list. Like the other reads (ADR 0006) it writes no audit row, not even
  when refused at the rate limit.

## Consequences

- An agent can decide whether to start before it spends anything. The answer
  is advisory: other requests may spend in between, and admission still checks
  every limit under the lock.
- An agent cannot see the global limit coming; it learns of it from the
  refusal, as before.
