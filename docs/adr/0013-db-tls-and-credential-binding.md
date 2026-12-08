# 13. Postgres over TLS with SCRAM, credentials bound to their upstream

Date: 2026-12-08

## Status

Proposed. Hardens the credential-at-rest model of
[ADR 0001](0001-gateway-security-model.md).

## Context

Provider credentials are encrypted at rest with AES-256-GCM under
`SEKISHO_MASTER_KEY`, and the threat that encryption answers is someone who can
read the database but not the release. Two gaps remained.

**Transport.** The release config connected to Postgres without TLS. Anyone on
the network path could read every row, including the hashed virtual keys and
the ciphertexts, and, depending on the server's `pg_hba.conf`, the database
password itself (cleartext or MD5 authentication).

**Ciphertext not bound to its row.** The credential was encrypted with no
associated data. GCM authenticated the blob but not where it sat. An attacker
with write access to `sekisho_upstreams` but not the master key could change a
row's `base_url` to a host they control. The gateway would then decrypt the
real provider key and send it there as `x-api-key` or `authorization`. They
could also copy one upstream's ciphertext into another row so that keys issued
against the second upstream spend the first one's provider account.

## Decision

**Postgres transport (prod release config).** `ssl => true` with
`ssl_options => [{cacertfile, "${SEKISHO_DB_CA_FILE}"}]`, `channel_binding =>
require` and `auth => [scram_sha_256]`. minato verifies the server certificate
(peer and host name) by default, so the CA file is the only thing to supply.
SCRAM with channel binding means no password, MD5 digest or replayable proof
crosses the wire, and a man in the middle holding a certificate the client
accepts still cannot relay the exchange. There is no fallback to plaintext. The
dev config stays plaintext against the local Docker Postgres.

**Credential binding.** The credential is encrypted with associated data built
from the row: a domain tag, `id`, `base_url`, `format` and `auth_mode`, each
length-prefixed so that two different rows can never produce the same bytes.

- `base_url` is where the decrypted key is sent. It is the field that matters
  most.
- `id` stops a ciphertext being moved to another row, even one with the same
  `base_url`, so one upstream's provider account cannot be spent through
  another upstream's keys.
- `format` and `auth_mode` decide how the key is presented: a header name, a
  bearer token, or a GCP service-account JSON used to mint tokens. Changing them
  is not needed to steal the key once `base_url` is bound, but they are part of
  "where and how the secret goes", so they are bound too. Binding costs nothing.
- `name`, `enabled` and timestamps are left out. They do not change where the
  secret goes, and they can be edited legitimately without re-encrypting.

A new column `credential_version` marks the format: 0 for no associated data,
1 for bound. `create/1` writes version 1. `resolve/1` refuses a version 0 row
(`credential_unbound`), and a version 1 row whose associated data does not match
(`decrypt_failed`). Both fail closed: the request gets a 502 and the credential
is never decrypted under the wrong target.

Existing rows are migrated by `sekisho_upstreams:rebind_credentials/0`, run once
by the operator after the upgrade (`bin/sekisho eval`). It decrypts each version
0 row with empty associated data, re-encrypts it under the row's data and sets
version 1. Each update is conditional on the row still being version 0 with the
ciphertext that was read, so the function is idempotent and safe under
concurrent runs.

It is deliberately not run at boot. A version 0 ciphertext from an old backup,
written back into a row whose `base_url` an attacker has changed and with the
version reset to 0, would be rebound to the attacker's target by the next boot.
A one-off command run at upgrade time narrows that window to the moment the
operator chooses.

**Admin token comparison.** `sekisho_admin_auth` compares SHA-256 digests of the
presented and expected token with `crypto:hash_equals/2`. The previous
byte-by-byte comparison returned early on a length mismatch, which leaked the
token's length.

## Consequences

**Positive.**

- A database-write attacker without the master key can no longer redirect or
  reuse a provider credential. A changed row fails closed.
- Network observers see neither data nor a reusable authentication exchange.

**Negative.**

- Deployments must provide a CA file and a Postgres with TLS and SCRAM; a
  server still on MD5 or without TLS will not accept connections.
- After the upgrade, upstreams written by an older release are unusable until
  `rebind_credentials/0` has run. Requests against them return 502 and log
  `credential_unbound`.
- Legitimately changing an upstream's `base_url`, `format` or `auth_mode` now
  means re-creating the upstream (or re-encrypting the credential); there is no
  admin edit path today, so nothing breaks.
- The SCRAM and channel-binding settings take effect on the minato-based
  kura_postgres. The pgo-based driver ignores `channel_binding` and `auth`.
