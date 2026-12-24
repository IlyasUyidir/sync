#!/bin/sh
# C12.16: both chains checked, and every head an earlier run or backup stored still there with its hash.
. "$(dirname "$0")/lib.sh"
begin integrity

now=$(as_ops sql <<'SQL'
SELECT json_build_object('ok', bool_and(ok), 'heads', json_object_agg(chain, json_build_array(head_id, encode(head_hash, 'hex')))) FROM core.verify_integrity();
SQL
)
[ "$(echo "$now" | jq .ok)" = true ] || fail 'A chain is broken: the auditor'\''s check names the row'

moved=$(as_backup sql <<'SQL'
WITH h AS (
  SELECT DISTINCT c.key AS chain, (c.value ->> 0)::bigint AS id, c.value ->> 1 AS hash
    FROM ops.job_run j CROSS JOIN LATERAL jsonb_each(CASE jsonb_typeof(j.detail -> 'heads') WHEN 'object' THEN j.detail -> 'heads' ELSE '{}' END) c
   WHERE c.value ->> 1 IS NOT NULL)
SELECT count(*) FROM h
  LEFT JOIN core.entry_seal s ON h.chain = 'ledger' AND s.id = h.id
  LEFT JOIN core.audit_log a ON h.chain = 'audit' AND a.id = h.id
 WHERE h.hash IS DISTINCT FROM encode(CASE h.chain WHEN 'ledger' THEN s.hash ELSE a.hash END, 'hex');
SQL
)
[ "$moved" = 0 ] || fail 'A chain was rewritten: it no longer holds a head stored before'
finish "$(echo "$now" | jq -c '{heads}')" 'Integrity check passed'
