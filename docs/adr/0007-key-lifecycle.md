# 7. Key lifecycle: revocation and expiry

Date: 2026-06-01

## Status

Accepted (v0.1). Extends the virtual-key model from
[ADR 0001](0001-gateway-security-model.md).

## Context

A virtual key was effectively immortal once issued. The `enabled` column existed
on the keys table but nothing ever set it to `false`, so there was no way to
**revoke** a leaked or decommissioned key, and there was no notion of a key that
**expires**. For a control plane that custodies provider credentials and is sold
on its security posture, "issue a key you can never turn off" is a material gap:
a leaked key keeps working until its lifetime token budget is exhausted (and an
`infinity`-budget key works forever).

## Decision

Add explicit lifecycle controls, both enforced at verification time so a disabled
or expired key is rejected before any upstream call:

- **Revocation.** `sekisho_keys:revoke/1` sets `enabled = false` (parameterised
  `UPDATE`, idempotent). A new admin endpoint `POST /admin/keys/:id/revoke`
  exposes it under the existing admin auth and writes a `key_revoked` audit
  entry. `verify/1` already rejected `enabled = false` keys with
  `{error, disabled}`; revocation simply makes that state reachable.
- **Expiry.** A nullable `expires_at` (UTC `TIMESTAMPTZ`) column is added to the
  keys table (`null` = never expires). `verify/1` checks it after the
  constant-time secret comparison and returns `{error, expired}` when
  `expires_at =< now`. `issue/4` accepts an `expires_at` option; the issue
  endpoint accepts an ISO-8601 `expires_at` in the request body.

The gateway maps every non-`ok` verification result (`invalid`, `disabled`,
`expired`) to the same `401` with a generic body, so the response does not reveal
*why* a key failed - no oracle distinguishing a wrong secret from a revoked or
expired key.

Expiry is checked against `expires_at` *after* the constant-time hash comparison,
so a non-matching secret on a known id and on an expired id take the same path.

## Consequences

**Positive.**

- Leaked or rotated keys can be turned off immediately; keys can be issued with a
  bounded lifetime (e.g. CI tokens), shrinking the blast radius of a leak.
- No change to the token format or the hashing model; expiry/revocation are
  orthogonal checks layered on top of the existing secret verification.

**Negative.**

- A persistence change (one new column) - hence this ADR.
- Revocation and expiry are checked per request against the database row; there
  is no in-memory key cache yet, so a revoke takes effect on the next request
  with no extra invalidation step (acceptable, and the conservative default).
- No automated rotation or re-issue flow yet; revoke + issue is manual.
