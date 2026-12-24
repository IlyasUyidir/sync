-- P5.1, P5.7: the dump and its facts, from one snapshot. SYNC_DUMP: the file to write; `out`: where the facts go.
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT pg_export_snapshot() AS snapshot \gset
\setenv SYNC_SNAPSHOT :snapshot
\! pg_dump --format=custom --snapshot="$SYNC_SNAPSHOT" --exclude-table-data=core.jwt_key --file="$SYNC_DUMP"
\if :SHELL_ERROR
DO $$ BEGIN RAISE EXCEPTION 'pg_dump failed'; END $$;
\endif
\o :out
\ir facts.sql
\o
COMMIT;
