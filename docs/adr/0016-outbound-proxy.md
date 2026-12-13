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

- At boot, sekisho reads `HTTPS_PROXY` (or `https_proxy`) and `NO_PROXY`, and
  sets `httpc`'s `https_proxy` option for the default profile every outbound
  call uses. Unset or empty means direct connections, as before.
- `HTTP_PROXY` is not read. Every outbound call is HTTPS (ADR 0013 requires https
  upstreams), and `httpc` would send HTTPS through its plain-http proxy setting
  when no HTTPS proxy is set, which is not what the variable means elsewhere.
- A proxy is `http://host:port`, optionally with a trailing `/`. HTTPS upstreams
  are reached through a `CONNECT` tunnel, and TLS to the upstream still verifies
  the upstream's certificate and host name (`sekisho_http:ssl_opts/0`): the proxy
  sees the host name, never the credential or the body.
- Credentials in the proxy URL, a path, a query, another scheme or a missing port
  are refused, and so is the boot (`proxy_unusable`, naming the variable, never
  the value): a credential in an environment variable ends up in crash reports.
- `NO_PROXY` is a comma-separated list of hosts; an entry starting with `.`
  matches the domain's subdomains.

## Consequences

- sekisho can run where a proxy is the only way out, and the proxy's log records
  which provider hosts it reached.
- Proxy authentication is not supported. Add it, with the credential read from a
  file, if a deployment needs it.
- The settings apply to the whole node's default `httpc` profile, which only
  sekisho uses.
