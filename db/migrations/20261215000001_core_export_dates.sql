-- migrate:up

-- Exports: a reversed pair of dates is refused for every kind, before any fiscal year is read, so the kinds with no
-- fiscal year get the same audited refusal as the others instead of the table's check.
-- Rules: docs/build/core/read-models.md.

-- C15.11, C15.4
-- C15.3 (a reversed pair refused first, for every kind; one period form; whole years for cpc and inventory_book, a
-- bilan from its year's start; no fiscal year read for the kinds without one), C15.12 (the checks get the stamp's
-- period and seal; a lost check stops the export).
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
  v_as_of  date;
  v_y      core.fiscal_year;
  v_seal   bigint;
  v_hash   bytea;
  v_copy   int := 1;
  v_row    core.export_log;
  v_stamp  jsonb;
  v_check  jsonb;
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
    v_from := (p ->> 'date_from')::date;
    v_to := (p ->> 'date_to')::date;
    v_as_of := (p ->> 'as_of')::date;
    -- C15.3 (both bounds given: in order, whatever the kind)
    IF v_from > v_to THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
    END IF;
    IF export_log.kind IN ('party_data', 'audit_extract', 'security_log') THEN
      -- C15.3 (no fiscal year: decided on the parameters alone; the dates are stamped as given, one alone or both in order)
      IF p ->> 'year_id' IS NOT NULL OR v_as_of IS NOT NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
      END IF;
    ELSE
      -- C15.3 (a year_id alone, both dates, or an as_of; a year_id named holds them)
      IF (v_from IS NULL) <> (v_to IS NULL) OR (v_as_of IS NOT NULL AND v_from IS NOT NULL) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
      END IF;
      IF p ->> 'year_id' IS NOT NULL THEN
        SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = (p ->> 'year_id')::int;
        IF v_y.id IS NULL THEN
          RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
        END IF;
      ELSIF coalesce(v_as_of, v_from) IS NOT NULL THEN
        SELECT y.* INTO v_y FROM core.fiscal_year y WHERE coalesce(v_as_of, v_from) BETWEEN y.starts_on AND y.ends_on;
      END IF;
      IF v_as_of IS NOT NULL THEN
        v_from := v_y.starts_on;
        v_to := v_as_of;
      ELSIF v_from IS NULL THEN
        v_from := v_y.starts_on;
        v_to := v_y.ends_on;
      END IF;
      IF (v_y.id IS NULL AND (export_log.kind <> 'invoice' OR v_to IS NOT NULL))
         OR v_from > v_to OR v_from < v_y.starts_on OR v_to > v_y.ends_on
         OR (export_log.kind IN ('cpc', 'inventory_book') AND (v_from <> v_y.starts_on OR v_to <> v_y.ends_on))
         OR (export_log.kind = 'bilan' AND v_from <> v_y.starts_on) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
      END IF;
    END IF;
    -- C15.8
    -- Advisory lock (1, 3) serialises copy numbers; it is taken before the audit lock.
    IF export_log.kind = 'invoice' THEN
      -- one spelling per invoice, so its copies count together
      p := jsonb_set(p, '{invoice_id}', coalesce(to_jsonb(lower(btrim(p ->> 'invoice_id'))), 'null'));
      IF coalesce(p ->> 'invoice_id', '') = '' THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Name the invoice to export', HINT = 'SYNC-EXP-04';
      END IF;
      PERFORM pg_advisory_xact_lock(1, 3);
      SELECT count(*) + 1 INTO v_copy FROM core.export_log x
       WHERE x.kind = 'invoice' AND x.params ->> 'invoice_id' = p ->> 'invoice_id';
    END IF;
    SELECT s.id, s.hash INTO v_seal, v_hash FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1;
    v_seal := coalesce(v_seal, 0);
    -- C15.12, C16.20 (each plugin check reads the stamp's seal and period; a refusal raises its own code)
    v_check := p || jsonb_build_object('year_id', v_y.id, 'date_from', v_from, 'date_to', v_to);
    FOR v_c IN SELECT c.code, n.nspname, f.proname FROM core.export_check c
                 LEFT JOIN pg_catalog.pg_proc f ON f.oid = c.fn LEFT JOIN pg_catalog.pg_namespace n ON n.oid = f.pronamespace
                ORDER BY c.code LOOP
      IF v_c.proname IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'undefined_function', MESSAGE = format('Export check %s has no function', v_c.code);
      END IF;
      EXECUTE format('SELECT %I.%I($1, $2, $3)', v_c.nspname, v_c.proname) USING export_log.kind, v_check, v_seal;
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
