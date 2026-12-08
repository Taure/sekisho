# Deploying sekisho

sekisho is one deployable Nova service (the LLM gateway). It ships a `Dockerfile`
that builds a self-contained release, so it runs on any container platform. You
supply a PostgreSQL database and the secrets via environment, then mint upstreams
and virtual keys over the admin API once it is up.

## Run

```bash
docker build -t sekisho .
docker run -p 8080:8080 \
  -e SEKISHO_DB=sekisho -e SEKISHO_DB_HOST=... -e SEKISHO_DB_PORT=5432 \
  -e SEKISHO_DB_USER=... -e SEKISHO_DB_PASSWORD=... \
  -e SEKISHO_DB_CA_FILE=/certs/db-ca.pem -v /path/to/certs:/certs:ro \
  -e SEKISHO_MASTER_KEY=... -e SEKISHO_ADMIN_TOKEN=... \
  sekisho
```

| Variable | Required | Notes |
| --- | --- | --- |
| `SEKISHO_DB`, `SEKISHO_DB_HOST`, `SEKISHO_DB_PORT`, `SEKISHO_DB_USER`, `SEKISHO_DB_PASSWORD` | yes | Postgres connection. The password is read from the environment on each connection attempt, never written into `sys.config`. |
| `SEKISHO_MASTER_KEY` | yes | 32-byte hex (or base64); encrypts provider creds at rest. Generate once, keep it. |
| `SEKISHO_DB_CA_FILE` | yes | PEM file of the CA that signed the Postgres server certificate. |
| `SEKISHO_ADMIN_TOKEN` | yes | bearer token guarding `/admin/*`. |
| `PORT` | no | listener port (default 8080). |

The schema is created at boot (`kura_migrator:migrate/1`). Check `GET /health`.

The release connects to Postgres over TLS only, verifying the server certificate
against `SEKISHO_DB_CA_FILE` and the host name against `SEKISHO_DB_HOST`, and
authenticates with SCRAM-SHA-256 bound to the TLS channel (`channel_binding =>
require`, `auth => [scram_sha_256]`). The server needs TLS enabled and the role's
password stored as SCRAM (`password_encryption = scram-sha-256`, the default
since Postgres 14), with `hostssl ... scram-sha-256` in `pg_hba.conf`. A server
that offers MD5, a cleartext password or no TLS is refused. See
[ADR 0013](docs/adr/0013-db-tls-and-credential-binding.md).

### Upgrading from a release before credential binding

Provider credentials are now encrypted bound to their upstream row. Rows written
by an older release stay unusable (`credential_unbound`, logged per request)
until they are rebound once, on the running node:

```bash
bin/sekisho eval 'sekisho_upstreams:rebind_credentials().'
```

It answers `{ok, #{rebound => N, failed => [Id]}}` and is safe to run again.
Run it straight after the upgrade, while the upstream rows are known to be
untouched: it binds each credential to the target its row holds at that moment.

Non-2xx upstream bodies pass through to the client by default. To mask them with
a generic body (status preserved), set `{sekisho, [{mask_upstream_errors, true}]}`
in the release config.

To record per-request cost, set a per-model price table (micros per one million
tokens) in the release config; unpriced models record at cost 0 and are logged
(see [ADR 0008](docs/adr/0008-cost-in-currency.md)):

```erlang
{sekisho, [
  {pricing, #{
    ~"claude-sonnet-5-5" => #{input => 2000000, output => 10000000,
                              cache_creation => 2500000, cache_read => 100000}
  }}
]}
```

## Configure providers + keys

Upstreams (your real provider credentials, encrypted) and virtual keys are
runtime state in the database, not in the image. Seed them once with the admin
token:

```bash
BASE=https://your-sekisho.example.com
ADMIN=$SEKISHO_ADMIN_TOKEN

# An Anthropic upstream (chat lane)
curl -sX POST "$BASE/admin/upstreams" -H "authorization: Bearer $ADMIN" \
  -d '{"name":"anthropic","format":"anthropic","base_url":"https://api.anthropic.com","auth_mode":"api_key","credential":"sk-ant-..."}'

# An OpenAI-format embeddings upstream (OpenAI / Voyage / Gemini OpenAI-compat).
# base_url is the API root; sekisho appends /chat/completions and /embeddings.
curl -sX POST "$BASE/admin/upstreams" -H "authorization: Bearer $ADMIN" \
  -d '{"name":"embeddings","format":"openai","base_url":"https://api.openai.com/v1","auth_mode":"api_key","credential":"sk-..."}'

# Mint a virtual key for a team/consumer (the token is returned once).
# Optional: "expires_at" (ISO-8601 UTC) hard expiry; "rpm_limit"/"tpm_limit"
# per-minute request/token caps (omit for unlimited).
curl -sX POST "$BASE/admin/keys" -H "authorization: Bearer $ADMIN" \
  -d '{"team":"my-app","upstream_id":"<upstream-id>","budget_tokens":2000000,"expires_at":"2026-12-31T23:59:59Z","rpm_limit":60,"tpm_limit":200000}'

# Revoke a key (disables it; revoked keys fail verification immediately)
curl -sX POST "$BASE/admin/keys/<key-id>/revoke" -H "authorization: Bearer $ADMIN"
```

Consumers then call `POST /anthropic/v1/messages`, `POST /openai/v1/chat/completions`,
or `POST /openai/v1/embeddings` with the virtual key as `authorization: Bearer ...`
or `x-api-key: ...`.

## Reporting (compliance evidence)

The read endpoints expose keys, usage, and audit over the same admin token. They
never return secrets or bodies (see [ADR 0006](docs/adr/0006-read-api.md)):

```bash
curl -s "$BASE/admin/keys"  -H "authorization: Bearer $ADMIN"
curl -s "$BASE/admin/usage?team=my-app&limit=100" -H "authorization: Bearer $ADMIN"
curl -s "$BASE/admin/audit?event=request" -H "authorization: Bearer $ADMIN"

# Verify the tamper-evident audit hash chain
curl -s "$BASE/admin/audit/verify" -H "authorization: Bearer $ADMIN"
```
