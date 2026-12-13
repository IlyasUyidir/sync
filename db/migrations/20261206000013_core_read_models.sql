-- migrate:up

-- Balances and the export log. Rules: docs/build/core/read-models.md.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

-- C15.9
CREATE DOMAIN core.export_kind AS text CHECK (VALUE IN (
  'trial_balance', 'general_ledger', 'journal', 'cpc', 'bilan', 'tva_return', 'aged_balance',
  'bank_reconciliation', 'invoice', 'ledger_csv', 'inventory_book', 'party_data', 'audit_extract',
  'security_log'));

CREATE TABLE core.export_log (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at            timestamptz NOT NULL DEFAULT clock_timestamp(),
  user_id       uuid NOT NULL REFERENCES core.app_user,
  role          core.app_role NOT NULL,
  kind          core.export_kind NOT NULL,
  params        jsonb NOT NULL CHECK (jsonb_typeof(params) = 'object'),
  period_from   date,
  period_to     date,
  upto_seal_id  bigint NOT NULL CHECK (upto_seal_id >= 0),
  head_hash     bytea CHECK (length(head_hash) = 32),
  copy_no       int NOT NULL DEFAULT 1 CHECK (copy_no >= 1),
  CHECK (period_from IS NULL OR period_to IS NULL OR period_from <= period_to)
);

CREATE INDEX export_log_user_idx ON core.export_log (user_id);

-- C15.8
CREATE UNIQUE INDEX export_log_invoice_copy_key ON core.export_log ((params ->> 'invoice_id'), copy_no) WHERE kind = 'invoice';

CREATE TABLE core.export_role (
  kind  core.export_kind NOT NULL,
  role  core.app_role NOT NULL CHECK (role <> 'system'),
  PRIMARY KEY (kind, role)
);

-- ---------------------------------------------------------------- grants

GRANT SELECT ON core.export_log TO sync_engine, accountant, finance_manager, auditor, sysadmin;
GRANT INSERT ON core.export_log TO sync_engine;
GRANT SELECT ON core.export_role TO sync_engine, accountant, finance_manager, auditor, sysadmin;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.export_log      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.export_role     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- R.37
CREATE POLICY sync_engine_select ON core.export_log FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.export_log FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY auditor_select     ON core.export_log FOR SELECT TO auditor USING (true);
CREATE POLICY accountant_select ON core.export_log FOR SELECT TO accountant
  USING (user_id = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid);
CREATE POLICY finance_manager_select ON core.export_log FOR SELECT TO finance_manager
  USING (user_id = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid);
CREATE POLICY sysadmin_select ON core.export_log FOR SELECT TO sysadmin
  USING (user_id = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid);

-- P3.7
CREATE POLICY sync_owner_insert ON core.export_role FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select     ON core.export_role FOR SELECT TO sync_engine USING (true);
CREATE POLICY accountant_select      ON core.export_role FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.export_role FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.export_role FOR SELECT TO auditor USING (true);
CREATE POLICY sysadmin_select        ON core.export_role FOR SELECT TO sysadmin USING (true);

-- ---------------------------------------------------------------- triggers

-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.export_log FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.export_log FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- ---------------------------------------------------------------- reports

-- C13.11, C13.7, C13.6
-- Balances are debit minus credit. The last row (account_no null, label 'Total') holds the totals.
CREATE FUNCTION core.trial_balance(date_from date, date_to date, with_drafts boolean DEFAULT false,
                                   upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (account_no text, label text, opening numeric, debit numeric, credit numeric, closing numeric)
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_y core.fiscal_year;
BEGIN
  SELECT y.* INTO v_y FROM core.fiscal_year y
   WHERE trial_balance.date_from BETWEEN y.starts_on AND y.ends_on;
  IF v_y.id IS NULL OR trial_balance.date_to NOT BETWEEN trial_balance.date_from AND v_y.ends_on THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
  END IF;
  RETURN QUERY
  WITH lines AS (
    -- C13.8 GUARD
    SELECT l.account_no, e.entry_date AS d, l.debit, l.credit
      FROM core.entry e
      JOIN core.entry_seal s ON s.entry_id = e.id
      JOIN core.entry_line l ON l.entry_id = e.id
     WHERE e.fiscal_year_id = v_y.id AND e.entry_date <= trial_balance.date_to
       AND (trial_balance.upto_seal IS NULL OR s.id <= trial_balance.upto_seal)
    UNION ALL
    SELECT l.account_no, x.entry_date, l.debit, l.credit
      FROM core.draft_entry x
      JOIN core.draft_line l ON l.draft_id = x.id
     WHERE trial_balance.with_drafts AND x.status IN ('draft', 'submitted', 'rejected')
       AND x.entry_date BETWEEN v_y.starts_on AND trial_balance.date_to),
  per_account AS (
    SELECT l.account_no,
           sum(CASE WHEN l.d < trial_balance.date_from THEN l.debit - l.credit ELSE 0 END) AS opening,
           sum(CASE WHEN l.d >= trial_balance.date_from THEN l.debit ELSE 0 END) AS debit,
           sum(CASE WHEN l.d >= trial_balance.date_from THEN l.credit ELSE 0 END) AS credit
      FROM lines l GROUP BY l.account_no)
  SELECT * FROM (
    SELECT p.account_no, a.label, round(p.opening, 2), round(p.debit, 2), round(p.credit, 2),
           round(p.opening + p.debit - p.credit, 2)
      FROM per_account p JOIN core.account a ON a.number = p.account_no
    UNION ALL
    SELECT NULL, 'Total', round(coalesce(sum(p.opening), 0), 2), round(coalesce(sum(p.debit), 0), 2),
           round(coalesce(sum(p.credit), 0), 2), round(coalesce(sum(p.opening + p.debit - p.credit), 0), 2)
      FROM per_account p) r
  ORDER BY r.account_no NULLS LAST;
END
$$;

-- C13.12
-- The account rolls up its sub-accounts by number prefix.
CREATE FUNCTION core.account_balance(account_no text, date_from date, date_to date, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (opening numeric, debit numeric, credit numeric, closing numeric)
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_y core.fiscal_year;
BEGIN
  SELECT y.* INTO v_y FROM core.fiscal_year y
   WHERE account_balance.date_from BETWEEN y.starts_on AND y.ends_on;
  IF v_y.id IS NULL OR account_balance.date_to NOT BETWEEN account_balance.date_from AND v_y.ends_on THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
  END IF;
  RETURN QUERY
  SELECT round(coalesce(t.opening, 0), 2), round(coalesce(t.debit, 0), 2), round(coalesce(t.credit, 0), 2),
         round(coalesce(t.opening, 0) + coalesce(t.debit, 0) - coalesce(t.credit, 0), 2)
    FROM (
      SELECT sum(CASE WHEN e.entry_date < account_balance.date_from THEN l.debit - l.credit ELSE 0 END) AS opening,
             sum(CASE WHEN e.entry_date >= account_balance.date_from THEN l.debit ELSE 0 END) AS debit,
             sum(CASE WHEN e.entry_date >= account_balance.date_from THEN l.credit ELSE 0 END) AS credit
        FROM core.entry e
        JOIN core.entry_seal s ON s.entry_id = e.id
        JOIN core.entry_line l ON l.entry_id = e.id
       WHERE e.fiscal_year_id = v_y.id AND e.entry_date <= account_balance.date_to
         AND left(l.account_no, length(account_balance.account_no)) = account_balance.account_no
         AND (account_balance.upto_seal IS NULL OR s.id <= account_balance.upto_seal)) t;
END
$$;

-- C13.13
-- From the start of the fiscal year holding `as_of` (its opening entries included); no rows outside any year.
CREATE FUNCTION core.party_balance(party_id uuid, as_of date, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (account_no text, balance numeric)
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT l.account_no, round(sum(l.debit - l.credit), 2)
    FROM core.fiscal_year y
    JOIN core.entry e ON e.fiscal_year_id = y.id
    JOIN core.entry_seal s ON s.entry_id = e.id
    JOIN core.entry_line l ON l.entry_id = e.id
    JOIN core.account a ON a.number = l.account_no AND a.needs_party
   WHERE party_balance.as_of BETWEEN y.starts_on AND y.ends_on
     AND e.entry_date <= party_balance.as_of
     AND l.party_id = party_balance.party_id
     AND (party_balance.upto_seal IS NULL OR s.id <= party_balance.upto_seal)
   GROUP BY l.account_no
   ORDER BY l.account_no;
$$;

-- ---------------------------------------------------------------- exports

-- C15.11, C15.4
-- C15.3 (period inside one fiscal year, SYNC-REP-01 otherwise; no drafts; the rep plugin checks layouts).
-- Period: params date_from and date_to, or year_id, or as_of (from the start of its year).
CREATE FUNCTION core.export_log(kind text, params jsonb) RETURNS json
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
    IF p ->> 'year_id' IS NOT NULL THEN
      SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = (p ->> 'year_id')::int;
      IF v_y.id IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
      END IF;
      v_from := coalesce(v_from, v_y.starts_on);
      v_to := coalesce(v_to, v_y.ends_on);
    END IF;
    IF p ->> 'as_of' IS NOT NULL THEN
      v_to := coalesce(v_to, (p ->> 'as_of')::date);
      SELECT y.* INTO v_y FROM core.fiscal_year y WHERE v_to BETWEEN y.starts_on AND y.ends_on;
      v_from := coalesce(v_from, v_y.starts_on);
    END IF;
    IF export_log.kind NOT IN ('invoice', 'party_data', 'audit_extract', 'security_log')
       AND (v_from IS NULL OR v_to IS NULL) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
    END IF;
    IF export_log.kind NOT IN ('party_data', 'audit_extract', 'security_log')
       AND (v_from IS NOT NULL OR v_to IS NOT NULL) THEN
      SELECT y.* INTO v_y FROM core.fiscal_year y WHERE coalesce(v_from, v_to) BETWEEN y.starts_on AND y.ends_on;
      IF v_y.id IS NULL OR coalesce(v_to, v_from) NOT BETWEEN coalesce(v_from, v_to) AND v_y.ends_on THEN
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

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.trial_balance(date, date, boolean, bigint) OWNER TO sync_engine;
ALTER FUNCTION core.account_balance(text, date, date, bigint) OWNER TO sync_engine;
ALTER FUNCTION core.party_balance(uuid, date, bigint) OWNER TO sync_engine;
ALTER FUNCTION core.export_log(text, jsonb) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.trial_balance(date, date, boolean, bigint),
  core.account_balance(text, date, date, bigint), core.party_balance(uuid, date, bigint)
  TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION core.export_log(text, jsonb) TO accountant, finance_manager, auditor, sysadmin;

-- migrate:down
