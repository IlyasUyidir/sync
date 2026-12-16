-- migrate:up

-- TVA after the final review: the settlement of a validated return is never reversed, and a payment or non-deductible
-- entry that was reversed no longer counts as the return's one. Rules: docs/build/features/tva.md.

SET LOCAL ROLE sync_tva;

-- G6.3 (the HTTP status of each code of SYNC-TVA, and of the shared codes tva raises)
CREATE OR REPLACE FUNCTION tva.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = tva, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-TVA-01', 'SYNC-TVA-03', 'SYNC-TVA-04', 'SYNC-TVA-07', 'SYNC-TVA-09', 'SYNC-TVA-12',
                                 'SYNC-TVA-13', 'SYNC-TVA-16', 'SYNC-REF-02', 'SYNC-ECR-10') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

-- F6.47, F6.56 (a live draft of this kind, or a posted one whose entry is not reversed)
CREATE OR REPLACE FUNCTION tva.has_draft(return_id uuid, kind text) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.draft_entry d
                  WHERE d.meta -> 'tva' ->> 'return_id' = has_draft.return_id::text AND d.meta -> 'tva' ->> 'kind' = has_draft.kind
                    AND (d.status IN ('draft', 'submitted', 'rejected')
                         OR (d.status = 'posted'
                             AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = d.posted_entry_id))));

-- F6.63 (stud 6, mode reverse, and mode approve for a reversal draft)
CREATE FUNCTION tva.check_reverse(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me();
  IF check_reverse.mode NOT IN ('reverse', 'approve') THEN
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM core.draft_entry d JOIN core.entry e ON e.id = d.reverses_entry_id
              WHERE d.id = check_reverse.draft_id AND e.meta -> 'tva' ->> 'kind' = 'settlement') THEN
    PERFORM tva.raise('SYNC-TVA-16', 'A validated return''s settlement can''t be reversed');
  END IF;
END
$$;

RESET ROLE;

-- C16.8
INSERT INTO core.draft_check (code, plugin, fn) VALUES ('tva_reverse', 'tva', 'tva.check_reverse(uuid, text)');

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA tva FROM PUBLIC;
-- C16.15
GRANT EXECUTE ON FUNCTION tva.check_reverse(uuid, text) TO sync_engine;

-- migrate:down
