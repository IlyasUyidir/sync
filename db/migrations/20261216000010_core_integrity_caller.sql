-- migrate:up

-- The integrity check without a token is the jobs service's only: any other role must be the signed-in auditor.
-- Rules: docs/build/core/audit.md. (Replaced as the migration role: the function keeps its owner, sync_engine.)

-- C12.14, C12.17, G5.4 (the jobs service signs in as sync_ops and has no token; through the API the caller is the
-- auditor's session)
CREATE OR REPLACE FUNCTION core.verify_integrity()
  RETURNS TABLE (chain text, ok boolean, first_bad_id bigint, head_id bigint, head_hash bytea)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  -- Through the API the caller is the auditor; without a token it is the jobs service, signed in as sync_ops (C12.17).
  IF coalesce(nullif(current_setting('role'), 'none'), session_user) <> 'sync_ops'
     OR nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub' IS NOT NULL THEN
    PERFORM core.me_as('auditor');
  END IF;

  -- C12.11
  RETURN QUERY
  WITH s AS (
    SELECT x.id, x.entry_id, x.prev_hash, x.hash,
           lag(x.hash) OVER (ORDER BY x.id) AS link,
           core.entry_canonical(x.entry_id) AS canon
      FROM core.entry_seal x),
  bad AS (
    SELECT coalesce(
      (SELECT s.entry_id FROM s
        WHERE s.prev_hash IS DISTINCT FROM s.link
           OR s.hash IS DISTINCT FROM sha256(coalesce(s.prev_hash, ''::bytea) || s.canon)
        ORDER BY s.id LIMIT 1),
      (SELECT min(e.id) FROM core.entry e
        WHERE NOT EXISTS (SELECT 1 FROM core.entry_seal z WHERE z.entry_id = e.id))) AS id)
  SELECT 'ledger'::text, bad.id IS NULL, bad.id, h.id, h.hash
    FROM bad
    LEFT JOIN LATERAL (SELECT z.id, z.hash FROM core.entry_seal z ORDER BY z.id DESC LIMIT 1) h ON true;

  RETURN QUERY
  WITH a AS (
    SELECT x.id, x.prev_hash, x.hash,
           lag(x.hash) OVER (ORDER BY x.id) AS link,
           core.audit_canonical(x) AS canon
      FROM core.audit_log x),
  bad AS (
    SELECT (SELECT a.id FROM a
             WHERE a.prev_hash IS DISTINCT FROM a.link
                OR a.hash IS DISTINCT FROM sha256(coalesce(a.prev_hash, ''::bytea) || a.canon)
             ORDER BY a.id LIMIT 1) AS id)
  SELECT 'audit'::text, bad.id IS NULL, bad.id, h.id, h.hash
    FROM bad
    LEFT JOIN LATERAL (SELECT z.id, z.hash FROM core.audit_log z ORDER BY z.id DESC LIMIT 1) h ON true;
END
$$;

-- migrate:down
