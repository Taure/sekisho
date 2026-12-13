#!/bin/sh
set -e

# The Nova listener binds $PORT (default 8080) via config/prod_sys.config.src;
# relx substitutes ${VAR} in the .src config at boot. Provide the DB via
# SEKISHO_DB_* and the secrets SEKISHO_MASTER_KEY + SEKISHO_ADMIN_TOKEN.
: "${PORT:=8080}"
export PORT
export RELX_REPLACE_OS_VARS=true

# The distribution cookie lets whoever holds it run code on the node. Without
# RELEASE_COOKIE the node gets a random one, so `bin/sekisho eval` needs
# RELEASE_COOKIE set in the container's environment.
if [ -z "${RELEASE_COOKIE:-}" ]; then
    RELEASE_COOKIE=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
fi
export RELEASE_COOKIE
# epmd, started by the node, listens on loopback only.
export ERL_EPMD_ADDRESS=127.0.0.1

exec /app/bin/sekisho foreground
