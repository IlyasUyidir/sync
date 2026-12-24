#!/bin/sh
# Runs in the migrate service (make switch): puts a fresh copy of a scenario's checkpoint 0 in place of the database
# `sync`, making the checkpoint first when there is none (C14.20). Only over demo data: a company in live mode is refused.
# Usage: switch.sh scenario
set -eu

scenario=${1:?Usage: switch.sh scenario}
here=$(dirname "$0")
case "$scenario" in june | yearend) ;; *) echo "No scenario $scenario (june or yearend)"; exit 1 ;; esac

export PGHOST=${PGHOST:-db} PGUSER=postgres
PGPASSWORD=$(cat "${SYNC_SECRETS:-/run/secrets}/postgres_password")
export PGPASSWORD
run() { psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }

mode=$(run -d sync -c "SELECT c.mode FROM core.company c")
[ "$mode" = demo ] || { echo "This database holds no demo data: nothing was changed"; exit 1; }

if [ -z "$(run -d postgres -c "SELECT 1 FROM pg_database WHERE datname = 'sync_${scenario}_0'")" ]; then
  echo "Loading $scenario for the first time (kept for the next switch)"
  # beside `sync`, so a failure leaves it as it was
  run -d postgres -c 'SET client_min_messages = warning' -c 'DROP DATABASE IF EXISTS sync_load WITH (FORCE)' -c 'CREATE DATABASE sync_load'
  PGDATABASE=sync_load sh "$here/../migrate.sh" > /dev/null
  PGDATABASE=sync_load SYNC_CHECKPOINT=1 sh "$here/load.sh" "$scenario" > /dev/null
  run -d postgres -c 'DROP DATABASE sync_load WITH (FORCE)'
fi

run -d postgres -c 'DROP DATABASE sync WITH (FORCE)' -c "CREATE DATABASE sync TEMPLATE sync_${scenario}_0"
echo "Demo scenario $scenario in place, as it starts"
