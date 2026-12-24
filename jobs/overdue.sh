#!/bin/sh
# P6.13: a job whose time passed while the machine was off, or that these books never ran, runs now. One that ran and
# failed waits for its next time; one cut short runs again.
. "$(dirname "$0")/lib.sh"
due() {
  [ "$(as_ops sql -v job="$1" -v age="$2" <<'SQL'
SELECT count(*) FROM ops.job_run j
 WHERE j.job = :'job' AND j.started_at > clock_timestamp() - :'age'::interval AND j.detail ->> 'error' IS DISTINCT FROM 'Cut short';
SQL
)" = 0 ]
}
if due restore_test '8 days'; then sh "$here/backup.sh" test || true
elif due backup '25 hours'; then sh "$here/backup.sh" || true
fi
if due integrity '25 hours'; then sh "$here/integrity.sh" || true; fi
if due purge '25 hours'; then sh "$here/purge.sh" || true; fi
