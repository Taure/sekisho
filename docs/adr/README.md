# Architecture Decision Records

The decision log for sekisho. Each ADR captures the *why* behind a behaviour, a
wire-protocol or persistence choice, or the security model - the context an
agent or contributor needs before changing it.

## When to write one

Write a new ADR for any new upstream auth mode, persistence change, public API
shape, or change to the security model. Small fixes that preserve contracts do
not need one.

Use the [Nygard format](https://github.com/joelparkerhenderson/architecture-decision-record):
**Context**, **Decision**, **Consequences**. Number sequentially; never rewrite
a merged ADR - supersede it.

## Index

| ADR | Title |
| --- | --- |
| [0001](0001-gateway-security-model.md) | Gateway and security model |
| [0002](0002-true-sse-streaming.md) | True SSE streaming via a Nova return-handler (superseded by 0012) |
| [0003](0003-openai-embeddings-lane.md) | OpenAI embeddings lane |
| [0004](0004-upstream-error-body-passthrough.md) | Pass through upstream error bodies, with an opt-in mask |
| [0005](0005-prompt-cache-token-accounting.md) | Prompt-cache token accounting |
| [0006](0006-read-api.md) | Admin read API |
| [0007](0007-key-lifecycle.md) | Key lifecycle: revocation and expiry |
| [0008](0008-cost-in-currency.md) | Cost in currency |
| [0009](0009-upstream-retries.md) | Bounded upstream retries with backoff |
| [0010](0010-rate-limiting.md) | Per-key RPM/TPM rate limiting |
| [0011](0011-tamper-evident-audit.md) | Tamper-evident audit log and no-body-retention guarantee |
| [0012](0012-chat-lanes-plain-cowboy-handler.md) | Chat lanes served by a plain Cowboy handler |
| [0013](0013-db-tls-and-credential-binding.md) | Postgres over TLS with SCRAM, credentials bound to their upstream |
| [0014](0014-run-ids.md) | Run IDs on every request |
| [0015](0015-spend-limits.md) | Spend limits in currency |
| [0016](0016-outbound-proxy.md) | Outbound calls through an HTTP proxy |
| [0017](0017-request-sized-hold.md) | A text-only chat request can be held by its size |
| [0018](0018-key-reads-its-limits.md) | A key reads what remains of its own spend limits |
