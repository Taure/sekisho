# 15. Spend limits in currency

Date: 2026-12-13

## Status

Proposed. Builds on [ADR 0008](0008-cost-in-currency.md) (cost per request)
and [ADR 0014](0014-run-ids.md) (run IDs). Amends
[ADR 0009](0009-upstream-retries.md) (which errors are retried).

## Context

The only spend control is a lifetime token budget per key (ADR 0001). Tokens
are a poor proxy for money: an output token can cost many times an input token,
and the rate differs per model. An operator who means "this agent may spend one
dollar a day" cannot say it. A token budget also never resets, so it cannot
express a daily allowance, and it cannot bound one run of an agent.

The ledger already records each request's cost in micros (ADR 0008), so the
gateway knows what has been spent.

## Decision

Four optional limits, in micros of the deployment's currency, checked before
the request is forwarded and before the provider credential is resolved:

| Limit | Where | Counts |
| --- | --- | --- |
| `cost_limit_micros` | key | everything the key has spent |
| `daily_cost_limit_micros` | key | what the key has spent since 00:00 UTC |
| `run_cost_limit_micros` | key | what the key has spent under the request's run ID |
| `spend_limit_micros` | app config | what every key together has spent |

- The key limits are nullable columns, set at issue time (`issue/4` options and
  the `POST /admin/keys` body). The global limit is
  `{sekisho, [{spend_limit_micros, N}]}`. Unset means no limit; a limit of `0`
  refuses every request. A global value that is set but is not a non-negative
  integer (a string or float from a templated config, a negative number) counts
  as `0` and is logged, so a typo stops spend instead of lifting the limit.
- **Worst case.** A request's worst case is the cost of its input estimated from
  its size (bytes / 4) plus its output cap (ADR 0012's output cap, so every chat
  request has one) times its `n`.
- **Reservation.** A request is admitted only if, for every limit that applies,
  what is spent, plus the worst case of every admitted request not yet charged,
  plus its own worst case, stays within the limit. Its worst case is then held
  in `sekisho_spend_reservations` until its real cost is written to the ledger,
  which deletes the reservation in the same transaction, or until it ends
  uncharged. The check and the insert run under one transaction-scoped advisory
  lock, so concurrent requests see each other's reservations and cannot together
  pass a limit. A reservation left by a crashed node expires after
  `spend_reservation_ttl_s` (default 900 s, longer than any request).
- **Requests that can be priced.** When any limit applies, a request is refused
  with `400` unless it can be priced in advance:
  - the model has its own price entry (`model not priced`). ADR 0008's `default`
    entry does not count: an unlisted model, or an alias of an expensive one,
    would be charged at the default rate;
  - `max_tokens` and `max_completion_tokens`, when present, are positive
    integers (`invalid output cap`);
  - no provider-side tools: every `tools[]` entry is a custom or function tool,
    and there is no `mcp_servers` or `container` (`server-side tools not
    allowed`). Web search, web fetch, MCP and code execution run at the provider,
    pull in input the estimate cannot see and carry per-use fees no price table
    holds.

  Keys without a limit keep ADR 0008's behaviour.
- **Errors may cost money.** A non-streaming request is retried only when it
  never connected (`failed_connect`); a timeout or a connection cut mid-response
  may have reached the provider, which bills what it generated, so it is not
  retried and is charged its estimate (as a stream cut short already is). This
  amends ADR 0009, which retried every transport error and charged none.
  Retryable statuses (429, 5xx) are unchanged.
- A refused request gets `429` with `{"error": "spend limit exceeded", "limit":
  "key" | "daily" | "run" | "global"}` and a `spend_limit_exceeded` audit entry
  naming the limit and the run. A daily refusal carries `retry-after` with the
  seconds to 00:00 UTC; the other limits do not reset, so they carry none.
  Requests refused as unpriceable are audited as `model_unpriced` or
  `spend_request_refused`.
- A key with a per-run limit requires `x-sekisho-run-id` (`400 run id
  required`): the limit cannot apply to a request without one.
- If the spend cannot be read or the reservation cannot be written (database
  error), the request is refused with `503`, never admitted.
- What a key has spent is kept in a new `spent_cost_micros` counter, bumped in the
  same transaction as the ledger row and `spent_tokens`. The migration fills it
  from the ledger, so spend from before this change counts. Daily and per-run
  spend are summed from the ledger, indexed on `(virtual_key_id, inserted_at)`
  and on `run_id`. Global spend is the sum of the counters.

## Consequences

- An operator can cap spend in money per key, per day, per run and in total, which
  is what budgets are usually set in, and concurrent requests cannot together run
  past a limit.
- Every request under a limit takes a global advisory lock for a few queries.
  That serialises admission across the gateway: fine at an agent's request rate,
  a bottleneck at thousands of requests per second.
- A limit is held at its worst case, so the last part of a budget is only usable
  by requests small enough to fit: a request with a 64 000-token output cap needs
  that much headroom even if it uses 100 tokens.
- The input estimate is approximate. A request whose real input costs more than
  its estimate can overshoot by the difference.
- A charged estimate after a timeout may be more or less than the provider
  bills; the ledger marks it with a `usage_estimated` audit entry.
- The run ID is chosen by the client (ADR 0014). A per-run limit bounds an honest
  client's runs; a key holder can start new run IDs and is then bounded by the
  key's daily and lifetime limits.
- The daily window is the UTC day, not a rolling 24 hours.
- Unpriced models, `default`-priced models and provider-side tools are refused
  only for keys with a limit. A deployment with a global limit refuses them for
  every key.
- A refused request still writes an audit entry; a client hammering a key at its
  limit fills the audit log unless the key has an RPM limit (ADR 0010).
- Migrations: four columns and an index on keys and the ledger, the reservation
  table, and the backfill. The ledger index is built without `CONCURRENTLY`, so
  it blocks ledger writes while it builds; on a large ledger, run it in a quiet
  window.
