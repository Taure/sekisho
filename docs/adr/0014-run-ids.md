# 14. Run IDs on every request

Date: 2026-12-13

## Status

Proposed.

## Context

An agent run makes many model calls. The ledger records each call against a
virtual key, so spend can be attributed to a team but not to the run that caused
it. Reconstructing what one run did, or capping what one run may spend, needs
every call to carry the run it belongs to.

## Decision

- A client names its run with the request header `x-sekisho-run-id`: 1 to 128
  characters of `A-Z a-z 0-9 . _ : -`. Anything else is refused with `400`
  (`invalid run id`). The value is opaque to sekisho; a UUID, a timestamp or a
  trace ID all fit.
- The value is checked after the key is verified, so an unauthenticated caller
  gets the same `401` whatever it sends.
- It is stored in a new nullable `run_id` column of `sekisho_usage_ledger` and in
  the `request` audit entry's detail. A request without it leaves the column
  `NULL` and adds no `run_id` to the detail.
- A key issued with `require_run_id: true` refuses requests without the header
  (`400`, `run id required`). The default is `false`, so existing clients are
  unaffected.
- `GET /admin/usage` filters by `run_id`, backed by an index on the column.
- Every audit entry about a request carries the run ID when one was sent:
  `request`, `accounting_failed`, `usage_estimated`, `budget_exceeded` and
  `rate_limited`. A call whose ledger write failed is still attributable to its
  run through `accounting_failed`.

## Consequences

- Spend and calls can be grouped per run from the ledger, and a run can be
  reconstructed from the audit log, which is tamper-evident (ADR 0011).
- The client chooses the run ID. sekisho cannot tell a real run from an invented
  one, so the ID is for attribution, not for authorisation. A per-run limit built
  on it bounds an honest client's runs; a dishonest holder of a key can start new
  run IDs, and is bounded by the key's other limits.
- One nullable column and one boolean column, added by a generated migration.
