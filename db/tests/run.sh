#!/bin/sh
# Runs in the test service: each test file gets its own copy of the migrated database sync_test,
# so nothing a file does is seen by another, or by the database `sync`.
# Usage: run.sh [part of a file name]. With SYNC_CORE=1, on a database of the core migrations only: the files of the
# C tests and the shared ones (C16-3).
set -u
export PGHOST=db PGUSER=postgres PGOPTIONS='-c client_min_messages=warning'
PGPASSWORD=$(cat /run/secrets/postgres_password)
export PGPASSWORD

psql -X -q -o /dev/null -v ON_ERROR_STOP=1 -d sync_test -f /tests/setup.sql || exit 1

out=$(mktemp)
total=0 failed=0 files=0
for f in /tests/*"${1:-}"*.sql; do
  name=$(basename "$f" .sql)
  [ -f "$f" ] && [ "$name" != setup ] || continue
  if [ "${SYNC_CORE:-}" = 1 ]; then
    case "$name" in c[0-9]* | races | g_*) ;; *) continue ;; esac
  fi
  files=$((files + 1))
  db="sync_test_$name"
  dropdb --if-exists --force "$db" && createdb --template sync_test "$db" || exit 1
  psql -X -q -A -t -v ON_ERROR_STOP=1 -d "$db" -f "$f" \
       -c "SELECT * FROM runtests('test'::name, '^[A-Z][0-9]+-')" > "$out" 2>&1
  status=$?
  dropdb --force "$db"

  # One line per test; under a failed one, the checks that failed and why.
  echo "$name"
  awk '/^    (not ok|# *[^ S])/ || /^        #/ { why = why $0 "\n"; next }
       /^ok /     { sub(/^ok [0-9]+ - test\./, ""); gsub(/"/, ""); print "  ok    " $0; why = ""; next }
       /^not ok / { sub(/^not ok [0-9]+ - test\./, ""); gsub(/"/, ""); print "  FAIL  " $0; printf "%s", why; why = "" }' "$out"

  ok=$(grep -c '^ok ' "$out")
  bad=$(grep -c '^not ok ' "$out")
  plan=$(sed -n 's/^1\.\.\([0-9]*\)$/\1/p' "$out")
  if [ "$status" -ne 0 ] || [ "${plan:-0}" -eq 0 ] || [ "$((ok + bad))" -ne "${plan:-0}" ]; then
    echo "  FAIL  $name.sql did not run to its end:"
    tail -n 15 "$out"
    bad=$((bad + 1))
  fi
  total=$((total + ok + bad))
  failed=$((failed + bad))
done

if [ "$files" -eq 0 ]; then
  echo "No test file matches '${1:-}'"
  exit 1
fi
echo
echo "$total tests, $failed failed"
[ "$failed" -eq 0 ]
