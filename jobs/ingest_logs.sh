#!/bin/sh
# P6.3 to P6.6: the new lines of the database's and the edge's logs into ops.tech_log, each file from where the last run
# stopped. On books with no cursor yet it starts from the end of the files: what they hold was written for other books.
. "$(dirname "$0")/lib.sh"
begin log_ingest
most=4194304
db=${SYNC_DB_LOGS:-/var/log/sync} edge=${SYNC_EDGE_LOGS:-/var/log/edge}

as_ops sql -F ' ' -c 'SELECT inode, "offset", file FROM ops.log_cursor' > "$tmp/before"
: > "$tmp/rows"
: > "$tmp/after"

for f in "$db"/*.json "$edge"/*.json; do
  [ -f "$f" ] || continue
  inode=$(stat -c %i "$f") size=$(stat -c %s "$f")
  if [ ! -s "$tmp/before" ]; then
    echo "$f $inode $size" >> "$tmp/after"
    continue
  fi
  # its own cursor; or that of the live file it was until the edge rolled it, now another file under that name
  live=$edge/$(basename "$f" | sed 's/-[0-9]\{4\}-[0-9]\{2\}-.*/.json/')
  from=$(awk -v f="$f" -v i="$inode" -v live="$live" '$3 == f { own = 1; if ($1 == i) at = $2 } $3 == live && f != live && $1 == i { was = $2 }
    END { print own ? at + 0 : was + 0 }' "$tmp/before")
  [ "$from" -le "$size" ] || from=0

  tail -c +$((from + 1)) "$f" | head -c "$most" > "$tmp/chunk"
  got=$(stat -c %s "$tmp/chunk")
  # a line still being written waits for the next run; one longer than a whole chunk is passed over
  if [ "$got" -gt 0 ] && [ "$(tail -c 1 "$tmp/chunk" | od -An -tx1 | tr -d ' \n')" != 0a ]; then
    sed '$d' "$tmp/chunk" > "$tmp/whole"
    [ -s "$tmp/whole" ] || [ "$got" -lt "$most" ] || : > "$tmp/chunk"
    [ ! -s "$tmp/chunk" ] || { mv "$tmp/whole" "$tmp/chunk"; got=$(stat -c %s "$tmp/chunk"); }
  fi
  jq -Rc -f "$here/log_line.jq" "$tmp/chunk" >> "$tmp/rows"
  echo "$f $inode $((from + got))" >> "$tmp/after"
done

as_ops sql -v rows="$tmp/rows" -v after="$tmp/after" -f "$here/ingest.sql" || fail 'The log lines could not be written'
finish "$(jq -cn --argjson n "$(wc -l < "$tmp/rows")" '{rows: $n}')"
touch "$work/alive"
