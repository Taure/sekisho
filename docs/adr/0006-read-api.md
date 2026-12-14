# 6. Admin read API

Date: 2026-06-01

## Status

Accepted (v0.1). Extends the admin surface from
[ADR 0001](0001-gateway-security-model.md). Amended 2026-12-14: a read-only
token (see the end).

## Context

sekisho records every forwarded request into a usage ledger and an append-only
audit log, and stores virtual-key metadata - the raw material of compliance
evidence (who spent what, against which key and model, when). Until now that data
was reachable only by querying Postgres directly. An operator answering "show me
this team's spend" or "show me the audit trail for this key" had to open a `psql`
session against the production database, which is both operationally awkward and a
security regression (broad database access to read narrow, non-secret reporting
data).

## Decision

Add three **read-only, admin-authenticated** `GET` endpoints, in a dedicated
`sekisho_admin_read_controller`, gated by the same `SEKISHO_ADMIN_TOKEN`
constant-time bearer check as the write endpoints (factored into
`sekisho_admin_auth`):

- `GET /admin/keys` - virtual-key metadata. The response **never** includes
  `token_hash` or `token_salt`; those fields are stripped before serialisation,
  so no secret material can leak through this surface.
- `GET /admin/usage` - the usage ledger, filterable by `team`, `virtual_key_id`,
  `upstream_id`, `model`.
- `GET /admin/audit` - the audit log, filterable by `event`, `team`,
  `virtual_key_id`.

All three support `?limit=` (clamped to 1..200, default 50) and `?offset=`
paging, ordered newest-first (`inserted_at desc, id desc`). Filters are applied
with parameterised kura queries (`{Field, '=', Value}`); only an allow-list of
columns is accepted as a filter, so no caller-supplied field name reaches the
query builder.

These endpoints expose only data that is already free of secrets by construction:
the ledger and audit log hold token counts and metadata, never a provider
credential, a full virtual key, or any request/response body (the no-body-
retention guarantee). The keys endpoint additionally strips the stored hash and
salt.

## Consequences

**Positive.**

- Compliance evidence is queryable over HTTP under the existing admin auth, with
  no direct production database access.
- The read controller shares the constant-time admin check with the write
  controller via `sekisho_admin_auth`, so there is one auth path to audit.

**Negative.**

- Offset paging degrades on very large tables; cursor paging can supersede it
  later without an API break (the response already returns `limit`/`offset`).
- The endpoints are list-only (no single-row fetch yet); add `GET
  /admin/keys/:id` etc. if a need appears.

## Amendment: a read-only token (2026-12-14)

A status job or dashboard that only reports spend had to hold the admin token,
which can also issue and revoke keys and create upstreams. An optional
`SEKISHO_READ_TOKEN` now opens the three list endpoints above and nothing else
(`sekisho_admin_auth:readable/1`); the write endpoints still accept only the
admin token.

- **Verify stays admin-only.** `GET /admin/audit/verify` loads the whole audit
  chain into one process, so its memory grows with the chain, and a
  low-trust, polling credential must not be able to start it.
- **Same check, with a floor.** The comparison is the same constant-time one.
  Unset, empty or shorter than 32 bytes, the read token opens nothing, since
  there is no limit on failed attempts.
- **Key rows are an allowlist** of named columns, so a secret column added
  later is never returned to either token.
- **What a leaked read token exposes:** spend, audit metadata and the key
  inventory (team names, upstream ids, limits, expiry, enabled state), never a
  key secret or a provider credential.
- **Reads are not audited,** so the audit log does not show which token pulled
  the evidence.
