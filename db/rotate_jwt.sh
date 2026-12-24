#!/bin/sh
# Runs in the migrate service (make rotate-jwt): the new JWT key, on stdin, into the database (C1.52).
set -eu

export PGHOST="${PGHOST:-db}" PGUSER=postgres PGDATABASE="${PGDATABASE:-sync}"
PGPASSWORD=$(cat "${SYNC_SECRETS:-/run/secrets}/postgres_password")
SYNC_NEW_JWT=$(cat)
export PGPASSWORD SYNC_NEW_JWT

psql -X -q -At -v ON_ERROR_STOP=1 <<'SQL'
\set jwt `printf '%s' "$SYNC_NEW_JWT"`
UPDATE core.jwt_key SET secret = convert_to(:'jwt', 'UTF8') WHERE id = 1 AND length(:'jwt') >= 64 RETURNING 'JWT key changed' AS said \gset
\echo :said
SQL
