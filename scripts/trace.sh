#!/bin/sh
# P4.13: compares the test ids of docs/build/ with the names of the tests (database, scripts and web).
# Fails on an id that is unknown or used twice. Ids without a test are counted; with --all they fail too.
# Usage: sh scripts/trace.sh [--all | --missing]
set -eu
export LC_ALL=C
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

grep -rhoE '^- \[[CGPF][0-9]+-[0-9]+\]' docs/build | sed 's/^- \[//; s/\]$//' | sort > "$tmp/docs"
{
  grep -hoE '^CREATE FUNCTION test\."[^ "]+' db/tests/*.sql | sed 's/.*"//'
  # scripts: def test_P7_1; web: test('P7-3 ...
  grep -hoE '^    def test_[CGPF][0-9]+_[0-9]+\b' scripts/tests/*.py 2>/dev/null | sed -E 's/.*test_([CGPF][0-9]+)_([0-9]+)/\1-\2/'
  # jobs: run 'P5-1 ...
  sed -nE "s/^run '([CGPF][0-9]+-[0-9]+) .*/\1/p" jobs/test.sh
  bt=$(printf '\140')  # a test name may be a template literal
  grep -rhoE "\btest\\(['$bt][CGPF][0-9]+-[0-9]+ " web/src web/e2e 2>/dev/null | sed -E "s/.*['$bt]//; s/ \$//"
} | sort > "$tmp/tests"

twice=$(uniq -d "$tmp/tests")
unknown=$(sort -u "$tmp/tests" | comm -13 "$tmp/docs" -)
missing=$(comm -23 "$tmp/docs" "$tmp/tests")

[ "${1:-}" != --missing ] || { echo "$missing"; exit 0; }
[ -z "$twice" ] || echo "two tests for:" $twice
[ -z "$unknown" ] || echo "no such id in docs/build:" $unknown
echo "$(sort -u "$tmp/tests" | wc -l | tr -d ' ') of $(wc -l < "$tmp/docs" | tr -d ' ') test ids have a test"
[ -z "$twice$unknown" ] || exit 1
[ "${1:-}" != --all ] || [ -z "$missing" ]
