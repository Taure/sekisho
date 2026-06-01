# Security

sekisho is an LLM gateway and control plane: it holds upstream provider keys and
mints virtual keys. Treat any deployment as security-sensitive.

## Reporting

Report vulnerabilities privately via GitHub Security Advisories on this
repository. Please do not open public issues for security reports.

## Handling secrets

Never commit real provider keys, the master key, or admin tokens. All secrets
are supplied at runtime via the `SEKISHO_*` environment variables (see
[DEPLOY.md](DEPLOY.md)).

## No body retention

sekisho never persists request or response **body** bytes. The ledger and audit
log record only token counts, computed cost, model name, and key/team metadata -
never the prompt or completion. Provider error bodies are passed through to the
client but not stored, and can be masked (see
[ADR 0004](docs/adr/0004-upstream-error-body-passthrough.md)). The
no-body-retention guarantee is asserted by a test that sends a marker string in a
prompt and scans the entire ledger and audit log for it.

## Tamper-evident audit log

The audit log is an append-only hash chain
(`entry_hash = sha256(prev_hash || canonical(entry))`); writes are serialised so
the chain has a single total order. Altering, reordering, or deleting any
historical entry breaks the chain, which `GET /admin/audit/verify` detects. See
[ADR 0011](docs/adr/0011-tamper-evident-audit.md).

## Dependency advisories

CI runs `rebar3 audit` and fails on any advisory of severity `low` or higher.
Advisories that have no upstream fix and do not apply to sekisho are listed here
and skipped via the `audit-ignores` CI input. Each entry is revisited when an
upstream fix ships.

None currently.
