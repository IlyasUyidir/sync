-- migrate:up

-- Ledger seals and the integrity check of both hash chains. Rules: docs/build/core/audit.md (C12).

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- triggers

-- C12.4, C12.5
-- Advisory lock keys (C12.9): seal = (1, 1), audit = (1, 2).
CREATE FUNCTION core.t_entry_seal() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  prev bytea;
BEGIN
  PERFORM pg_advisory_xact_lock(1, 1);
  SELECT s.hash INTO prev FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1;
  -- C12.2 GUARD
  INSERT INTO core.entry_seal (entry_id, prev_hash, hash)
  VALUES (NEW.id, prev, sha256(coalesce(prev, ''::bytea) || core.entry_canonical(NEW.id)));
  RETURN NULL;
END
$$;

CREATE CONSTRAINT TRIGGER z_seal AFTER INSERT ON core.entry
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.t_entry_seal();

-- ---------------------------------------------------------------- hash chains

-- C12.6
CREATE FUNCTION core.entry_canonical(entry_id bigint) RETURNS bytea
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (
    SELECT convert_to(
             format('%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L',
                    e.ref, y.label, to_char(e.entry_date, 'YYYY-MM-DD'), e.label, e.piece_ref,
                    encode(d.sha256, 'hex'), r.ref, e.draft_id,
                    e.template_code || '/' || e.template_version, e.meta::text,
                    e.created_by, e.validated_by, (extract(epoch FROM e.validated_at) * 1000000)::bigint)
             || coalesce((
               SELECT string_agg(format(E'\n%L|%L|%L|%L|%s|%s',
                                        l.account_no, l.party_id, l.label, l.tax_code,
                                        to_char(l.debit, 'FM999999999990.00'),
                                        to_char(l.credit, 'FM999999999990.00')),
                                 '' ORDER BY l.line_no)
                 FROM core.entry_line l WHERE l.entry_id = e.id), ''),
             'UTF8')
      FROM core.entry e
      JOIN core.fiscal_year y ON y.id = e.fiscal_year_id
      LEFT JOIN core.document d ON d.id = e.document_id
      LEFT JOIN core.entry r ON r.id = e.reverses_entry_id
     WHERE e.id = entry_canonical.entry_id);

-- C12.14
-- `first_bad_id` names a `core.entry` id on the ledger chain and a `core.audit_log` id on the audit chain;
-- `head_id` is the last seal id and the last audit id.
CREATE FUNCTION core.verify_integrity()
  RETURNS TABLE (chain text, ok boolean, first_bad_id bigint, head_id bigint, head_hash bytea)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  -- Through the API the caller is the auditor; without a token it is the jobs service (grants: C12.17).
  IF nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub' IS NOT NULL THEN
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

-- C12.12
CREATE FUNCTION core.chain_head(OUT seal_id bigint, OUT hash bytea)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me();
  SELECT s.id, s.hash INTO chain_head.seal_id, chain_head.hash
    FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1;
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.t_entry_seal() OWNER TO sync_engine;
ALTER FUNCTION core.entry_canonical(bigint) OWNER TO sync_engine;
ALTER FUNCTION core.verify_integrity() OWNER TO sync_engine;
ALTER FUNCTION core.chain_head() OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- C12.17
GRANT EXECUTE ON FUNCTION core.verify_integrity() TO auditor, sync_ops;
GRANT EXECUTE ON FUNCTION core.chain_head() TO accountant, finance_manager, auditor;

-- migrate:down
