#!/bin/sh
# Runs in the migrate service (make admin): adds the first sysadmin of a new installation (C2.18).
# The email and name come from SYNC_ADMIN_EMAIL and SYNC_ADMIN_NAME, the temporary password from SYNC_ADMIN_PASSWORD;
# none of them is ever on a command line.
set -eu

export PGHOST=db PGUSER=postgres PGDATABASE="${PGDATABASE:-sync}"
PGPASSWORD=$(cat /run/secrets/postgres_password)
export PGPASSWORD

psql -X -q -At -v ON_ERROR_STOP=1 <<'SQL'
\set VERBOSITY terse
\set email `printf '%s' "$SYNC_ADMIN_EMAIL"`
\set name `printf '%s' "$SYNC_ADMIN_NAME"`
\set pw `printf '%s' "$SYNC_ADMIN_PASSWORD"`
SELECT format('Sysadmin %s added; sign in and change the temporary password', :'email')
 WHERE core.sysadmin_bootstrap(:'email', :'name', :'pw') IS NOT NULL;
SQL
