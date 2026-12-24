#!/bin/sh
# P6.8: what ops.purge() deletes, and the log files of the database last written over 90 days ago.
. "$(dirname "$0")/lib.sh"
begin purge
rows=$(as_ops sql -c 'SELECT ops.purge()')
old=$(find "${SYNC_DB_LOGS:-/var/log/sync}" -type f -mtime +90) || fail 'The old log files could not be listed'
files=0
for f in $old; do
  rm -f "$f"
  files=$((files + 1))
done
finish "$(echo "$rows" | jq -c --argjson files "$files" '. + {files: $files}')"
