# Build the prod release as a self-contained OCI image (deploy anywhere).
FROM erlang:29.2.1@sha256:21ba1edeafb3266afd5e0f95c30bcb41823e9767e8cf78053a7d1efb778baa90 AS build
WORKDIR /src
COPY rebar.config rebar.lock ./
RUN rebar3 as prod compile
COPY src ./src
COPY config ./config
COPY priv ./priv
RUN rebar3 as prod release

# Self-contained runtime (the release bundles ERTS). trixie-slim matches
# erlang:29's Debian release so the bundled ERTS finds a compatible glibc.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS runtime
# The pinned base can lag Debian's security fixes; take them at build time so
# the release's Trivy gate passes on what Debian has already fixed.
RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && apt-get install -y --no-install-recommends openssl libncurses6 ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --no-create-home --shell /usr/sbin/nologin sekisho
WORKDIR /app
COPY --from=build /src/_build/prod/rel/sekisho ./
COPY entrypoint.sh /app/entrypoint.sh
RUN chmod +x /app/entrypoint.sh
# The start script writes the configs it renders here, so the image runs with
# a read-only root filesystem and a writable /tmp. entrypoint.sh creates it
# mode 700: the rendered vm.args holds the distribution cookie.
ENV RELX_OUT_FILE_PATH=/tmp/sekisho ERL_CRASH_DUMP=/tmp/sekisho/erl_crash.dump
USER 10001
EXPOSE 8080
ENTRYPOINT ["/app/entrypoint.sh"]
