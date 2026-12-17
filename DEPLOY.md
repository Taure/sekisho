# Deploying sekisho

sekisho is one deployable Nova service (the LLM gateway). It ships a `Dockerfile`
that builds a self-contained release, so it runs on any container platform. You
supply a PostgreSQL database and the secrets via environment, then mint upstreams
and virtual keys over the admin API once it is up.

## Image

Each release from `v0.2.10` on is published as `ghcr.io/taure/sekisho:<tag>` for amd64 and arm64. The image is signed keylessly by this repository's `image.yml` workflow and carries an SPDX SBOM attestation per architecture. Pin it by digest and verify it before use:

```bash
digest=$(docker buildx imagetools inspect ghcr.io/taure/sekisho:v0.2.10 --format '{{json .Manifest.Digest}}' | tr -d '"')
cosign verify "ghcr.io/taure/sekisho@$digest" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity https://github.com/Taure/sekisho/.github/workflows/image.yml@refs/heads/main
```

The image runs as uid 10001 and works with a read-only root filesystem when `/tmp` is writable.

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
| `SEKISHO_ADMIN_TOKEN` | yes | bearer token guarding `/admin/*`. At least 32 bytes, or the gateway refuses to boot (`admin_token_too_short` in the log): generate it with `openssl rand -hex 32`. |
| `SEKISHO_READ_TOKEN` | no | bearer token for the read-only `GET /admin/keys`, `/admin/usage` and `/admin/audit` only. It cannot issue, revoke or create anything, nor run `/admin/audit/verify`, which loads the whole audit chain. At least 32 bytes, or it opens nothing: generate it with `openssl rand -hex 32`. Unset, only the admin token reads ([ADR 0006](docs/adr/0006-read-api.md)). |
| `PORT` | no | listener port (default 8080). |
| `RELEASE_COOKIE` | no | Erlang distribution cookie. Distribution and epmd listen on loopback only. Unset, the node picks a random cookie at start; set it (from a secret, at least 32 characters of `[0-9A-Za-z_]`) to use `bin/sekisho eval` in the container. Every container in the pod shares its loopback and so can reach distribution: run no untrusted sidecar, and do not share the node's `/tmp` with another container. |
| `RELX_OUT_FILE_PATH` | no | where the start script writes the rendered `vm.args` (it holds the cookie) and the node its crash dumps; default `/tmp/sekisho`, created mode 700. Must be writable; the image runs with a read-only root filesystem otherwise. |
| `HTTPS_PROXY`, `NO_PROXY` | no | send upstream calls through an HTTP proxy, `http://host:port` without credentials. `NO_PROXY` takes host names, `.domain` and IP addresses; CIDR ranges and `*` are refused. A malformed value refuses to boot. Through a proxy, upstreams must be host names. `HTTP_PROXY` is not read ([ADR 0016](docs/adr/0016-outbound-proxy.md)). |

The schema is created at boot (`kura_migrator:migrate/1`). Check `GET /health`.

The release connects to Postgres over TLS only, verifying the server certificate
against `SEKISHO_DB_CA_FILE` and the host name against `SEKISHO_DB_HOST`, and
authenticates with SCRAM-SHA-256 bound to the TLS channel (`channel_binding =>
require`, `auth => [scram_sha_256]`). The server needs TLS enabled and the role's
password stored as SCRAM (`password_encryption = scram-sha-256`, the default
since Postgres 14), with `hostssl ... scram-sha-256` in `pg_hba.conf`. A server
that offers MD5, a cleartext password or no TLS is refused. See
[ADR 0013](docs/adr/0013-db-tls-and-credential-binding.md).

The release refuses to start, before it runs migrations, when
`SEKISHO_DB_CA_FILE` is empty or does not name a readable, non-empty file; the
log names the variable. The database pool is started earlier than that check,
but with TLS on and an unusable CA file it cannot connect, so nothing reaches
the database before the release stops.

### Upgrading from a release before credential binding

Provider credentials are now encrypted bound to their upstream row. Rows written
by an older release stay unusable (`credential_unbound`, logged per request)
until the operator rebinds them, on the running node, in three steps.

1. Dry run. It lists every unbound row and changes nothing:

   ```bash
   bin/sekisho eval 'sekisho_upstreams:rebind_credentials().'
   ```

   It answers `{ok, [#{id, name, base_url, host, base_url_ok, format, auth_mode}]}`.
   `host` is where the credential would be sent, as parsed from `base_url`;
   check it against the provider you configured. A row with
   `base_url_ok => false` (not `https`, userinfo, or no host) is always refused. A row you do not recognise,
   or one pointing somewhere unexpected, may have been written by someone with
   database access: delete it and re-create the upstream instead.

2. Approve. Pass each id you checked with the `base_url` you checked:

   ```bash
   bin/sekisho eval 'sekisho_upstreams:rebind_credentials(#{<<"ID">> => <<"https://api.anthropic.com">>}).'
   ```

   It answers `{ok, #{rebound => [Id], refused => [Id]}}`. A row is refused, and
   left unbound, if its `base_url` is not the approved one, is not a safe
   target (see `base_url_ok`), or if the row changed
   since it was read. Run the dry run again to see what is left.

3. Retire. Once the dry run lists nothing, set
   `{sekisho, [{legacy_credentials, retired}]}` in the release config and
   restart. From then on a credential encrypted the old way never decrypts, so
   a legacy ciphertext written back into the database cannot be rebound.

Non-2xx upstream bodies pass through to the client by default. To mask them with
a generic body (status preserved), set `{sekisho, [{mask_upstream_errors, true}]}`
in the release config.

Request bodies on the gateway lanes are capped at 32 MiB; a larger body gets a
413 before it is buffered. Change the cap with
`{sekisho, [{max_body_bytes, Bytes}]}`. The whole body must arrive within 30 s,
however slowly it trickles in, or the request gets a 408; change it with
`{sekisho, [{body_timeout_ms, Ms}]}`.

An OpenAI-format chat request that sets neither `max_completion_tokens` nor
`max_tokens` is sent upstream with `max_completion_tokens` set to 4096, so a
stream the client abandons can be charged that cap. Change it with
`{sekisho, [{default_max_output_tokens, N}]}`. See
[ADR 0012](docs/adr/0012-chat-lanes-plain-cowboy-handler.md).

The two chat lanes are served by a Cowboy middleware listed in
`cowboy_configuration`'s `middleware_handlers` in `sys.config`. A custom
`sys.config` must keep that list, `sekisho_stream_handler` first, or
`/anthropic/v1/messages` and `/openai/v1/chat/completions` answer 404.

A model call may take up to `{sekisho, [{upstream_timeout_ms, N}]}` (default
120,000 ms), for a whole stream as well as a single reply; a call abandoned at
the timeout is charged its estimate. A custom `sys.config` keeps Cowboy's
`idle_timeout` above it and sets `reset_idle_timeout_on_send => true` in
`cowboy_configuration`'s `options`, or Cowboy closes slow calls and long
streams first (its own default is 60 s). See
[ADR 0017](docs/adr/0017-request-sized-hold.md).

To record per-request cost, set a per-model price table (micros per one million
tokens) in the release config; unpriced models record at cost 0 and are logged
(see [ADR 0008](docs/adr/0008-cost-in-currency.md)). Cached prompt tokens are
charged at `cache_read` on both formats: on the OpenAI format they are the
provider's `prompt_tokens_details.cached_tokens`. A missing cache rate is
charged at the input rate; a `cache_read` of 0 on a model that charges input
would make cached tokens free: it is logged at boot as `cache_read_free`, and
under a spend limit the model is refused until the entry is fixed. Where a provider lists no cached rate, set `cache_read` to
the input rate:

```erlang
{sekisho, [
  {pricing, #{
    ~"claude-sonnet-5-5" => #{input => 2000000, output => 10000000,
                              cache_creation => 2500000, cache_read => 100000,
                              context_tokens => 200000}
  }}
]}
```

To cap everything the gateway spends, set `{sekisho, [{spend_limit_micros, N}]}`
in the same currency micros. Per-key limits are set when a key is issued (below).
Whenever a spend limit applies, a model without its own price entry is refused
(a `default` entry is not enough, and the entry needs all four rates and
`context_tokens`, the model's context window: each request holds its whole
window at the dearest of its input and cache rates plus its output cap until it
is charged, except a text-only chat request on a model whose entry sets
`request_sized_hold => true`, which holds its own bytes plus 4,096 tokens
instead (ADR 0017; set it only after checking the model's template and
tokenizer against the provider's token counts); an entry with `cache_read` 0 and a non-zero input rate is refused
too), and so
are output caps that are not positive integers, request fields the gateway
cannot price (such as `service_tier`, `modalities`, `prediction`) and
provider-side tools (web search, MCP servers, code execution). A global value
that is not a non-negative integer counts as 0 and is logged at boot. See
[ADR 0015](docs/adr/0015-spend-limits.md).

Price a model with tiered rates at its highest tier, and give `context_tokens`
as the model's full window.

The migration that adds the limits builds an index on the usage ledger without
`CONCURRENTLY`, which blocks ledger writes while it builds. On a large ledger,
deploy it in a quiet window. Stop nodes running the previous version before the
new one starts (a recreate rollout): they do not update the spend counter the
limits read.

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
# Optional: "cost_limit_micros", "daily_cost_limit_micros" (UTC day) and
# "run_cost_limit_micros" (per x-sekisho-run-id) cap spend in currency micros (ADR 0015);
# "require_run_id" (true refuses requests without x-sekisho-run-id, ADR 0014);
# "expires_at" (ISO-8601 UTC) hard expiry; "rpm_limit"/"tpm_limit"
# per-minute request/token caps (omit for unlimited).
curl -sX POST "$BASE/admin/keys" -H "authorization: Bearer $ADMIN" \
  -d '{"team":"my-app","upstream_id":"<upstream-id>","budget_tokens":2000000,"expires_at":"2026-12-31T23:59:59Z","rpm_limit":60,"tpm_limit":200000}'

# Revoke a key (disables it; revoked keys fail verification immediately)
curl -sX POST "$BASE/admin/keys/<key-id>/revoke" -H "authorization: Bearer $ADMIN"
```

A `base_url` must be `https` with a host and no userinfo; plain `http` is
accepted only to a loopback host (`localhost`, `127.0.0.0/8`), for a model
server on the same machine. The host must be plain letters, digits, dots,
colons and hyphens, with no percent-encoding. Anything else is refused with a
400, so neither `https://api.anthropic.com@evil.example` (whose host is
`evil.example`) nor `https://%65vil.example` can be registered. Any provider host is accepted: there is no allowlist.

Consumers then call `POST /anthropic/v1/messages`, `POST /openai/v1/chat/completions`,
or `POST /openai/v1/embeddings` with the virtual key as `authorization: Bearer ...`
or `x-api-key: ...`. To attribute calls to a run, add `x-sekisho-run-id: <run>`
(1-128 of `A-Z a-z 0-9 . _ : -`); it is stored on the ledger row and the audit
entry, and `GET /admin/usage?run_id=<run>` lists a run's calls (ADR 0014).

Every request needs a `model` string, or it gets `400 {"error":"invalid model"}`
before anything is sent upstream:

- Claude on Vertex (`format` `anthropic`, `auth_mode` `gcp_oauth`) puts the model
  in the URL, so it must be 1 to 128 characters from `A-Z a-z 0-9 . _ @ -`, such
  as `claude-sonnet-4-5@20250929`. A `/`, `?`, `#`, `%`, `:` or space is refused,
  and no GCP token is minted for the request.
- Every other upstream sends the model in the JSON body only, so it may be 1 to
  255 bytes of printable ASCII (`0x21` to `0x7E`, no spaces), such as
  `google/gemini-2.0-flash-001` or `ft:gpt-4o-mini-2024-07-18:org:custom:abc123`.

## Reporting (compliance evidence)

The read endpoints expose keys, usage, and audit. The three lists take the
admin token or, if set, the read-only `SEKISHO_READ_TOKEN`; verifying the audit
chain takes the admin token. They never return secrets or bodies (see
[ADR 0006](docs/adr/0006-read-api.md)):

```bash
curl -s "$BASE/admin/keys"  -H "authorization: Bearer $READ"
curl -s "$BASE/admin/usage?team=my-app&limit=100" -H "authorization: Bearer $READ"
curl -s "$BASE/admin/audit?event=request" -H "authorization: Bearer $ADMIN"

# Verify the tamper-evident audit hash chain (admin token only; it loads the
# whole chain, so do not poll it)
curl -s "$BASE/admin/audit/verify" -H "authorization: Bearer $ADMIN"
```
