# 15. Spend limits in currency

Date: 2026-12-13

## Status

Proposed. Builds on [ADR 0008](0008-cost-in-currency.md) (cost per request)
and [ADR 0014](0014-run-ids.md) (run IDs).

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
  `{sekisho, [{spend_limit_micros, N}]}`. Unset means no limit.
- A request is admitted only if, for every limit that applies, the amount already
  spent **plus the request's worst-case cost** stays within the limit. The worst
  case is the cost of the request's input estimated from its size (bytes / 4) and
  its output cap (ADR 0012's output cap, so every chat request has one). This
  keeps a single request from running far past a limit.
- A refused request gets `429` with `{"error": "spend limit exceeded", "limit":
  "key" | "daily" | "run" | "global"}` and a `spend_limit_exceeded` audit entry
  naming the limit and the run.
- When any limit applies, a model with no price (no entry and no `default`) is
  refused with `400 model not priced`. ADR 0008's fail-open pricing records an
  unpriced model at cost 0, which would let it pass every limit. Keys without a
  limit keep ADR 0008's behaviour.
- A key with a per-run limit requires `x-sekisho-run-id` (`400 run id
  required`): the limit cannot apply to a request without one.
- If the spend cannot be read (database error), the request is refused with
  `503`, never admitted.
- What a key has spent is kept in a new `spent_cost_micros` counter, bumped in the
  same transaction as the ledger row and `spent_tokens`. Daily and per-run spend
  are summed from the ledger, indexed on `(virtual_key_id, inserted_at)` and on
  `run_id`. Global spend is the sum of the counters.

## Consequences

- An operator can cap spend in money per key, per day, per run and in total, which
  is what budgets are usually set in.
- Limits are checked before the call and charged after it, as with token budgets
  and TPM. Concurrent requests on the same key can each pass the check, so a
  burst can overshoot by up to the worst case of the requests in flight. RPM
  limits (ADR 0010) bound how many can be in flight.
- The input estimate is approximate. A request whose real input costs more than
  its estimate can overshoot by the difference.
- The run ID is chosen by the client (ADR 0014). A per-run limit bounds an honest
  client's runs; a key holder can start new run IDs and is then bounded by the
  key's daily and lifetime limits.
- The daily window is the UTC day, not a rolling 24 hours.
- Unpriced models are refused only for keys with a limit. A deployment with a
  global limit refuses them for every key.
- One migration: three nullable columns and one counter on keys, one index on the
  ledger.
