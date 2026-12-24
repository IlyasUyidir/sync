#!/bin/sh
# Runs in the migrate service (make demo): loads a demo scenario into the database `sync` (C14).
# The superuser connection only starts demo mode, adds the demo sysadmin and moves the demo date (C14.7, C14.19);
# every other step runs as `authenticator`, in the demo users' sessions (C14.5, C14.6).
# Usage: load.sh [scenario]   (default: june). With SYNC_CHECKPOINT=1, the loaded database is also kept as the template
# database sync_<scenario>_0 (C14.19); nothing else may be connected to `sync` then.
set -eu

scenario=${1:-june}
here=$(dirname "$0")
case "$scenario" in june | yearend) ;; *) echo "No scenario $scenario (june or yearend)"; exit 1 ;; esac
case "${SYNC_CHECKPOINT:-}" in
  '' | 1) ;;
  *) echo "Only checkpoint 0 (CHECKPOINT=1) exists until the demo steps are scripted"; exit 1 ;;
esac

export PGHOST=${PGHOST:-db} PGDATABASE=${PGDATABASE:-sync}
secrets=${SYNC_SECRETS:-/run/secrets}
export SYNC_SECRETS="$secrets"

# a temporary password for the demo sysadmin, used once: the admin changes it at the first sign-in
boot=$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')

PGUSER=postgres PGPASSWORD=$(cat "$secrets/postgres_password") psql -X -q -At -v ON_ERROR_STOP=1 \
  -v boot="$boot" -f "$here/start.sql" > /dev/null

PGUSER=authenticator PGPASSWORD=$(cat "$secrets/authenticator_password") psql -X -q -At -v ON_ERROR_STOP=1 \
  -v boot="$boot" -v here="$here" -f "$here/lib.sql" -f "$here/$scenario.sql" > /dev/null

PGUSER=postgres PGPASSWORD=$(cat "$secrets/postgres_password") psql -X -q -At -v ON_ERROR_STOP=1 -f "$here/check.sql"

if [ "${SYNC_CHECKPOINT:-}" = 1 ]; then
  PGUSER=postgres PGPASSWORD=$(cat "$secrets/postgres_password") psql -X -q -At -v ON_ERROR_STOP=1 -d postgres \
    -c 'SET client_min_messages = warning' -c "DROP DATABASE IF EXISTS sync_${scenario}_0" -c "CREATE DATABASE sync_${scenario}_0 TEMPLATE $PGDATABASE"
  echo "Checkpoint sync_${scenario}_0 kept"
fi

echo "Demo scenario $scenario loaded"
