#!/bin/sh
# P5.6: restores a dump into a database of its own and compares what it holds with the facts of its manifest.
# Usage: restore_test.sh DUMP FACTS
. "$(dirname "$0")/lib.sh"
begin restore_test
copy=${PGDATABASE}_restore_test
gone() { as_backup sql -d postgres -c 'SET client_min_messages = warning' -c "DROP DATABASE IF EXISTS $copy WITH (FORCE)"; }

gone
as_backup sql -d postgres -c "CREATE DATABASE $copy TEMPLATE template0"
trap 's=$?; gone || true; ended $s' EXIT
as_backup pg_restore --exit-on-error --no-owner --no-acl -d "$copy" "$1" || fail 'The backup could not be restored'
# C12.17: the check answers the jobs' own login
as_backup sql -d "$copy" -c 'GRANT USAGE ON SCHEMA core TO sync_ops'
[ "$(PGOPTIONS='-c statement_timeout=0' as_ops sql -d "$copy" -c 'SELECT bool_and(ok) FROM core.verify_integrity()')" = t ] || fail 'The restored chains are broken'
facts=$(as_backup sql -d "$copy" -f "$here/facts.sql")
[ "$(echo "$facts" | jq -cS .)" = "$(echo "$2" | jq -cS .)" ] || fail 'The restored books differ from the manifest'
finish "$(echo "$facts" | jq -c '{entries, heads}')" 'Restore test passed'
