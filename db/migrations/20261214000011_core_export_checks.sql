-- migrate:up

-- Stud 8, check an export (C16.20), and the period rules of the export log (C15.3, C15.12).
-- Rules: docs/build/core/read-models.md, docs/build/PLUGINS.md.

SET LOCAL ROLE sync_owner;

-- C16.20
CREATE TABLE core.export_check (
  code    text PRIMARY KEY,
  plugin  text NOT NULL REFERENCES core.plugin,
  fn      regprocedure NOT NULL
);

GRANT SELECT ON core.export_check TO sync_engine;
ALTER TABLE core.export_check ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
-- P3.7
CREATE POLICY sync_owner_insert ON core.export_check FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select ON core.export_check FOR SELECT TO sync_engine USING (true);

RESET ROLE;

-- C15.11, C15.4
-- C15.3 (period inside one fiscal year, SYNC-REP-01 otherwise; no drafts), C15.12 (then the plugins' export checks).
-- Period: params date_from and date_to, or year_id, or as_of (from the start of its year).
CREATE OR REPLACE FUNCTION core.export_log(kind text, params jsonb) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p        jsonb := coalesce(export_log.params, '{}'::jsonb);
  v_m      record;
  v_u      core.app_user;
  v_from   date;
  v_to     date;
  v_y      core.fiscal_year;
  v_seal   bigint;
  v_hash   bytea;
  v_copy   int := 1;
  v_row    core.export_log;
  v_stamp  jsonb;
  v_st     text;
  v_msg    text;
  v_hint   text;
  v_c      record;
BEGIN
  BEGIN
    v_m := core.me();
    -- C15.2
    IF NOT EXISTS (SELECT 1 FROM core.export_role r WHERE r.kind = export_log.kind AND r.role = v_m.role) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Your role can''t export this', HINT = 'SYNC-EXP-01';
    END IF;
    IF coalesce((p ->> 'with_drafts')::boolean, false) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Exports use official figures only (no drafts)', HINT = 'SYNC-EXP-02';
    END IF;
    -- C15.3 (one fiscal year; dates given with a year lie in it; an as_of ends the period)
    v_from := (p ->> 'date_from')::date;
    v_to := coalesce((p ->> 'date_to')::date, (p ->> 'as_of')::date);
    IF p ->> 'year_id' IS NOT NULL THEN
      SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = (p ->> 'year_id')::int;
      IF v_y.id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
      END IF;
      v_from := coalesce(v_from, v_y.starts_on);
      v_to := coalesce(v_to, v_y.ends_on);
    ELSIF v_from IS NULL AND v_to IS NOT NULL AND p ->> 'as_of' IS NOT NULL THEN
      SELECT y.* INTO v_y FROM core.fiscal_year y WHERE v_to BETWEEN y.starts_on AND y.ends_on;
      v_from := v_y.starts_on;
    END IF;
    IF export_log.kind NOT IN ('invoice', 'party_data', 'audit_extract', 'security_log')
       AND (v_from IS NULL OR v_to IS NULL) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
    END IF;
    IF export_log.kind NOT IN ('party_data', 'audit_extract', 'security_log')
       AND (v_from IS NOT NULL OR v_to IS NOT NULL) THEN
      IF v_y.id IS NULL THEN
        SELECT y.* INTO v_y FROM core.fiscal_year y WHERE coalesce(v_from, v_to) BETWEEN y.starts_on AND y.ends_on;
      END IF;
      IF v_y.id IS NULL OR coalesce(v_from, v_to) NOT BETWEEN v_y.starts_on AND v_y.ends_on
         OR coalesce(v_to, v_from) NOT BETWEEN coalesce(v_from, v_to) AND v_y.ends_on THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
      END IF;
    END IF;
    -- C15.8
    -- Advisory lock (1, 3) serialises copy numbers; it is taken before the audit lock.
    IF export_log.kind = 'invoice' THEN
      IF nullif(p ->> 'invoice_id', '') IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Name the invoice to export', HINT = 'SYNC-EXP-04';
      END IF;
      -- one spelling per invoice, so its copies count together
      p := jsonb_set(p, '{invoice_id}', to_jsonb(lower(btrim(p ->> 'invoice_id'))));
      PERFORM pg_advisory_xact_lock(1, 3);
      SELECT count(*) + 1 INTO v_copy FROM core.export_log x
       WHERE x.kind = 'invoice' AND x.params ->> 'invoice_id' = p ->> 'invoice_id';
    END IF;
    SELECT s.id, s.hash INTO v_seal, v_hash FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1;
    v_seal := coalesce(v_seal, 0);
    -- C15.12, C16.20 (each plugin check reads the stamp's seal; a refusal raises its own code)
    FOR v_c IN SELECT n.nspname, f.proname FROM core.export_check c
                 JOIN pg_catalog.pg_proc f ON f.oid = c.fn JOIN pg_catalog.pg_namespace n ON n.oid = f.pronamespace
                ORDER BY c.code LOOP
      EXECUTE format('SELECT %I.%I($1, $2, $3)', v_c.nspname, v_c.proname) USING export_log.kind, p, v_seal;
    END LOOP;
    INSERT INTO core.export_log (user_id, role, kind, params, period_from, period_to, upto_seal_id, head_hash, copy_no)
    VALUES (v_m.user_id, v_m.role, export_log.kind, p, v_from, v_to, v_seal, v_hash, v_copy)
    RETURNING * INTO v_row;
    SELECT u.* INTO v_u FROM core.app_user u WHERE u.id = v_m.user_id;
    -- C15.5
    v_stamp := jsonb_build_object(
      'export_id', v_row.id, 'generated_at', v_row.at, 'user_name', v_u.full_name, 'role', v_row.role,
      'kind', v_row.kind, 'params', v_row.params, 'period_from', v_row.period_from, 'period_to', v_row.period_to,
      'upto_seal', v_row.upto_seal_id, 'head_hash', encode(v_row.head_hash, 'hex'), 'copy_no', v_row.copy_no);
    -- C15.7
    PERFORM core.audit('export', 'export_log', 'export_log', v_row.id::text, NULL, v_stamp, NULL);
    RETURN v_stamp::json;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('export_log', 'export_log', export_log.kind, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- migrate:down
