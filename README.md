# sekisho

[![CI](https://github.com/Taure/sekisho/actions/workflows/ci.yml/badge.svg)](https://github.com/Taure/sekisho/actions/workflows/ci.yml)
[![OTP](https://img.shields.io/badge/OTP-29%2B-blue)](https://www.erlang.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](https://github.com/Taure/sekisho/blob/main/LICENSE)

**関所** ("barrier checkpoint") - an LLM gateway for the BEAM.

sekisho is the control plane every team and tool points at instead of calling
LLM providers directly. It custodies the real provider credentials, issues
per-team virtual keys, accounts every request, enforces budgets, and writes an
audit trail - so a regulated org gets central key management, cost attribution,
and compliance evidence across heterogeneous clients (Claude Code, gakudan
agents, services in any language).

It is a deployable Nova service on kura/Postgres, built security-first: provider
credentials are encrypted at rest, virtual keys are stored hashed, and secrets
are never logged or returned.

## Install

On Hex as `sekisho_erl` (the name `sekisho` belongs to an unrelated package).
The application is still `sekisho`:

```erlang
{deps, [{sekisho, {pkg, sekisho_erl}}]}.
```

## How it works

Three wire-compatible lanes, four upstreams, no format translation:

| Client format | Upstream | Auth |
| --- | --- | --- |
| Anthropic Messages | api.anthropic.com | API key |
| Anthropic Messages | Claude on Vertex | GCP service account |
| OpenAI Chat Completions | Gemini (OpenAI-compat) | API key |
| OpenAI Chat Completions | Gemini on Vertex | GCP service account |
| OpenAI Embeddings (`POST /openai/v1/embeddings`) | Gemini (OpenAI-compat) | API key |

An "upstream" is just `{format, base_url, auth_mode, credential}`, so the public
APIs and Vertex are the same abstraction differing only in config - a
data-residency (Vertex-only) deployment is configuration, not a fork.

A client sends its normal provider request to sekisho with a **virtual key**;
sekisho looks up the key's team, upstream, and budget, enforces the budget,
forwards with the real credential, records usage + cost, and returns the
provider's response unchanged.

## Admin API

Admin endpoints require a bearer token matching `SEKISHO_ADMIN_TOKEN`
(constant-time compared); the three read-only lists of keys, usage and the
audit log also accept the optional `SEKISHO_READ_TOKEN`. See [DEPLOY.md](DEPLOY.md) for write examples.

Keys can be issued with an optional ISO-8601 `expires_at` and revoked with
`POST /admin/keys/:id/revoke`; revoked or expired keys fail verification with a
generic `401` (see [ADR 0007](docs/adr/0007-key-lifecycle.md)).

Read-only reporting (compliance evidence, no secrets ever returned):

| Endpoint | Returns |
| --- | --- |
| `GET /admin/keys` | virtual-key metadata (no `token_hash`/`token_salt`) |
| `GET /admin/usage` | usage ledger; filter by `team`, `virtual_key_id`, `upstream_id`, `model`, `run_id` |
| `GET /admin/audit` | audit log; filter by `event`, `team`, `virtual_key_id` |
| `GET /admin/audit/verify` | verify the tamper-evident audit hash chain |

All reads support `?limit=` (1..200, default 50) and `?offset=`, newest first.
See [ADR 0006](docs/adr/0006-read-api.md).

A virtual key can read what remains of its own spend limits with
`GET /v1/limits` (optional `x-sekisho-run-id` for the run limit): each of
`key`, `daily` and `run` that is set, with `limit_micros`, `committed_micros`
and `remaining_micros`. `daily` resets at 00:00 UTC; `key` and `run` never
reset. The gateway-wide limit is not shown. See
[ADR 0018](docs/adr/0018-key-reads-its-limits.md).

## Status

v0.1. See [docs/adr/0001-gateway-security-model.md](docs/adr/0001-gateway-security-model.md)
for the architecture and threat model. SSE streaming passthrough (with usage
accounting), an OpenAI embeddings lane (`POST /openai/v1/embeddings`), an admin
read API, key revocation/expiry, config-driven cost-in-currency, bounded upstream
retries (429/5xx, see [ADR 0009](docs/adr/0009-upstream-retries.md)), and per-key
RPM/TPM rate limiting (see [ADR 0010](docs/adr/0010-rate-limiting.md)), run IDs
on every request (see [ADR 0014](docs/adr/0014-run-ids.md)) and spend limits in
currency per key, per UTC day, per run and in total, held against requests in
flight (see [ADR 0015](docs/adr/0015-spend-limits.md)) have all shipped.
Anthropic prompt-cache tokens are accounted in the ledger, budget, and cost (see [ADR 0005](docs/adr/0005-prompt-cache-token-accounting.md),
[ADR 0008](docs/adr/0008-cost-in-currency.md)). The audit log is a tamper-evident
hash chain with a verify endpoint, and no request/response body is ever persisted
(see [ADR 0011](docs/adr/0011-tamper-evident-audit.md)). Non-2xx upstream bodies
pass through by default; set `{sekisho, [{mask_upstream_errors, true}]}` to
replace them with a generic body
(see [ADR 0004](docs/adr/0004-upstream-error-body-passthrough.md)).

Deferred: cross-format translation, provider fallback, response caching.

## License

MIT.
