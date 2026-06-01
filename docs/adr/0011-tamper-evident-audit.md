# 11. Tamper-evident audit log and no-body-retention guarantee

Date: 2026-06-01

## Status

Accepted (v0.1). Hardens the audit trail from
[ADR 0001](0001-gateway-security-model.md).

## Context

The audit log was append-only by convention only: anyone with database write
access (a compromised credential, a malicious insider, a careless migration)
could alter, reorder, or delete historical entries with no trace. For a control
plane whose value proposition is compliance evidence, an audit log that can be
silently rewritten is not evidence. Separately, the no-secret-bodies posture
(prompts and completions are never persisted) was stated but not tested, so a
future regression could leak body bytes into the ledger or audit without anyone
noticing.

## Decision

Two complementary guarantees.

### Hash-chained audit log

Each audit entry is linked into a chain:

```
entry_hash = sha256(prev_hash || canonical(entry))
```

`canonical/1` is a deterministic, fixed-field-order serialisation of the entry's
**content** (id, event, key/team/model, detail, seq, inserted_at) - never the
chain links themselves, and with the `detail` JSON key-sorted so it does not
depend on map iteration order. New columns `prev_hash`, `entry_hash`, and a
monotonic `seq` carry the chain.

Writes are serialised through the `sekisho_audit` gen_server, which holds the
current head hash and sequence in process state (recovered from the database on
init). This gives the chain a single total order and guarantees every entry
chains off the genuine current head - no forks under concurrent requests. Because
the writer runs on its own process (and its own database connection), audit is
written **after** the accounting transaction commits, so an audit `request` entry
only ever records committed usage.

`GET /admin/audit/verify` walks the whole chain in sequence order, recomputes
every hash, and reports `{valid, entries}` or the `seq` of the first broken link.
Any post-hoc edit, deletion, or reordering of a historical row breaks the chain
from that point and is detected.

### No-body-retention guarantee, tested

A Common Test sends a unique marker string inside a prompt and then scans every
column of the entire usage ledger and audit log for it, asserting it appears
nowhere. This pins the invariant that no request or response body bytes reach
persistence (the ledger/audit hold only counts, cost, and metadata), so a future
change that started storing bodies would fail the build.

## Consequences

**Positive.**

- The audit log is now tamper-evident: an attacker with database write access can
  still corrupt it, but cannot do so undetectably, which is the property
  compliance needs.
- The no-body-retention promise is enforced by a test, not just documented.

**Negative.**

- A persistence change (three new columns) and a new runtime component (the
  serialised audit writer) - hence this ADR.
- All audit writes now pass through one gen_server; it is off the request's
  critical path for accounting (written post-commit) but is a single writer. At
  expected audit volumes this is ample; a batching or per-shard chain could
  follow if it ever became a bottleneck.
- The chain detects tampering but does not prevent it, and is not externally
  notarised; anchoring the periodic head hash to an external store is a possible
  future hardening.
