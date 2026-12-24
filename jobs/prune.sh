#!/bin/sh
# P5.4: of the books named, keeps the newest backup of each of the last 14 days, 8 weeks and 24 months that have one, and
# every year-end one (P5.5). Prints how many it deleted. Usage: prune.sh BOOKS
set -eu
cd "${SYNC_BACKUPS:-/backups}"
rm -f .sync-"$1"-*.part

ls | grep -E "^sync-$1-[0-9]{8}T[0-9]{6}Z.*\.dump\.age$" | sort -r | while read -r f; do
  day=${f#"sync-$1-"}
  day=${day%%T*}
  iso=$(echo "$day" | sed 's/\(....\)\(..\)\(..\)/\1-\2-\3/')
  echo "$f $day $(date -u -d "$iso" +%G%V) ${day%??}"
done | awk '
  function first(of, key, most) { if ((of, key) in seen || n[of] >= most) return 0; seen[of, key]; n[of]++; return 1 }
  { kept = first("day", $2, 14); kept = first("week", $3, 8) || kept; kept = first("month", $4, 24) || kept }
  !kept && $1 !~ /-yearend-/ { print $1 }' | {
  n=0
  while read -r f; do rm -f "$f" "${f%.dump.age}.json"; n=$((n + 1)); done
  echo "$n"
}
