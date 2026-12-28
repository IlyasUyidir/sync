#!/bin/sh
# P5.7, P5.10: puts a backup in place of the database `sync` (make restore). The private key comes on stdin and is never
# written. The backup is restored beside `sync` and compared with its manifest first, so a failure leaves `sync` as it was.
# Usage: restore.sh FILE   (FORCE=1: over books that hold something)
set -eu
umask 077
here=$(cd "$(dirname "$0")" && pwd)
export PGHOST="${PGHOST:-db}" PGUSER=postgres
PGPASSWORD=$(cat "${SYNC_SECRETS:-/run/secrets}/postgres_password")
export PGPASSWORD
target=${PGDATABASE:-sync} copy=${PGDATABASE:-sync}_restore file=$1 manifest=${1%.dump.age}.json
sql() { psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }
no() { echo "$1: nothing was changed"; exit 1; }

if [ "${FORCE:-}" != 1 ] && [ "$(sql -d "$target" -c "SELECT EXISTS (SELECT 1 FROM core.app_user u WHERE u.role <> 'system')")" = t ]; then
  no 'This database is in use (FORCE=1 replaces it, and all it holds is lost)'
fi
[ -f "$manifest" ] || no "Its manifest $(basename "$manifest") is not beside it"
[ "$(sha256sum < "$file" | cut -d ' ' -f 1)" = "$(jq -r .sha256 "$manifest")" ] || no 'The file is not the one its manifest describes'

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; sql -d postgres -c "SET client_min_messages = warning" -c "DROP DATABASE IF EXISTS $copy WITH (FORCE)" || true' EXIT
age -d -i - -o "$tmp/dump" "$file" || no 'This key does not open it'
sql -d postgres -c 'SET client_min_messages = warning' -c "DROP DATABASE IF EXISTS $copy WITH (FORCE)" -c "CREATE DATABASE $copy TEMPLATE template0"
pg_restore --exit-on-error -d "$copy" "$tmp/dump" || no 'It could not be restored'
[ "$(sql -d "$copy" -c 'SET ROLE sync_ops' -c 'SELECT bool_and(ok) FROM core.verify_integrity()')" = t ] || no 'Its chains are broken'
facts=$(sql -d "$copy" -f "$here/facts.sql")
[ "$(echo "$facts" | jq -cS .)" = "$(jq -cS '{books, heads, entries, trial_balance, closed_years}' "$manifest")" ] || no 'It differs from its manifest'

# both names change together or not at all, and the books replaced go last
old=${target}_replaced
sql -d postgres -c 'SET client_min_messages = warning' -c "DROP DATABASE IF EXISTS $old WITH (FORCE)" \
  -c "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE datname = '$target'" > /dev/null
sql -d postgres -c "BEGIN; ALTER DATABASE $target RENAME TO $old; ALTER DATABASE $copy RENAME TO $target; COMMIT" || no 'It could not take its place'
sql -d postgres -c "DROP DATABASE $old WITH (FORCE)" || true
echo "Restored $(basename "$file"): $(echo "$facts" | jq -r .entries) entries, both chains as in its manifest"
