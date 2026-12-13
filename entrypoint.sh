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
case "$RELEASE_COOKIE" in
'' | *[!0-9A-Za-z_]*)
    echo "RELEASE_COOKIE must match [0-9A-Za-z_]+" >&2
    exit 1
    ;;
esac
if [ "${#RELEASE_COOKIE}" -lt 32 ]; then
    echo "RELEASE_COOKIE must be at least 32 characters" >&2
    exit 1
fi
export RELEASE_COOKIE
# epmd, started by the node, listens on loopback only.
export ERL_EPMD_ADDRESS=127.0.0.1

# The rendered vm.args holds the cookie and a crash dump holds secrets, so both
# go in a directory only this user can read.
umask 077
out=${RELX_OUT_FILE_PATH:-/tmp/sekisho}
mkdir -p "$out"
if [ -L "$out" ] || [ ! -d "$out" ] || [ "$(stat -c %u "$out")" != "$(id -u)" ]; then
    echo "refusing $out: not a directory owned by this user" >&2
    exit 1
fi
chmod 700 "$out"
export RELX_OUT_FILE_PATH="$out"
export ERL_CRASH_DUMP="$out/erl_crash.dump"

exec /app/bin/sekisho foreground
