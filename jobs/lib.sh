# Read by every job: how it connects, its one row of ops.job_run (P6.2) and its line in the technical logs (P6.3).
set -eu
umask 077
here=$(cd "$(dirname "$0")" && pwd)
export PGHOST="${PGHOST:-db}" PGDATABASE="${PGDATABASE:-sync}"
secrets=${SYNC_SECRETS:-/run/secrets}
backups=${SYNC_BACKUPS:-/backups}
work=${SYNC_WORK:-/var/tmp/sync}
mkdir -p "$work"

as_ops() { PGUSER=sync_ops PGPASSWORD=$(cat "$secrets/sync_ops_password") "$@"; }
as_backup() { PGUSER=sync_backup PGPASSWORD=$(cat "$secrets/sync_backup_password") PGOPTIONS='-c statement_timeout=0' "$@"; }
sql() { psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }

run='' why='' tmp=''

# begin JOB: one at a time; a second one leaves, or waits its turn when make asked for it
begin() {
  job=$1
  exec 9> "$work/$job.lock"
  if [ -n "${SYNC_WAIT:-}" ]; then flock 9; else flock -n 9 || { [ $? -eq 1 ] || exit 1; echo "$job is already running"; exit 0; }; fi
  tmp=$(mktemp -d "$work/$job.XXXXXX")
  trap 'exit 143' TERM INT
  trap 'ended $?' EXIT
  run=$(echo "INSERT INTO ops.job_run (job) VALUES (:'job') RETURNING id" | as_ops sql -v job="$job")
}

# fail SENTENCE: never what a tool printed, which may quote the books (P6.2)
fail() { why=$1; exit 1; }

# finish DETAIL [SENTENCE]: the job worked
finish() { close ok "$1" "${2:-}"; }

close() {
  as_ops sql -v id="$run" -v status="$1" -v detail="$2" -v said="$3" <<'SQL'
UPDATE ops.job_run SET status = :'status', finished_at = clock_timestamp(), detail = :'detail'::jsonb WHERE id = :'id';
INSERT INTO ops.tech_log (at, source, level, message)
SELECT clock_timestamp(), 'jobs', CASE :'status' WHEN 'ok' THEN 'info' ELSE 'error' END, :'said' WHERE :'said' <> '';
SQL
  run=''
  [ -z "$3" ] || echo "$3"
}

ended() {
  trap - EXIT
  [ -z "$tmp" ] || rm -rf "$tmp"
  if [ -n "$run" ]; then
    [ "$1" -ne 0 ] || set -- 1
    : "${why:=Stopped before its end}"
    close failed "$(jq -cn --arg e "$why" '{error: $e}')" "$job: $why" || true
  fi
  exit "$1"
}
