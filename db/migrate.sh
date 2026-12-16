#!/bin/sh
# Runs in the migrate service: applies the migrations, then writes what comes
# from the secret files. Safe to run again. PGDATABASE names another database (make test).
# SYNC_CORE=1 applies the core migrations only (make test-core, C16-3).
set -eu

export PGHOST=db PGUSER=postgres PGDATABASE="${PGDATABASE:-sync}"
PGPASSWORD=$(cat /run/secrets/postgres_password)
export PGPASSWORD
export DATABASE_URL="postgres://$PGUSER:$PGPASSWORD@$PGHOST:5432/$PGDATABASE?sslmode=disable"

dir=/db/migrations
if [ "${SYNC_CORE:-}" = 1 ]; then
  dir=$(mktemp -d)
  cp /db/migrations/*_roles_extensions.sql /db/migrations/*_core_*.sql /db/migrations/*_ops.sql /db/migrations/*_ref_*.sql "$dir"
fi
dbmate --migrations-dir "$dir" --no-dump-schema up
dbmate --migrations-dir "$dir" status --exit-code --quiet

psql -X -q -v ON_ERROR_STOP=1 <<'SQL'
\set authenticator `cat /run/secrets/authenticator_password`
\set ops `cat /run/secrets/sync_ops_password`
\set backup `cat /run/secrets/sync_backup_password`
\set jwt `cat /run/secrets/jwt_secret`

BEGIN;
ALTER ROLE authenticator PASSWORD :'authenticator';
ALTER ROLE sync_ops      PASSWORD :'ops';
ALTER ROLE sync_backup   PASSWORD :'backup';

-- C1.19
SET LOCAL ROLE sync_owner;
INSERT INTO core.jwt_key (id, secret) VALUES (1, convert_to(:'jwt', 'UTF8')) ON CONFLICT DO NOTHING;
COMMIT;
SQL

psql -X -At <<'SQL'
SELECT format('Database %s ready: %s migrations, %s tables, %s functions', current_database(),
  (SELECT count(*) FROM public.schema_migrations),
  (SELECT count(*) FROM pg_tables WHERE schemaname = 'core'),
  (SELECT count(*) FROM pg_proc WHERE pronamespace = 'core'::regnamespace));
SQL
