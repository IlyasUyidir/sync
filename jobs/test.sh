#!/bin/sh
# The tests of the jobs (make test, or make test FILE=jobs), each on a copy of the migrated test database and in folders of
# its own: the scripts run as the service runs them.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
export PGHOST="${PGHOST:-db}" SYNC_SECRETS="${SYNC_SECRETS:-/run/secrets}"
top=$(mktemp -d)
total=0 failed=0

root() { PGUSER=postgres PGPASSWORD=$(cat "$SYNC_SECRETS/postgres_password") PGOPTIONS='-c client_min_messages=warning' psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }
q() { root -d "$PGDATABASE" -c "$1"; }
job() { sh "$here/$1.sh" ${2:-} >> "$dir/out" 2>&1; }
last() { q "SELECT status || ' ' || coalesce(detail ->> 'error', '') FROM ops.job_run WHERE job = '$1' ORDER BY id DESC LIMIT 1"; }
# an entry of that day, validated: one more link in each chain
post() { q "SELECT t.posted('$1', $2)" > /dev/null; }
facts() { root -d "$PGDATABASE" -f "$here/facts.sql"; }
backup_name() { ls "$SYNC_BACKUPS" | grep 'dump.age$' | tail -n 1; }

is() { [ "$1" = "$2" ] || printf '      %s\n        have: %s\n        want: %s\n' "$3" "$1" "$2" >> "$dir/why"; }

# run 'ID what it shows' FUNCTION
run() {
  export PGDATABASE=sync_test_jobs
  dir=$(mktemp -d "$top/XXXXXX")
  export SYNC_BACKUPS="$dir/backups" SYNC_WORK="$dir/work" SYNC_DB_LOGS="$dir/db" SYNC_EDGE_LOGS="$dir/edge"
  mkdir "$SYNC_BACKUPS" "$SYNC_DB_LOGS" "$SYNC_EDGE_LOGS"
  SYNC_SECRETS_OF_RUN=$SYNC_SECRETS
  mkdir "$dir/secrets"
  cp "$SYNC_SECRETS"/*_password "$dir/secrets/"
  age-keygen -o "$dir/key" 2> /dev/null
  sed -n 's/^# public key: //p' "$dir/key" > "$dir/secrets/backup_age_pub"
  SYNC_SECRETS=$dir/secrets
  root -d postgres -c "DROP DATABASE IF EXISTS sync_test_jobs WITH (FORCE)" -c "CREATE DATABASE sync_test_jobs TEMPLATE sync_test"
  [ -n "$(q "SELECT to_regnamespace('t')")" ] || root -d sync_test_jobs -o /dev/null -f "${SYNC_TESTS:-/tests}/setup.sql"
  # what only the database tests need, and only a superuser restores
  q 'DROP EXTENSION IF EXISTS pgtap CASCADE; DROP EXTENSION IF EXISTS dblink CASCADE'
  set +e
  (set -e; "$2")
  [ $? -eq 0 ] || { echo '      stopped before its end:'; tail -n 5 "$dir/out"; } >> "$dir/why"
  set -e
  SYNC_SECRETS=$SYNC_SECRETS_OF_RUN
  total=$((total + 1))
  if [ ! -e "$dir/why" ]; then echo "  ok    $1"; else echo "  FAIL  $1"; cat "$dir/why"; failed=$((failed + 1)); fi
}

restored() {
  post 2025-06-10 300
  job backup
  before=$(cat "$SYNC_BACKUPS"/*.json | jq -cS '{heads, entries, trial_balance}')
  post 2025-06-11 45
  f=$SYNC_BACKUPS/$(backup_name)
  if sh "$here/restore.sh" "$f" < "$dir/key" >> "$dir/out" 2>&1; then is over refused 'books in use, without FORCE'; fi
  FORCE=1 sh "$here/restore.sh" "$f" < "$dir/key" >> "$dir/out" 2>&1
  is "$(facts | jq -cS '{heads, entries, trial_balance}')" "$before" 'the books of the backup'
  is "$(q 'SELECT count(*) FROM core.jwt_key')" 0 'the JWT key is left for migrate'
}

damaged() {
  post 2025-06-10 300
  sql_facts=$(facts)
  SYNC_DUMP=$dir/dump PGUSER=postgres PGPASSWORD=$(cat "$SYNC_SECRETS/postgres_password") psql -X -q -At -v ON_ERROR_STOP=1 -v out="$dir/facts" -f "$here/dump.sql"
  sh "$here/restore_test.sh" "$dir/dump" "$sql_facts" >> "$dir/out" 2>&1
  is "$(last restore_test)" 'ok ' 'a whole dump'
  head -c $(($(stat -c %s "$dir/dump") / 2)) "$dir/dump" > "$dir/short"
  if sh "$here/restore_test.sh" "$dir/short" "$sql_facts" >> "$dir/out" 2>&1; then is ok failed 'half a dump'; fi
  is "$(last restore_test)" 'failed The backup could not be restored' 'half a dump'
  if sh "$here/restore_test.sh" "$dir/dump" "$(echo "$sql_facts" | jq -c '.entries += 1')" >> "$dir/out" 2>&1; then is ok failed 'another manifest'; fi
  is "$(last restore_test)" 'failed The restored books differ from the manifest' 'another manifest'
  is "$(q "SELECT t.must('admin', 'SELECT home.admin_summary()')::jsonb #>> '{restore_test,status}'")" failed 'the Sysadmin home shows it'
  is "$(root -d postgres -c "SELECT count(*) FROM pg_database WHERE datname = 'sync_test_jobs_restore_test'")" 0 'no copy stays'
}

pruned() {
  day=0
  while [ $day -lt 800 ]; do
    d=$(date -u -d "@$((1767225600 - day * 86400))" +%Y%m%d)
    : > "$SYNC_BACKUPS/sync-aaaaaaaa-${d}T003000Z.dump.age"
    : > "$SYNC_BACKUPS/sync-aaaaaaaa-${d}T003000Z.json"
    day=$((day + 1))
  done
  : > "$SYNC_BACKUPS/sync-aaaaaaaa-20260101T120000Z.dump.age"
  : > "$SYNC_BACKUPS/sync-aaaaaaaa-20200105T003000Z-yearend-2019.dump.age"
  : > "$SYNC_BACKUPS/sync-bbbbbbbb-20200105T003000Z.dump.age"
  sh "$here/prune.sh" aaaaaaaa > "$dir/n"
  kept=$(ls "$SYNC_BACKUPS" | grep 'dump.age$')
  is "$(echo "$kept" | grep -c aaaaaaaa-202512)" 15 'December: its last 13 days, and the last of two weeks before'
  is "$(echo "$kept" | grep -c 'aaaaaaaa-20260101')" 1 'one a day, the newest'
  is "$(echo "$kept" | grep -c 'aaaaaaaa-20260101T12')" 1 'of the first of January, noon'
  is "$(echo "$kept" | grep 'aaaaaaaa-2' | cut -d - -f 3 | cut -c 1-6 | sort -u | wc -l | tr -d ' ')" 25 '24 months, and the year-end one'
  is "$(echo "$kept" | grep -c yearend-2019)" 1 'the year-end backup stays'
  is "$(echo "$kept" | grep -c bbbbbbbb)" 1 'the backups of other books are not touched'
  is "$(ls "$SYNC_BACKUPS" | grep -c 'json$')" "$(($(echo "$kept" | wc -l) - 3))" 'each manifest goes with its dump'
}

secretless() {
  q "INSERT INTO core.jwt_key (id, secret) VALUES (1, convert_to(repeat('5ec7e7', 11), 'UTF8')) ON CONFLICT (id) DO UPDATE SET secret = excluded.secret"
  post 2025-06-10 300
  job backup
  is "$(last backup)" 'ok ' 'row security forced on every table'
  age -d -i "$dir/key" -o "$dir/dump" "$SYNC_BACKUPS/$(backup_name)"
  pg_restore -f "$dir/plain" "$dir/dump"
  is "$(grep -c '5ec7e75ec7e7\|356563376537356563376537' "$dir/plain" || true)" 0 'no JWT key in it'
  is "$(sed -n '/^COPY core.entry_line /,/^\\\./p' "$dir/plain" | grep -c 300.00)" 2 'the books are'
}

older() {
  post 2025-06-10 300
  job backup
  first=$(backup_name)
  heads=$(jq -cS .heads "$SYNC_BACKUPS/${first%.dump.age}.json")
  post 2025-06-11 45
  sleep 1
  job backup
  is "$(ls "$SYNC_BACKUPS" | grep -c 'dump.age$')" 1 'one a day'
  # pruning kept the later one of the day: the first again, as copied off the machine
  sleep 1
  job backup
  f=$(backup_name) kept=$(jq -cS .heads "$SYNC_BACKUPS/$(backup_name | sed 's/\.dump\.age$//').json")
  post 2025-06-12 7
  FORCE=1 sh "$here/restore.sh" "$SYNC_BACKUPS/$f" < "$dir/key" >> "$dir/out" 2>&1
  is "$(facts | jq -cS .heads)" "$kept" 'its own heads, not the later ones'
  [ "$kept" != "$heads" ] || is same other 'the second backup holds more'
}

sealed() {
  post 2025-06-10 300
  job backup test
  f=$SYNC_BACKUPS/$(backup_name)
  if pg_restore -l "$f" > /dev/null 2>&1; then is readable encrypted 'without the key'; fi
  age-keygen -o "$dir/other" 2> /dev/null
  if FORCE=1 sh "$here/restore.sh" "$f" < "$dir/other" >> "$dir/out" 2>&1; then is opened refused 'another key'; fi
  is "$(q 'SELECT count(*) FROM core.entry')" 1 'which changes nothing'
  FORCE=1 sh "$here/restore.sh" "$f" < "$dir/key" >> "$dir/out" 2>&1
  is "$(facts | jq -cS '{heads, trial_balance}')" "$(jq -cS '{heads, trial_balance}' "${f%.dump.age}.json")" 'the right one: the books of its manifest'
  is "$(ls -A "$SYNC_BACKUPS" | grep -vc 'dump.age$\|json$' || true)" 0 'no other file on the volume'
  is "$(find "$SYNC_WORK" -name 'dump*' | wc -l | tr -d ' ')" 0 'no dump left behind'
  is "$(stat -c %a "$f")" 600 'its mode'
  : > "$dir/secrets/backup_age_pub"
  if job backup; then is ok failed 'without a key'; fi
  is "$(last backup)" 'failed No backup key yet: run make backup-key' 'no key: said, and no dump'
}

held() {
  post 2025-06-10 300
  job backup
  post 2025-06-11 45
  want=$(facts)
  # someone stays connected to the copy, so its name cannot change
  mkdir "$dir/bin"
  printf '#!/bin/sh\n%s "$@" || exit\nPGUSER=postgres psql -X -q -d sync_test_jobs_restore -c "SELECT pg_sleep(60)" > /dev/null 2>&1 &\nsleep 1\n' "$(command -v pg_restore)" > "$dir/bin/pg_restore"
  chmod +x "$dir/bin/pg_restore"
  if PATH="$dir/bin:$PATH" FORCE=1 sh "$here/restore.sh" "$SYNC_BACKUPS/$(backup_name)" < "$dir/key" >> "$dir/out" 2>&1; then is restored refused 'the copy is held'; fi
  is "$(facts)" "$want" 'the books are the ones before'
  is "$(root -d postgres -c "SELECT count(*) FROM pg_database WHERE datname LIKE 'sync_test_jobs\_%'")" 0 'and no other database stays'
}

heads_kept() {
  post 2025-06-10 300
  want=$(q "SELECT json_build_object('audit', (SELECT json_build_array(id, encode(hash, 'hex')) FROM core.audit_log ORDER BY id DESC LIMIT 1),
    'ledger', (SELECT json_build_array(id, encode(hash, 'hex')) FROM core.entry_seal ORDER BY id DESC LIMIT 1))" | jq -cS .)
  job backup
  is "$(jq -cS .heads "$SYNC_BACKUPS"/*.json)" "$want" 'the manifest'
  is "$(q "SELECT detail -> 'heads' FROM ops.job_run WHERE job = 'backup'" | jq -cS .)" "$want" 'the run'
  is "$(jq -r .sha256 "$SYNC_BACKUPS"/*.json)" "$(sha256sum < "$SYNC_BACKUPS/$(backup_name)" | cut -d ' ' -f 1)" 'the file it describes'
}

year_end() {
  q "UPDATE core.fiscal_year SET status = 'closed', closed_at = now(), closed_by = t.uid('ilyas') WHERE label = (SELECT label FROM core.fiscal_year ORDER BY starts_on LIMIT 1)" ||
    q "SET session_replication_role = replica; UPDATE core.fiscal_year SET status = 'closed' WHERE id = (SELECT id FROM core.fiscal_year ORDER BY starts_on LIMIT 1)"
  job backup
  is "$(backup_name | grep -c -- -yearend-)" 1 'the first backup after a year closes'
  sleep 1
  job backup
  is "$(ls "$SYNC_BACKUPS" | grep -c -- '-yearend-.*age$')" 1 'the next one is a daily one'
  is "$(ls "$SYNC_BACKUPS" | grep -c 'age$')" 2 'which does not replace it'
}

edge_line() {
  job ingest_logs
  : > "$SYNC_DB_LOGS/postgresql-1.json"
  job ingest_logs
  # as Caddy 2.11 writes it, before the edge's own filter
  cat > "$SYNC_EDGE_LOGS/access.json" <<'L'
{"level":"info","ts":1798122965.1984508,"logger":"http.log.access.log0","msg":"handled request","request":{"remote_ip":"192.0.2.7","remote_port":"44658","client_ip":"192.0.2.7","proto":"HTTP/2.0","method":"GET","host":"localhost","uri":"/api/user_directory?email=eq.x","headers":{"Authorization":["Bearer abc"]}},"bytes_read":0,"duration":0.005677899,"size":88,"status":403}
not a line of JSON
{"level":"error","ts":1798122966.5,"logger":"http.log.error","msg":"dial","error":"GET http://api:3000/x?email=eq.x: refused"}
L
  printf '%s' '{"level":"info","ts":1798122967,"msg":"half' >> "$SYNC_EDGE_LOGS/access.json"
  job ingest_logs
  is "$(q "SELECT concat_ws(' ', http_method, http_path, http_status, duration_ms, ip, level) FROM ops.tech_log WHERE source = 'caddy' ORDER BY id LIMIT 1")" \
    'GET /api/user_directory 403 6 192.0.2.7 info' 'its path without its query string'
  is "$(q "SELECT count(*) FROM ops.tech_log t WHERE t::text ~ 'eq.x|Bearer'")" 0 'nowhere else either'
  is "$(q "SELECT count(*) FROM ops.tech_log WHERE source = 'caddy'")" 2 'a line cut short waits'
  # the edge rolls its file: the rest of the old one, then the new one from its start
  printf '%s\n' ' line"}' >> "$SYNC_EDGE_LOGS/access.json"
  mv "$SYNC_EDGE_LOGS/access.json" "$SYNC_EDGE_LOGS/access-2026-12-24T14-00-00.000.json"
  echo '{"level":"info","ts":1798122968,"msg":"new file"}' > "$SYNC_EDGE_LOGS/access.json"
  job ingest_logs
  job ingest_logs
  is "$(q "SELECT string_agg(message, ', ' ORDER BY id) FROM ops.tech_log WHERE source = 'caddy' AND id > (SELECT min(id) + 1 FROM ops.tech_log WHERE source = 'caddy')")" \
    'half line, new file' 'each line once, over a rolled file'
}

database_line() {
  # the server's own log, where the service sees it
  SYNC_DB_LOGS=${SYNC_SERVER_LOGS:-/var/log/sync}
  job ingest_logs
  id=$(q "SELECT t.uid('aya')")
  root -d "$PGDATABASE" > /dev/null 2>&1 <<SQL || true
BEGIN;
SELECT set_config('application_name', 'u:$id', true);
SET LOCAL ROLE accountant;
SELECT 'typed-by-aya' FROM ops.tech_log;
SQL
  # the server writes its log a moment after it answers
  n=0
  while [ $n -lt 20 ]; do
    sleep 0.3
    job ingest_logs
    [ "$(q "SELECT count(*) FROM ops.tech_log WHERE user_id = '$id'")" = 0 ] || break
    n=$((n + 1))
  done
  is "$(q "SELECT concat_ws(' ', source, level, sqlstate, message) FROM ops.tech_log WHERE user_id = '$id'")" 'postgres error 42501 permission denied for schema ops' 'with its caller'
  is "$(q "SELECT count(*) FROM ops.tech_log t WHERE t::text ~ 'typed-by-aya'")" 0 'and no statement'
  is "$(q "SELECT count(*) FROM ops.tech_log WHERE message ~ 'connection received|user=sync_ops'")" 0 'the health checks and the jobs themselves left out'
  is "$(q "SELECT t.must('admin', 'SELECT count(*) FROM core.v_security_log WHERE source = ''tech'' AND event = ''permission_denied''')")" 1 'the security log shows it'
}

refusal_line() {
  job ingest_logs
  : > "$SYNC_DB_LOGS/postgresql-1.json"
  job ingest_logs
  cat > "$SYNC_DB_LOGS/postgresql-1.json" <<'L'
{"timestamp":"2026-12-28 10:00:00.000 UTC","user":"authenticator","error_severity":"ERROR","state_code":"PT422","message":"Hotel Medina is inactive; reactivate it first","hint":"SYNC-ECR-17"}
{"timestamp":"2026-12-28 10:00:01.000 UTC","user":"authenticator","error_severity":"ERROR","state_code":"PT409","message":"Hotel Medina owes 1 200,00","hint":"Ask Hotel Medina"}
{"timestamp":"2026-12-28 10:00:02.000 UTC","user":"authenticator","error_severity":"ERROR","state_code":"22023","message":"Hotel Medina is not a supplier"}
L
  job ingest_logs
  is "$(q "SELECT string_agg(concat_ws(' ', level, sqlstate, message), ' | ' ORDER BY id) FROM ops.tech_log WHERE source = 'postgres'")" \
    'warn PT422 Refused: SYNC-ECR-17 | warn PT409 Refused | error 22023 A value was refused' 'the code of a refusal, never its words'
}

one_row() {
  post 2025-06-10 300
  job backup test
  touch -d '2025-01-01 00:00:00' "$SYNC_DB_LOGS/old.json"
  echo '{}' > "$SYNC_DB_LOGS/new.json"
  for j in integrity purge ingest_logs; do job $j; done
  is "$(ls "$SYNC_DB_LOGS")" new.json 'the purge deletes the log files of over 90 days'
  is "$(q "SELECT string_agg(job || ' ' || status, ', ' ORDER BY id) FROM ops.job_run")" \
    'backup ok, restore_test ok, integrity ok, purge ok, log_ingest ok' 'one row each'
  q "DELETE FROM ops.job_run"
  rm -rf "$SYNC_BACKUPS"
  if job backup; then is ok failed 'nowhere to write'; fi
  is "$(q "SELECT count(*) || ' ' || max(status) || ' ' || bool_and(finished_at IS NOT NULL) FROM ops.job_run")" '1 failed true' 'one that failed, too'
  is "$(q "SELECT level || ' ' || message FROM ops.tech_log WHERE source = 'jobs' ORDER BY id DESC LIMIT 1")" 'error backup: The dump could not be encrypted' 'its sentence in the logs'
}

caught_up() {
  post 2025-06-10 300
  job overdue
  is "$(q "SELECT string_agg(job || ' ' || status, ', ' ORDER BY id) FROM ops.job_run")" 'backup ok, restore_test ok, integrity ok, purge ok' 'books that never ran them'
  job overdue
  is "$(q "SELECT count(*) FROM ops.job_run")" 4 'nothing is due any more'
  q "UPDATE ops.job_run SET started_at = started_at - interval '26 hours', finished_at = finished_at - interval '26 hours'"
  job overdue
  is "$(q "SELECT string_agg(job, ', ' ORDER BY id) FROM ops.job_run WHERE id > (SELECT min(id) + 3 FROM ops.job_run)")" 'backup, integrity, purge' 'a day off: no restore test yet'
}

rewritten() {
  post 2025-06-10 300
  post 2025-06-11 45
  job integrity
  is "$(last integrity)" 'ok ' 'before'
  # the last entry gone with its seal, as if it had never been, and another in its place
  q "SET session_replication_role = replica;
     DELETE FROM core.entry_line WHERE entry_id = (SELECT max(id) FROM core.entry); DELETE FROM core.entry_seal WHERE id = (SELECT max(id) FROM core.entry_seal);
     DELETE FROM core.entry WHERE id = (SELECT max(id) FROM core.entry)"
  is "$(q "SET ROLE sync_ops; SELECT bool_and(ok) FROM core.verify_integrity()")" t 'the check inside the database sees nothing'
  if job integrity; then is ok failed 'the stored head'; fi
  is "$(last integrity)" 'failed A chain was rewritten: it no longer holds a head stored before' 'the stored head is gone'
  post 2025-06-12 7
  if job integrity; then is ok failed 'the night after'; fi
  is "$(last integrity)" 'failed A chain was rewritten: it no longer holds a head stored before' 'and still the night after'
}

echo jobs
run 'P5-1 a backup restored gives the same trial balance and chain heads' restored
run 'P5-2 a damaged dump fails the restore test' damaged
run 'P5-3 pruning keeps 14 days, 8 weeks, 24 months and every year-end' pruned
run 'P5-4 row security forced, and no JWT key in the dump' secretless
run 'P5-5 a backup gives back the heads of its own manifest' older
run 'P5-6 only the private key opens a backup' sealed
run 'P5-7 the manifest holds the heads of the moment of its dump' heads_kept
run 'P5-8 the first backup after a year closes is kept as its year-end one' year_end
run 'P5-9 a restore that cannot take the place of the books leaves them as they were' held
run 'P6-1 a request is logged without its query string' edge_line
run 'P6-2 a permission denied is logged with its caller' database_line
run 'P6-7 a refusal is logged by its code: its words may name a customer or an amount' refusal_line
run 'P6-3 every run writes one row with its status' one_row
run 'P6-6 a job whose time passed while the machine was off runs later' caught_up
run 'C12-6 a chain rewritten from an earlier head fails the nightly check' rewritten

root -d postgres -c 'DROP DATABASE IF EXISTS sync_test_jobs WITH (FORCE)'
rm -rf "$top"
echo
echo "$total tests, $failed failed"
[ "$failed" -eq 0 ]
