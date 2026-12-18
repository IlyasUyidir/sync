#!/bin/sh
# Moves the demo date forward, over the superuser connection (C14.7). Prints ok.
set -eu
PGUSER=postgres PGPASSWORD=$(cat "$SYNC_SECRETS/postgres_password") psql -X -q -At -v ON_ERROR_STOP=1 \
  -c "SELECT core.demo_set_today('$1'::date)" > /dev/null
echo ok
