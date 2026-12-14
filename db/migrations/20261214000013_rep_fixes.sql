-- migrate:up

-- Reports and exports, after their build review: one effective period from the export log to the plugin checks and the
-- stamp, refusals that keep their amounts, a live bilan read in one snapshot, and the CGNC layout details.
-- Rules: docs/build/features/reports.md, docs/build/core/read-models.md, docs/build/PLUGINS.md.

-- ---------------------------------------------------------------- core

-- F7.26 (amounts of any size; the same text as before up to 12 digits)
CREATE OR REPLACE FUNCTION core.fmt_amount(a numeric) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN CASE WHEN a < 0 THEN '−' ELSE '' END
      || regexp_replace(split_part(round(abs(a), 2)::text, '.', 1), '(\d)(?=(\d{3})+$)', '\1 ', 'g')
      || ',' || split_part(round(abs(a), 2)::text, '.', 2);

-- C13.11, C13.7, C13.6
CREATE OR REPLACE FUNCTION core.trial_balance(date_from date, date_to date, with_drafts boolean DEFAULT false,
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
  IF v_y.id IS NULL OR trial_balance.date_to IS NULL
     OR trial_balance.date_to NOT BETWEEN trial_balance.date_from AND v_y.ends_on THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
  END IF;
  IF trial_balance.with_drafts AND trial_balance.upto_seal IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Remove the seal cutoff to preview live drafts', HINT = 'SYNC-REP-05';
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

-- C15.11, C15.4
-- C15.3 (one period form; whole years for cpc and inventory_book, a bilan from its year's start; no fiscal year read
-- for the kinds without one), C15.12 (the checks get the stamp's period and seal; a lost check stops the export).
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
    IF export_log.kind IN ('party_data', 'audit_extract', 'security_log') THEN
      -- C15.3 (no fiscal year: decided on the parameters alone; the dates are stamped as given)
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

-- ---------------------------------------------------------------- layouts (P3.7, P3.10)

-- F7.19 (XIV, XV, XVI); F7.27 (called and paid capital, conversion difference details, provisions on their own line).
-- The foreign key checks lock the rows they reference as the tables' owner, which F7.7 left without UPDATE.
GRANT UPDATE ON rep.layout, rep.layout_line TO sync_rep;

-- Room between the sort orders for the new lines.
UPDATE rep.layout_line SET sort_order = sort_order * 10 WHERE layout_version = 1;

INSERT INTO rep.layout_line (layout_code, layout_version, line_code, side, label, sort_order, kind, formula)
SELECT 'cpc', 1, x.code, x.side, x.label, x.s, 'total', x.formula
  FROM (VALUES
  ('C_TP',  'produit', 'XIV – Total des produits (I + IV + VIII)', 460, '+C_PE +C_PF +C_PNC'),
  ('C_TC',  'charge',  'XV – Total des charges (II + V + IX + XII)', 470, '+C_CE +C_CF +C_CNC +C_IS'),
  ('C_RNT', 'produit', 'XVI – Résultat net (total des produits − total des charges)', 480, '+C_TP -C_TC')
  ) x(code, side, label, s, formula);

INSERT INTO rep.layout_line (layout_code, layout_version, line_code, side, label, sort_order, kind, formula)
SELECT 'bilan', 1, x.code, x.side, x.label,
       (SELECT l.sort_order FROM rep.layout_line l WHERE l.layout_code = 'bilan' AND l.layout_version = 1 AND l.line_code = x.after) + x.d,
       CASE WHEN x.formula IS NULL THEN 'rubric' ELSE 'total' END, x.formula
  FROM (VALUES
  ('P_CAPAP', 'passif', 'Capital appelé', 'P_ACTNA', 1, '+P_CAP +P_ACTNA'),
  ('P_VERSE', 'passif', 'dont versé', 'P_ACTNA', 2, NULL),
  ('A_ECA1',  'actif',  'Diminution des créances immobilisées', 'A_ECA', -2, NULL),
  ('A_ECA2',  'actif',  'Augmentation des dettes de financement', 'A_ECA', -1, NULL),
  ('P_ECP1',  'passif', 'Augmentation des créances immobilisées', 'P_ECP', -2, NULL),
  ('P_ECP2',  'passif', 'Diminution des dettes de financement', 'P_ECP', -1, NULL)
  ) x(code, side, label, after, d, formula);

DELETE FROM rep.layout_map WHERE layout_code = 'bilan' AND layout_version = 1 AND account_prefix IN ('27', '17');
UPDATE rep.layout_line SET kind = 'total', formula = '+A_ECA1 +A_ECA2'
 WHERE layout_code = 'bilan' AND layout_version = 1 AND line_code = 'A_ECA';
UPDATE rep.layout_line SET kind = 'total', formula = '+P_ECP1 +P_ECP2'
 WHERE layout_code = 'bilan' AND layout_version = 1 AND line_code = 'P_ECP';

INSERT INTO rep.layout_map (layout_code, layout_version, account_prefix, debit_line, credit_line, column_kind)
SELECT 'bilan', 1, x.p, x.l, x.l, x.k
  FROM (VALUES
  ('271', 'A_ECA1', 'gross'), ('272', 'A_ECA2', 'gross'), ('171', 'P_ECP1', 'net'), ('172', 'P_ECP2', 'net'),
  ('2941', 'A_PRETS', 'amort'), ('2948', 'A_ACF', 'amort'), ('2951', 'A_TP', 'amort'), ('2958', 'A_ATI', 'amort')
  ) x(p, l, k);

-- F7.7
REVOKE UPDATE ON rep.layout, rep.layout_line FROM sync_rep;

SELECT core.audit('rule', 'seed', 'migration', 'rep_fixes',
                  NULL, jsonb_build_object('lines', (SELECT count(*) FROM rep.layout_line),
                                           'maps', (SELECT count(*) FROM rep.layout_map)),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');

-- ---------------------------------------------------------------- rep

SET LOCAL ROLE sync_rep;

-- F7.2 (a year_id alone, or both dates; one bound alone is refused)
CREATE OR REPLACE FUNCTION rep.period(year_id int, date_from date, date_to date, OUT y core.fiscal_year, OUT d_from date, OUT d_to date)
  LANGUAGE plpgsql STABLE
  SET search_path = rep, pg_temp
AS $$
BEGIN
  IF period.year_id IS NOT NULL THEN
    SELECT x.* INTO y FROM core.fiscal_year x WHERE x.id = period.year_id;
    IF y.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
    END IF;
  ELSE
    SELECT x.* INTO y FROM core.fiscal_year x WHERE period.date_from BETWEEN x.starts_on AND x.ends_on;
  END IF;
  IF (period.date_from IS NULL) <> (period.date_to IS NULL) THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
  d_from := coalesce(period.date_from, y.starts_on);
  d_to := coalesce(period.date_to, y.ends_on);
  IF y.id IS NULL OR d_from IS NULL OR d_to IS NULL OR d_from > d_to OR d_from < y.starts_on OR d_to > y.ends_on THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
END
$$;

-- F7.20, F7.21 (a year and a date inside it, the year end by default)
CREATE FUNCTION rep.period_as_of(year_id int, as_of date, OUT y core.fiscal_year, OUT d_to date)
  LANGUAGE plpgsql STABLE
  SET search_path = rep, pg_temp
AS $$
DECLARE
  v_p record;
BEGIN
  v_p := rep.period(period_as_of.year_id, NULL, NULL);
  y := v_p.y;
  d_to := coalesce(period_as_of.as_of, v_p.d_to);
  IF d_to NOT BETWEEN y.starts_on AND y.ends_on THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
END
$$;

-- F7.8–F7.11, F7.27: a statement's lines at a date and seal. Rubrics from the balance groups by their sign; the bilan's
-- result line computed from classes 6 and 7 (F7.11) and its paid capital from the called capital and 3462 (F7.27);
-- totals by their formula, in line order.
CREATE OR REPLACE FUNCTION rep.statement(code text, year_id int, as_of date, upto_seal bigint)
  RETURNS TABLE (line_code text, side text, label text, sort_order int, kind text, gross numeric, amort numeric, net numeric)
  LANGUAGE plpgsql STABLE
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_ver int := rep.layout_version(statement.code, statement.as_of);
  v     jsonb := '{}';
  v_l   record;
  v_t   text;
  v_g   numeric;
  v_a   numeric;
  v_n   numeric;
  v_s   int;
BEGIN
  IF statement.year_id IS NULL THEN
    RETURN;
  END IF;
  IF v_ver IS NULL THEN
    PERFORM rep.raise('SYNC-REP-03', 'Choose a period with a statement layout');
  END IF;
  -- rubrics: debit balance → debit_line, credit balance → credit_line; asset and charge lines take debit − credit,
  -- liability and product lines credit − debit; an amort column takes credit − debit as a deduction (F7.10)
  FOR v_l IN
    SELECT ll.line_code, ll.side,
           sum(CASE WHEN m.column_kind <> 'amort' THEN CASE WHEN ll.side IN ('actif', 'charge') THEN g.balance ELSE -g.balance END ELSE 0 END) AS gr,
           sum(CASE WHEN m.column_kind = 'amort' THEN -g.balance ELSE 0 END) AS am
      FROM rep.groups(statement.year_id, statement.as_of, statement.upto_seal) g
      CROSS JOIN LATERAL rep.map_of(statement.code, v_ver, g.account_no) m
      JOIN rep.layout_line ll ON ll.layout_code = statement.code AND ll.layout_version = v_ver
                             AND ll.line_code = CASE WHEN g.balance > 0 THEN m.debit_line ELSE m.credit_line END
     WHERE m.account_prefix IS NOT NULL AND (g.class IN (6, 7)) = (statement.code = 'cpc')
     GROUP BY ll.line_code, ll.side LOOP
    v := v || jsonb_build_object(v_l.line_code, jsonb_build_array(v_l.gr, v_l.am));
  END LOOP;
  IF statement.code = 'bilan' THEN
    -- F7.11
    SELECT coalesce(-sum(g.balance), 0) INTO v_g FROM rep.groups(statement.year_id, statement.as_of, statement.upto_seal) g
     WHERE g.class IN (6, 7);
    v := v || jsonb_build_object('P_RESULTAT', jsonb_build_array(v_g, 0));
    -- F7.27
    SELECT coalesce((v -> 'P_CAP' ->> 0)::numeric, 0) + coalesce((v -> 'P_ACTNA' ->> 0)::numeric, 0) - coalesce(sum(g.balance), 0)
      INTO v_g FROM rep.groups(statement.year_id, statement.as_of, statement.upto_seal) g
     WHERE g.account_no LIKE '3462%';
    v := v || jsonb_build_object('P_VERSE', jsonb_build_array(v_g, 0));
  END IF;
  FOR v_l IN SELECT ll.* FROM rep.layout_line ll WHERE ll.layout_code = statement.code AND ll.layout_version = v_ver
              ORDER BY ll.sort_order LOOP
    IF v_l.kind = 'total' THEN
      v_g := 0; v_a := 0;
      FOREACH v_t IN ARRAY regexp_split_to_array(btrim(v_l.formula), '\s+') LOOP
        v_s := CASE left(v_t, 1) WHEN '-' THEN -1 ELSE 1 END;
        v_g := v_g + v_s * coalesce((v -> substr(v_t, 2) ->> 0)::numeric, 0);
        v_a := v_a + v_s * coalesce((v -> substr(v_t, 2) ->> 1)::numeric, 0);
      END LOOP;
      v := v || jsonb_build_object(v_l.line_code, jsonb_build_array(v_g, v_a));
    ELSE
      v_g := coalesce((v -> v_l.line_code ->> 0)::numeric, 0);
      v_a := coalesce((v -> v_l.line_code ->> 1)::numeric, 0);
    END IF;
    v_n := v_g - v_a;
    line_code := v_l.line_code; side := v_l.side; label := v_l.label; sort_order := v_l.sort_order; kind := v_l.kind;
    gross := CASE WHEN v_l.side = 'actif' THEN round(v_g, 2) END;
    amort := CASE WHEN v_l.side = 'actif' THEN round(v_a, 2) END;
    net := round(v_n, 2);
    RETURN NEXT;
  END LOOP;
END
$$;

-- F7.13 (both grand totals present and equal, nothing unmapped)
CREATE OR REPLACE FUNCTION rep.valid(year_id int, as_of date, upto_seal bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
  RETURN NOT EXISTS (SELECT 1 FROM rep.gaps(valid.year_id, valid.as_of, valid.upto_seal))
     AND coalesce((SELECT count(*) = 2 AND bool_and(s.net IS NOT NULL) AND sum(CASE s.line_code WHEN 'A_TG' THEN s.net ELSE -s.net END) = 0
                     FROM rep.statement('bilan', valid.year_id, valid.as_of, valid.upto_seal) s
                    WHERE s.line_code IN ('A_TG', 'P_TG')), false);

-- F7.20, F7.11, F7.12, F7.13, F7.14 (STABLE: the flags and the lines read one snapshot)
CREATE OR REPLACE FUNCTION rep.bilan(year_id int, as_of date DEFAULT NULL, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (line_code text, label text, side text, kind text, gross numeric, amort numeric, net numeric, net_n1 numeric,
                 valid boolean, pending boolean)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p  record;
  v_y1 core.fiscal_year;
  v_ok boolean;
  v_pe boolean;
BEGIN
  PERFORM rep.check_reader();
  v_p := rep.period_as_of(bilan.year_id, bilan.as_of);
  v_y1 := rep.previous((v_p.y).id);
  v_ok := rep.valid((v_p.y).id, v_p.d_to, bilan.upto_seal);
  v_pe := rep.pending((v_p.y).id, bilan.upto_seal);
  RETURN QUERY
  SELECT coalesce(n.line_code, o.line_code), coalesce(n.label, o.label), coalesce(n.side, o.side), coalesce(n.kind, o.kind),
         n.gross, n.amort, n.net, o.net, v_ok, v_pe
    FROM rep.statement('bilan', (v_p.y).id, v_p.d_to, bilan.upto_seal) n
    FULL JOIN (SELECT * FROM rep.statement('bilan', v_y1.id, v_y1.ends_on, bilan.upto_seal) WHERE v_y1.id IS NOT NULL) o
      ON o.line_code = n.line_code
   ORDER BY n.sort_order NULLS LAST, o.sort_order;
END
$$;

-- F7.21, F7.13
CREATE OR REPLACE FUNCTION rep.mapping_gaps(year_id int, as_of date DEFAULT NULL, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (account_no text, party_id uuid, party_name text, balance numeric)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p record;
BEGIN
  PERFORM rep.check_reader();
  v_p := rep.period_as_of(mapping_gaps.year_id, mapping_gaps.as_of);
  RETURN QUERY SELECT g.account_no, g.party_id, pa.name, g.balance
                 FROM rep.gaps((v_p.y).id, v_p.d_to, mapping_gaps.upto_seal) g LEFT JOIN core.party pa ON pa.id = g.party_id
                ORDER BY g.account_no, pa.name NULLS FIRST;
END
$$;

-- F7.20 (each read in one snapshot)
ALTER FUNCTION rep.trial_balance(int, date, date, text, boolean, bigint) STABLE;
ALTER FUNCTION rep.general_ledger(text, text, date, date, bigint) STABLE;
ALTER FUNCTION rep.journal_report(text, date, date, bigint) STABLE;
ALTER FUNCTION rep.cpc(int, bigint) STABLE;

-- F7.23, F7.6, C16.20 (run by core.export_log as sync_engine, at the stamp's seal and period, after core checked it)
CREATE OR REPLACE FUNCTION rep.export_check(kind text, params jsonb, upto_seal bigint) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
DECLARE
  v_y    core.fiscal_year;
  v_end  date := (export_check.params ->> 'date_to')::date;
  v_gaps text;
  v_diff numeric;
BEGIN
  PERFORM core.me();
  IF export_check.kind NOT IN ('cpc', 'bilan', 'inventory_book') THEN
    RETURN;
  END IF;
  SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = (export_check.params ->> 'year_id')::int;
  IF v_y.id IS NULL OR v_end NOT BETWEEN v_y.starts_on AND v_y.ends_on THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
  IF rep.layout_version('cpc', v_end) IS NULL OR rep.layout_version('bilan', v_end) IS NULL THEN
    PERFORM rep.raise('SYNC-REP-03', 'Choose a period with a statement layout');
  END IF;
  -- F7.6 (status and the year's last seal read in one statement, after the stamp's seal was taken)
  IF export_check.kind = 'inventory_book' AND NOT (
       SELECT y.status = 'closed' AND coalesce(max(s.id), 0) <= export_check.upto_seal
         FROM core.fiscal_year y LEFT JOIN core.entry e ON e.fiscal_year_id = y.id LEFT JOIN core.entry_seal s ON s.entry_id = e.id
        WHERE y.id = v_y.id GROUP BY y.status) THEN
    PERFORM rep.raise('SYNC-REP-04', 'Close the year before exporting the inventory book');
  END IF;
  -- F7.13 (the gaps, or the difference when there is none)
  IF rep.valid(v_y.id, v_end, export_check.upto_seal) IS NOT TRUE THEN
    SELECT string_agg(g.account_no || coalesce(' ' || pa.name, '') || ' ' || core.fmt_amount(g.balance), ', ') INTO v_gaps
      FROM rep.gaps(v_y.id, v_end, export_check.upto_seal) g LEFT JOIN core.party pa ON pa.id = g.party_id;
    SELECT sum(CASE s.line_code WHEN 'A_TG' THEN s.net ELSE -s.net END) INTO v_diff
      FROM rep.statement('bilan', v_y.id, v_end, export_check.upto_seal) s WHERE s.line_code IN ('A_TG', 'P_TG');
    PERFORM rep.raise('SYNC-REP-02', 'Bilan doesn''t balance; see the mapping gaps'
                      || coalesce(': ' || v_gaps, '; difference ' || core.fmt_amount(v_diff), ''));
  END IF;
END
$$;

RESET ROLE;

-- R.29
REVOKE EXECUTE ON FUNCTION rep.period_as_of(int, date) FROM PUBLIC;

-- migrate:down
