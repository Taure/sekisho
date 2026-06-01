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

## Dependency advisories

CI runs `rebar3 audit` and fails on any advisory of severity `low` or higher.
Advisories that have no upstream fix and do not apply to sekisho are listed here
and skipped via the `audit-ignores` CI input. Each entry is revisited when an
upstream fix ships.

None currently.
</content>
