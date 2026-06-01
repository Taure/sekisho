# 8. Cost in currency

Date: 2026-06-01

## Status

Accepted (v0.1). Builds on the token accounting from
[ADR 0001](0001-gateway-security-model.md) and
[ADR 0005](0005-prompt-cache-token-accounting.md).

## Context

The ledger recorded token counts but not money. Token counts alone are not
compliance- or finance-grade cost attribution: input, output, cache-creation, and
cache-read tokens are billed at very different rates, and the rates differ per
model. A team's spend in currency could only be reconstructed off-line by joining
the ledger against a price list held somewhere else - error-prone and not
auditable.

## Decision

Compute a per-request **cost in micros** (millionths of a currency unit) at
record time and store it on the ledger row.

- A new `sekisho_pricing` module reads a per-model price table from app config
  (`{sekisho, [{pricing, #{...}}]}`). Each model maps to the four per-counter
  rates `input`, `output`, `cache_creation`, `cache_read`, **each expressed as
  micros per one million tokens** (integers, so cost arithmetic is exact:
  `cost = tokens * rate div 1_000_000`).
- `sekisho_ledger:record/3` calls `sekisho_pricing:cost_micros/2` on the usage
  map and writes the result to a new `cost_micros` column (`bigint`, default 0),
  via a generated migration. The audit `request` detail carries the same value.
- Cached tokens are priced with their own rates (cache writes typically at a
  premium, cache reads at a discount), so the cost reconciles with the provider
  invoice for cache-enabled traffic.
- Pricing is **fail-open for accounting**: a model with no entry (and no
  `default`) is recorded at cost 0 and logged (`model_unpriced`), never blocking
  or mis-charging a forward. Operators see unpriced models in the logs and can
  add rates without a redeploy of code (config only).

The currency itself is a deployment convention (one table, one currency); the
column is unit-agnostic micros.

## Consequences

**Positive.**

- The ledger now carries finance-grade, per-request cost that reconciles with
  provider billing, queryable via the read API (ADR 0006).
- Prices live in config, so a price change is a config change, not a code change;
  integer micros avoid floating-point drift in money.

**Negative.**

- A persistence change (one new column) and a new config contract - hence this
  ADR.
- Cost is computed once, at request time, from the then-current price table;
  re-pricing historical rows requires a backfill (intentional: the recorded cost
  is the cost at the time of the request).
- An unpriced model records as 0; operators must populate the table (or a
  `default`) to get non-zero cost.
