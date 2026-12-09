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

`sekisho_app:start/2` refuses to boot, before migrations, when TLS is on and
`SEKISHO_DB_CA_FILE` is empty or not a readable, non-empty file. It logs the
variable's name only.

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
  secret goes, and they can be edited legitimately without re-encrypting. A
  database writer can therefore rename an upstream or re-enable a disabled one.

A new column `credential_version` marks the format: 0 for no associated data,
1 for bound. `create/1` writes version 1. `resolve/1` refuses a version 0 row
(`credential_unbound`), and a version 1 row whose associated data does not match
(`decrypt_failed`). Both fail closed: the request gets a 502 and the credential
is never decrypted under the wrong target.

Existing rows are rebound by the operator, never automatically, in three
steps (`bin/sekisho eval`):

- `sekisho_upstreams:rebind_credentials/0` is a dry run. It lists every version
  0 row with its id, name, `base_url`, `format` and `auth_mode`, and changes
  nothing.
- `sekisho_upstreams:rebind_credentials/1` takes a map from row id to the
  `base_url` the operator checked. It decrypts each approved row with empty
  associated data, re-encrypts it under the row's data and sets version 1, with
  one `UPDATE ... WHERE id AND credential_version = 0 AND credential_enc AND
  base_url AND format AND auth_mode` matching exactly what was read and
  approved. A row whose `base_url` is not the approved one, or that changed
  between the read and the update (a concurrent writer), is refused and left
  unbound. It returns the ids rebound and refused.
- Once no version 0 row is left, the operator sets
  `{sekisho, [{legacy_credentials, retired}]}`. From then on
  `sekisho_crypto:decrypt/2` refuses every decrypt with empty associated data,
  and `rebind_credentials/1` returns `{error, legacy_retired}`.

The threat is a database writer. A version 0 ciphertext from an old backup can
be written back into a row whose `base_url` they changed, with the version reset
to 0. A rebind that binds whatever the row holds would bind the real provider
key to their host, and a rebind that can be re-run reopens that door every time
it runs. Hence no rebind at boot, a dry run the operator reads, approval per
row and per `base_url`, and an end to legacy decryption.

The retirement marker is a release-config flag rather than a database row. A
row would be writable by exactly the attacker it guards against: they could
clear it and reopen legacy decryption. The config is outside their reach and needs
no schema. The cost is that the
operator must remember to set it; DEPLOY.md makes it the last upgrade step.

The version 0 path (the dry run, `rebind_credentials/1` and the empty
associated data decrypt) is deleted one release after this one. Rows still
unbound then must be re-created.

**Upstream target check.** `create/1` and `rebind_credentials/1` refuse a
`base_url` that is not `https`, carries userinfo or has no host, as parsed by
`uri_string:parse/1`. Plain `http` is accepted only to a loopback host
(`localhost`, `127.0.0.0/8`), where the key never leaves the machine; that
covers a local OpenAI-compatible model server and the test stub. `::1` is not
accepted: httpc connects over IPv4 by default and cannot reach it. The host
must match `\A[A-Za-z0-9.:-]+\z`. `uri_string` keeps a percent-encoded host as
written, but httpc connects to it decoded, so `https://%65vil.example` would be
listed as one host and reach `evil.example`. The dry
run shows each row's parsed `host` and whether the check passes, because
`https://api.anthropic.com@evil.example` reads like the Anthropic API but sends
the key to `evil.example`. The admin endpoint answers 400 for a refused
`base_url`.

There is no allowlist of provider hosts. The OpenAI format is the lingua franca
of self-hosted and third-party model servers (vLLM, Ollama, OpenRouter, Gemini's
compatibility endpoint), so any fixed list would be wrong for some deployment,
and a configurable one would be set by the same operator who registers the
upstreams. The parties an allowlist would stop cannot reach the field anyway:
a database writer cannot change `base_url` without breaking decryption, and a
version 0 row needs the operator's approval of the parsed host. Whoever holds
the admin token can already spend every provider account.

**Admin token comparison.** `sekisho_admin_auth` compares SHA-256 digests of the
presented and expected token with `crypto:hash_equals/2`. The previous
byte-by-byte comparison returned early on a length mismatch, which leaked the
token's length.

## Consequences

**Positive.**

- A database writer without the master key can no longer extract a provider
  key: changing where a credential is sent, or moving it to another row, makes
  it fail to decrypt. They can still spend any provider account: repoint a
  virtual key's `upstream_id` at another upstream, or insert a virtual key whose
  token they know. Usage stays visible in the ledger and audit log, but the
  binding does not prevent it.
- Network observers see neither data nor a reusable authentication exchange.

**Negative.**

- Deployments must provide a CA file and a Postgres with TLS and SCRAM; a
  server still on MD5 or without TLS will not accept connections.
- After the upgrade, upstreams written by an older release are unusable until
  the operator has approved them with `rebind_credentials/1`. Requests against
  them return 502 and log `credential_unbound`.
- Legitimately changing an upstream's `base_url`, `format` or `auth_mode` now
  means re-creating the upstream (or re-encrypting the credential); there is no
  admin edit path today, so nothing breaks.
- The TLS, SCRAM and channel-binding settings are handed to minato through
  `kura_backend_postgres`; a test checks that <code>kura_pool_minato:connection/1</code>
  keeps all three from the prod config.
