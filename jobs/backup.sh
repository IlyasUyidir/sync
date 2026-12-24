#!/bin/sh
# P5.1, P5.10: dump, manifest, encrypted file, pruning. `backup.sh test` restores the dump too, before deleting it (P5.6).
. "$(dirname "$0")/lib.sh"
begin backup

key=$secrets/backup_age_pub
[ -s "$key" ] || fail 'No backup key yet: run make backup-key'

SYNC_DUMP=$tmp/dump as_backup sql -v out="$tmp/facts.json" -f "$here/dump.sql" || fail 'The dump failed'
facts=$(cat "$tmp/facts.json")

# P5.5: the years closed since the last backup kept for a year-end, as the books' own rows say
years=$(as_ops sql -v facts="$facts" <<'SQL'
SELECT coalesce(json_agg(y), '[]') FROM json_array_elements_text(:'facts'::json -> 'closed_years') y
 WHERE NOT EXISTS (SELECT 1 FROM ops.job_run j WHERE j.job = 'backup' AND j.status = 'ok' AND j.detail -> 'year_ends' ? y);
SQL
)
end=$(echo "$years" | jq -r 'if . == [] then "" else "-yearend-" + (map(gsub("[^0-9A-Za-z]"; "-")) | join("-")) end')
books=$(echo "$facts" | jq -r .books)
name=sync-$books-$(date -u +%Y%m%dT%H%M%SZ)$end

# written beside, then renamed: a file with its final name is whole
age -R "$key" -o "$backups/.$name.part" "$tmp/dump" || fail 'The dump could not be encrypted'
jq -n --arg name "$name.dump.age" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson size "$(stat -c %s "$backups/.$name.part")" \
  --arg sha256 "$(sha256sum < "$backups/.$name.part" | cut -d ' ' -f 1)" --argjson facts "$facts" --argjson years "$years" \
  '{name: $name, at: $at, size: $size, sha256: $sha256} + $facts + {year_ends: $years}' > "$backups/$name.json" || fail 'The backup could not be written'
mv "$backups/.$name.part" "$backups/$name.dump.age"

pruned=$(sh "$here/prune.sh" "$books")
finish "$(jq -c --argjson pruned "$pruned" '{name, size, entries, year_ends, heads} + {pruned: $pruned}' "$backups/$name.json")" "Backup $name.dump.age written"

[ "${1:-}" != test ] || sh "$here/restore_test.sh" "$tmp/dump" "$facts"
