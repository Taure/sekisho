# 16. Outbound calls through an HTTP proxy

Date: 2026-12-13

## Status

Proposed.

## Context

Some deployments allow no direct outbound traffic: every connection to the
internet goes through an HTTP proxy that only lets allow-listed hosts through.
sekisho calls its upstreams (and Google's token endpoint) with `httpc` and had no
way to use such a proxy, so in those deployments it could not reach a provider at
all.

## Decision

- sekisho makes every outbound call (upstreams and Google's token endpoint)
  through `sekisho_http:request/3`, on its own `httpc` profile. A supervised
  process owns the profile and is linked to its manager, so if either dies the
  supervisor starts both again with the proxy applied. A call made while the
  profile restarts fails; it never goes out unproxied. (`httpc:set_options/1` on
  the default profile would be lost silently when its manager restarted.)
- At boot sekisho reads `HTTPS_PROXY` (or `https_proxy`) and `NO_PROXY` (or
  `no_proxy`). Unset or empty means direct connections, as before.
- `HTTP_PROXY` is not read. Every outbound call is HTTPS (ADR 0013 requires https
  upstreams), and `httpc` would send HTTPS through its plain-http proxy setting
  when no HTTPS proxy is set, which is not what the variable means elsewhere.
- A proxy is `http://host:port`, optionally with a trailing `/`, where the host is
  a name or an IPv4 address. Credentials, a path, a query, another scheme, an IPv6
  host or a missing port are refused, and so is the boot (`proxy_unusable`,
  naming the variable, never the value): a credential in an environment variable
  ends up in crash reports.
- HTTPS upstreams are reached through a `CONNECT` tunnel, which carries only the
  target host and port. TLS to the upstream still verifies its certificate and
  host name (`sekisho_http:ssl_opts/0`): the proxy sees the host name, never the
  credential or the body. A test checks the credential is absent from what the
  proxy receives.
- Through a proxy, only an `https` URL whose host is a DNS name is sent. `httpc`
  sends SNI only for such a host; for an IP address or a name with a trailing dot
  it sends none, and the certificate is then checked against the proxy's
  address, so whoever holds a certificate for that address could read the
  credential. Such an upstream fails with `502` unless its host is listed exactly
  in `NO_PROXY`, which sends it direct.
- `NO_PROXY` is a comma-separated list, as `httpc` matches it: a host name
  matches exactly, `.domain` matches the domain's subdomains but not the domain
  itself, and an IP address matches as a prefix (`10.43.0.1` also matches
  `10.43.0.12`). Any other entry (`*`, a CIDR range, `host:port`) refuses the
  boot, since `httpc` would silently match nothing with it.

## Consequences

- sekisho can run where a proxy is the only way out, and the proxy's log records
  which provider hosts it reached.
- Proxy authentication is not supported. Add it, with the credential read from a
  file, if a deployment needs it.
- Upstreams given by IP address cannot be reached through a proxy. Upstreams are
  host names in practice.
- `NO_PROXY` values copied from other tools may need rewriting: CIDR ranges and
  `*` are refused.
