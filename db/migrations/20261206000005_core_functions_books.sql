-- migrate:up

-- Core functions, second part: referentials, TVA rates and templates, the posting engine, drafts,
-- validation, reversal, periods, reports, exports, documents.
-- Same conventions as core_functions: refusals follow G6.3; sensitive functions (C11.12) return json,
-- the result or the error body written by core.refusal; parameter names are the API names.
-- Functions are created as sync_owner and given to sync_engine at the end.
-- A function that writes its own audit row sets `sync.audited` and puts back the value it found.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- plugin proof

-- A plugin role proves who it is to core with its own secret, which row security lets only that
-- role read. Core uses the proof to find the plugin's meta key (draft_set_meta, draft_create_lines).
CREATE TABLE core.plugin_secret (
  db_role  name PRIMARY KEY,
  secret   bytea NOT NULL CHECK (length(secret) = 32)
);
ALTER TABLE core.plugin_secret ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
GRANT SELECT ON core.plugin_secret TO sync_engine,
  sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;
CREATE POLICY sync_engine_select ON core.plugin_secret FOR SELECT TO sync_engine USING (true);
DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep',
                           'sync_close', 'sync_home', 'sync_cmd'] LOOP
    EXECUTE format('CREATE POLICY %I ON core.plugin_secret FOR SELECT TO %I USING (db_role = %L)',
                   r || '_select', r, r);
  END LOOP;
END
$$;

-- ---------------------------------------------------------------- helpers

-- Dates in messages: 29/06/2025 (G3.1).
CREATE FUNCTION core.fmt_date(d date) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN to_char(d, 'DD/MM/YYYY');

-- C6.6: Rate for a date = the code's row with the latest `valid_from` on or before that date.
CREATE FUNCTION core.tva_rate_on(code text, on_date date) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT r.rate FROM core.tva_rate r
           WHERE r.code = tva_rate_on.code AND r.valid_from <= tva_rate_on.on_date
           ORDER BY r.valid_from DESC LIMIT 1);

-- A draft with its lines, for audit rows.
CREATE FUNCTION core.draft_json(id uuid) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT to_jsonb(d) || jsonb_build_object('lines', coalesce(
            (SELECT jsonb_agg(to_jsonb(l) - 'draft_id' ORDER BY l.line_no)
               FROM core.draft_line l WHERE l.draft_id = d.id), '[]'::jsonb))
            FROM core.draft_entry d WHERE d.id = draft_json.id);

-- An entry with its lines, for audit rows.
CREATE FUNCTION core.entry_json(id bigint) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT to_jsonb(e) || jsonb_build_object('lines', coalesce(
            (SELECT jsonb_agg(to_jsonb(l) - 'entry_id' ORDER BY l.line_no)
               FROM core.entry_line l WHERE l.entry_id = e.id), '[]'::jsonb))
            FROM core.entry e WHERE e.id = entry_json.id);

-- Percent-decoding of a URL-encoded header value; null when it is not valid UTF-8.
CREATE FUNCTION core.url_decode(s text) RETURNS text
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_out bytea := ''::bytea;
  v_m   text[];
BEGIN
  IF s IS NULL THEN
    RETURN NULL;
  END IF;
  FOR v_m IN SELECT regexp_matches(s, '%[0-9A-Fa-f]{2}|[^%]+|%', 'g') LOOP
    v_out := v_out || CASE WHEN v_m[1] ~ '^%[0-9A-Fa-f]{2}$' THEN decode(substr(v_m[1], 2), 'hex')
                           ELSE convert_to(v_m[1], 'UTF8') END;
  END LOOP;
  RETURN convert_from(v_out, 'UTF8');
EXCEPTION WHEN others THEN
  RETURN NULL;
END
$$;

-- Content-Disposition for a stored file name: an ASCII fallback and the UTF-8 name, percent-encoded.
CREATE FUNCTION core.content_disposition(filename text) RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = core, pg_temp
  RETURN format('attachment; filename="%s"; filename*=UTF-8''''%s',
    regexp_replace(filename, '[^A-Za-z0-9._ -]', '_', 'g'),
    (SELECT string_agg(CASE WHEN c ~ '^[A-Za-z0-9._-]$' THEN c
                            ELSE upper(regexp_replace(encode(convert_to(c, 'UTF8'), 'hex'), '(..)', '%\1', 'g')) END,
                       '' ORDER BY n)
       FROM regexp_split_to_table(filename, '') WITH ORDINALITY AS t(c, n)));

-- The meta key of the plugin whose role and secret are given; else SYNC-PERM-01.
CREATE FUNCTION core.plugin_meta_key(db_role name, secret bytea) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_key text;
BEGIN
  SELECT p.meta_key INTO v_key
    FROM core.plugin_secret s
    JOIN core.plugin p ON p.db_role = s.db_role
   WHERE s.db_role = plugin_meta_key.db_role AND s.secret = plugin_meta_key.secret;
  IF v_key IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  RETURN v_key;
END
$$;

-- ---------------------------------------------------------------- company and journals

-- C5.23: `core.company_update(fields jsonb)`: caller `finance_manager`.
CREATE FUNCTION core.company_update(fields jsonb) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  f jsonb := company_update.fields;
  k text;
BEGIN
  PERFORM core.me_as('finance_manager');
  IF jsonb_typeof(f) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'fields must be a JSON object';
  END IF;
  FOR k IN SELECT jsonb_object_keys(f) LOOP
    IF k IN ('mode', 'demo_today') THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
    ELSIF k NOT IN ('name', 'legal_form', 'address', 'city', 'ice', 'if_number', 'rc_number', 'tp_number',
                    'cnss_number', 'capital', 'phone', 'email') THEN
      RAISE EXCEPTION USING ERRCODE = 'undefined_column', MESSAGE = format('Unknown company field %s', k);
    END IF;
  END LOOP;
  -- C5.3: `finance_manager` edits the company through `core.company_update(fields jsonb)` (audited), except `mode` and `demo_today`.
  -- Blank text becomes null; the row trigger writes the audit row.
  UPDATE core.company c SET
    name        = CASE WHEN f ? 'name'        THEN nullif(btrim(f ->> 'name'), '')        ELSE c.name END,
    legal_form  = CASE WHEN f ? 'legal_form'  THEN nullif(btrim(f ->> 'legal_form'), '')  ELSE c.legal_form END,
    address     = CASE WHEN f ? 'address'     THEN nullif(btrim(f ->> 'address'), '')     ELSE c.address END,
    city        = CASE WHEN f ? 'city'        THEN nullif(btrim(f ->> 'city'), '')        ELSE c.city END,
    ice         = CASE WHEN f ? 'ice'         THEN nullif(btrim(f ->> 'ice'), '')         ELSE c.ice END,
    if_number   = CASE WHEN f ? 'if_number'   THEN nullif(btrim(f ->> 'if_number'), '')   ELSE c.if_number END,
    rc_number   = CASE WHEN f ? 'rc_number'   THEN nullif(btrim(f ->> 'rc_number'), '')   ELSE c.rc_number END,
    tp_number   = CASE WHEN f ? 'tp_number'   THEN nullif(btrim(f ->> 'tp_number'), '')   ELSE c.tp_number END,
    cnss_number = CASE WHEN f ? 'cnss_number' THEN nullif(btrim(f ->> 'cnss_number'), '') ELSE c.cnss_number END,
    capital     = CASE WHEN f ? 'capital'     THEN (f ->> 'capital')::numeric             ELSE c.capital END,
    phone       = CASE WHEN f ? 'phone'       THEN nullif(btrim(f ->> 'phone'), '')       ELSE c.phone END,
    email       = CASE WHEN f ? 'email'       THEN nullif(btrim(f ->> 'email'), '')       ELSE c.email END
   WHERE c.id = 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No company profile';
  END IF;
END
$$;

-- C5.6: `core.company_ready_for_sales()` returns the missing company fields among ICE, IF, RC, address.
CREATE FUNCTION core.company_ready_for_sales() RETURNS SETOF text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT x.field
    FROM (VALUES (1, 'ICE'), (2, 'IF'), (3, 'RC'), (4, 'address')) x(n, field)
    LEFT JOIN core.company c ON c.id = 1
   WHERE nullif(btrim(CASE x.field WHEN 'ICE' THEN c.ice::text WHEN 'IF' THEN c.if_number
                                   WHEN 'RC' THEN c.rc_number ELSE c.address END), '') IS NULL
   ORDER BY x.n;
$$;

-- C5.22: `core.journal_create(code, label, kind, account_no)` and `core.journal_update(code, label, active)`: caller `finance_manager`.
CREATE FUNCTION core.journal_create(code text, label text, kind text, account_no text DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  -- C5.9: `finance_manager` creates journals (code matches `^[A-Z]{2,4}$`, never changes) and edits labels.
  INSERT INTO core.journal (code, label, kind, account_no)
  VALUES (journal_create.code, btrim(journal_create.label), journal_create.kind, journal_create.account_no)
  ON CONFLICT (code) DO NOTHING;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
END
$$;

-- Null arguments keep the current value.
CREATE FUNCTION core.journal_update(code text, label text DEFAULT NULL, active boolean DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  UPDATE core.journal j
     SET label  = coalesce(nullif(btrim(journal_update.label), ''), j.label),
         active = coalesce(journal_update.active, j.active)
   WHERE j.code = journal_update.code;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such journal';
  END IF;
END
$$;

-- ---------------------------------------------------------------- fiscal years

-- C5.21: `core.fiscal_year_open`: caller `finance_manager`; returns the year id.
CREATE FUNCTION core.fiscal_year_open(label text, starts_on date, ends_on date) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_id  int;
  v_s   date;
  v_e   date;
  v_n   int := 0;
BEGIN
  PERFORM core.me_as('finance_manager');
  -- C5.13: `finance_manager` opens only the first fiscal year, with `core.fiscal_year_open(label, starts_on, ends_on)`; refused when any fiscal year exists.
  IF EXISTS (SELECT 1 FROM core.fiscal_year) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  INSERT INTO core.fiscal_year (label, starts_on, ends_on)
  VALUES (btrim(fiscal_year_open.label), fiscal_year_open.starts_on, fiscal_year_open.ends_on)
  RETURNING id INTO v_id;
  -- C5.20: Opening a fiscal year creates all its periods, `open`.
  -- C5.18: Periods are calendar months cut at the fiscal year's edges (a year from 15/03 starts with 15/03–31/03 and ends with 01/03–14/03).
  v_s := fiscal_year_open.starts_on;
  WHILE v_s <= fiscal_year_open.ends_on LOOP
    v_e := least((date_trunc('month', v_s) + interval '1 month' - interval '1 day')::date, fiscal_year_open.ends_on);
    INSERT INTO core.period (fiscal_year_id, starts_on, ends_on) VALUES (v_id, v_s, v_e);
    v_n := v_n + 1;
    v_s := v_e + 1;
  END LOOP;
  PERFORM core.audit('period', 'fiscal_year_open', 'fiscal_year', v_id::text, NULL,
                     jsonb_build_object('label', btrim(fiscal_year_open.label), 'starts_on', fiscal_year_open.starts_on,
                                        'ends_on', fiscal_year_open.ends_on, 'periods', v_n), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- ---------------------------------------------------------------- deactivation checks

-- C3.12 (balance, template lines and journal defaults; the bank plugin checks its own accounts).
-- Sub-accounts count with the account: their balance rolls up by number prefix.
CREATE FUNCTION core.t_account_deactivate() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_bal  numeric;
  v_used text;
BEGIN
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_bal
    FROM core.entry_line l
    JOIN core.entry e ON e.id = l.entry_id
    JOIN core.fiscal_year y ON y.id = e.fiscal_year_id AND y.status = 'open'
   WHERE left(l.account_no, length(NEW.number)) = NEW.number;
  IF v_bal <> 0 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = format('Account still has a balance of %s', core.fmt_amount(v_bal)), HINT = 'SYNC-REF-04';
  END IF;
  SELECT 'template ' || tl.template_code INTO v_used
    FROM core.template_line tl
    JOIN core.template t ON t.code = tl.template_code AND t.version = tl.template_version AND t.active
   WHERE tl.account_no = NEW.number OR tl.allowed_prefix = NEW.number
   ORDER BY tl.template_code LIMIT 1;
  IF v_used IS NULL THEN
    SELECT 'journal ' || j.code INTO v_used FROM core.journal j WHERE j.account_no = NEW.number ORDER BY j.code LIMIT 1;
  END IF;
  IF v_used IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = format('Account is in use by %s', v_used), HINT = 'SYNC-REF-04';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_deactivate BEFORE UPDATE OF active ON core.account
  FOR EACH ROW WHEN (OLD.active AND NOT NEW.active) EXECUTE FUNCTION core.t_account_deactivate();

-- ---------------------------------------------------------------- reports

-- C13.11: `core.trial_balance(date_from, date_to, with_drafts, upto_seal)`: caller books readers.
-- C13.7: Trial balance for a date range: per account opening, debit, credit, closing; totals.
-- C13.6: Balances by account and by (account, party) for a date range; opening balance from the start of the fiscal year.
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
    -- C13.8: Every report function takes an optional `upto_seal`: only entries whose seal id ≤ it count. GUARD: pin by seal id, not entry id; seal order = commit order, entry ids are not.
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

-- C13.12: `core.account_balance(account_no, date_from, date_to, upto_seal)`: caller books readers.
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

-- C13.13: `core.party_balance(party_id, as_of, upto_seal)`: caller books readers; one row per collective account.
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

CREATE FUNCTION core.t_party_deactivate() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_bal numeric;
BEGIN
  -- C4.8: Deactivation is refused while `core.party_balance(party_id, core.today())` is non-zero on any collective account (`SYNC-REF-05`).
  SELECT b.balance INTO v_bal FROM core.party_balance(NEW.id, core.today()) b
   WHERE b.balance <> 0 ORDER BY b.account_no LIMIT 1;
  IF v_bal IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = format('Party still has a balance of %s', core.fmt_amount(v_bal)), HINT = 'SYNC-REF-05';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_deactivate BEFORE UPDATE OF active ON core.party
  FOR EACH ROW WHEN (OLD.active AND NOT NEW.active) EXECUTE FUNCTION core.t_party_deactivate();

-- ---------------------------------------------------------------- TVA rates and templates

-- C6.45: `core.tva_rate_add(code, rate, valid_from, label)`: caller `finance_manager`; returns id.
CREATE FUNCTION core.tva_rate_add(code text, rate numeric, valid_from date, label text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_r    core.tva_rate;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF EXISTS (SELECT 1 FROM core.tva_rate r
                WHERE r.code = tva_rate_add.code AND r.valid_from = tva_rate_add.valid_from) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    INSERT INTO core.tva_rate (code, rate, valid_from, label)
    VALUES (tva_rate_add.code, tva_rate_add.rate, tva_rate_add.valid_from, btrim(tva_rate_add.label))
    RETURNING * INTO v_r;
    PERFORM core.audit('rule', 'tva_rate_add', 'tva_rate', v_r.id::text, NULL, to_jsonb(v_r), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_r.id);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('tva_rate_add', 'tva_rate', tva_rate_add.code, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- C6.46: `core.template_publish(code, label, journal, lines jsonb)` returns the version; `core.template_retire(code)`: caller `finance_manager`.
-- `lines`: array of {side, account_source, account_no, account_param, allowed_prefix, amount_kind, with_party}, in line order.
CREATE FUNCTION core.template_publish(code text, label text, journal text, lines jsonb) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud     text := current_setting('sync.audited', true);
  v_old     core.template;
  v_version int;
  v_jacc    text;
  v_l       core.template_line;
  v_k       record;
  v_st      text;
  v_msg     text;
  v_hint    text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF jsonb_typeof(template_publish.lines) IS DISTINCT FROM 'array' THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'lines must be a JSON array';
    END IF;
    PERFORM 1 FROM core.template t WHERE t.code = template_publish.code FOR UPDATE;
    SELECT t.* INTO v_old FROM core.template t WHERE t.code = template_publish.code AND t.active;
    SELECT coalesce(max(t.version), 0) + 1 INTO v_version FROM core.template t WHERE t.code = template_publish.code;

    PERFORM set_config('sync.audited', 'on', true);
    -- C6.14: Publishing creates version n+1 and retires version n; only `core.template.active` ever changes on a template row; one active version per code.
    UPDATE core.template t SET active = false WHERE t.code = template_publish.code AND t.active;
    INSERT INTO core.template (code, version, label, journal_code)
    VALUES (template_publish.code, v_version, btrim(template_publish.label), template_publish.journal);
    INSERT INTO core.template_line (template_code, template_version, line_no, side, account_source, account_no,
                                    account_param, allowed_prefix, amount_kind, with_party)
    SELECT template_publish.code, v_version, x.n, x.l ->> 'side', x.l ->> 'account_source', x.l ->> 'account_no',
           x.l ->> 'account_param', x.l ->> 'allowed_prefix', x.l ->> 'amount_kind',
           coalesce((x.l ->> 'with_party')::boolean, false)
      FROM jsonb_array_elements(template_publish.lines) WITH ORDINALITY x(l, n);

    -- C6.17: At publish every fixed account is postable and every allowed prefix exists.
    SELECT j.account_no INTO v_jacc FROM core.journal j WHERE j.code = template_publish.journal;
    FOR v_l IN SELECT tl.* FROM core.template_line tl
                WHERE tl.template_code = template_publish.code AND tl.template_version = v_version
                ORDER BY tl.line_no LOOP
      IF v_l.account_source = 'fixed' AND NOT core.is_postable(v_l.account_no) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('Account %s can''t take entries (inactive or has sub-accounts)', v_l.account_no),
          HINT = 'SYNC-ECR-03';
      END IF;
      IF v_l.account_source = 'param' AND NOT EXISTS (
           SELECT 1 FROM core.account a
            WHERE a.active AND left(a.number, length(v_l.allowed_prefix)) = v_l.allowed_prefix) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('Account %s not allowed here (expects %s…)', v_l.allowed_prefix, v_l.allowed_prefix),
          HINT = 'SYNC-RULE-02';
      END IF;
      IF v_l.account_source = 'journal' AND v_jacc IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('Account {journal} not allowed here (expects a bank or cash journal…)'),
          HINT = 'SYNC-RULE-02';
      END IF;
    END LOOP;

    -- C6.16: At publish the template balances by construction: debit kinds match credit kinds under `ttc = ht + tva`, and `amount` appears on both sides (`SYNC-RULE-04`).
    SELECT count(*) AS n,
           sum(CASE WHEN tl.amount_kind IN ('ht', 'ttc') THEN CASE tl.side WHEN 'D' THEN 1 ELSE -1 END ELSE 0 END) AS h,
           sum(CASE WHEN tl.amount_kind IN ('tva', 'ttc') THEN CASE tl.side WHEN 'D' THEN 1 ELSE -1 END ELSE 0 END) AS t,
           sum(CASE WHEN tl.amount_kind = 'amount' THEN CASE tl.side WHEN 'D' THEN 1 ELSE -1 END ELSE 0 END) AS a
      INTO v_k
      FROM core.template_line tl
     WHERE tl.template_code = template_publish.code AND tl.template_version = v_version;
    IF v_k.n < 2 OR v_k.h <> 0 OR v_k.t <> 0 OR v_k.a <> 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Template doesn''t balance', HINT = 'SYNC-RULE-04';
    END IF;

    PERFORM core.audit('rule', 'template_publish', 'template', template_publish.code || '/' || v_version,
      CASE WHEN v_old.code IS NOT NULL THEN jsonb_build_object('active_version', v_old.version) END,
      (SELECT to_jsonb(t) || jsonb_build_object('lines',
                (SELECT jsonb_agg(to_jsonb(tl) - 'template_code' - 'template_version' ORDER BY tl.line_no)
                   FROM core.template_line tl
                  WHERE tl.template_code = t.code AND tl.template_version = t.version))
         FROM core.template t WHERE t.code = template_publish.code AND t.version = v_version),
      NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_version);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('template_publish', 'template', template_publish.code, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- Retires the active version; no-op when none is active.
CREATE FUNCTION core.template_retire(code text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_ver  int;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF NOT EXISTS (SELECT 1 FROM core.template t WHERE t.code = template_retire.code) THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such template';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.template t SET active = false
     WHERE t.code = template_retire.code AND t.active
    RETURNING t.version INTO v_ver;
    IF v_ver IS NOT NULL THEN
      PERFORM core.audit('rule', 'template_retire', 'template', template_retire.code || '/' || v_ver,
                         jsonb_build_object('active', true), jsonb_build_object('active', false), NULL);
    END IF;
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('template_retire', 'template', template_retire.code, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- engine

-- An account chosen for a template line, checked against the line.
CREATE FUNCTION core.engine_account(l core.template_line, item_accounts jsonb, params_accounts jsonb,
                                    journal_account text) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_acc text;
BEGIN
  IF l.account_source = 'fixed' THEN
    RETURN l.account_no;
  ELSIF l.account_source = 'journal' THEN
    RETURN journal_account;
  END IF;
  v_acc := coalesce(item_accounts ->> l.account_param, params_accounts ->> l.account_param);
  -- C6.34: Engine step 1: load the template version; every chosen account is postable and under its prefix (`SYNC-RULE-02`).
  IF v_acc IS NULL OR left(v_acc, length(l.allowed_prefix)) <> l.allowed_prefix OR NOT core.is_postable(v_acc) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Account %s not allowed here (expects %s…)', coalesce(v_acc, '—'), l.allowed_prefix),
      HINT = 'SYNC-RULE-02';
  END IF;
  RETURN v_acc;
END
$$;

-- C6.39 (account prefixes in tva.nondeductible_prefix, read once the tva plugin exists).
CREATE FUNCTION core.engine_excluded(account_no text, on_date date) RETURNS boolean
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_hit boolean;
BEGIN
  IF to_regclass('tva.nondeductible_prefix') IS NULL THEN
    RETURN false;
  END IF;
  EXECUTE 'SELECT EXISTS (SELECT 1 FROM tva.nondeductible_prefix x
                           WHERE left($1, length(x.account_prefix)) = x.account_prefix AND x.valid_from <= $2)'
    INTO v_hit USING account_no, on_date;
  RETURN v_hit;
END
$$;

-- C6.32: Engine = `core.engine_lines(template, version, params) returns setof draft line`.
-- C6.33: Engine input: template, date, party, label, piece ref, document, and either `items` (HT, TVA code, chosen accounts) or one `amount`.
-- C6.43: The engine never writes to the ledger.
-- params: date (default today), journal (default the template's), party_id, deductible (default true),
--   items [{ht, tva_code, accounts {param: account}}], tax_override {code: amount},
--   amount, tva_code (carried by `amount` lines with a party), accounts {param: account}.
-- A purchase template is one with a `tva` line on an account under 3455 (TVA récupérable).
-- Lines come back without id and draft_id.
CREATE FUNCTION core.engine_lines(template text, version int, params jsonb) RETURNS SETOF core.draft_line
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p          jsonb := coalesce(engine_lines.params, '{}'::jsonb);
  v_t        core.template;
  v_j        core.journal;
  v_tkind    text;
  v_date     date;
  v_party    core.party;
  v_purchase boolean;
  v_nd_all   boolean;
  v_needs_items  boolean;
  v_needs_amount boolean;
  v_items    jsonb := '[]'::jsonb;
  v_codes    jsonb := '{}'::jsonb;
  v_out      jsonb := '[]'::jsonb;
  v_it       jsonb;
  v_n        bigint;
  v_ht       numeric;
  v_code     text;
  v_rate     numeric;
  v_nd       boolean;
  v_accs     jsonb;
  v_acc      text;
  v_l        core.template_line;
  v_c        record;
  v_tax      numeric;
  v_ov       numeric;
  v_nd_tax   numeric;
  v_ttc      numeric := 0;
  v_amount   numeric;
  v_amt_code text;
BEGIN
  PERFORM core.me();
  SELECT x.* INTO v_t FROM core.template x
   WHERE x.code = engine_lines.template AND x.version = engine_lines.version;
  IF v_t.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such template version';
  END IF;
  -- C6.12: A template has code, version, label, journal and lines; the caller may use another journal of the same kind.
  SELECT x.kind INTO v_tkind FROM core.journal x WHERE x.code = v_t.journal_code;
  SELECT x.* INTO v_j FROM core.journal x WHERE x.code = coalesce(p ->> 'journal', v_t.journal_code);
  IF v_j.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such journal';
  END IF;
  IF v_j.kind <> v_tkind THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
      MESSAGE = format('Journal %s is not of kind %s', v_j.code, v_tkind);
  END IF;
  -- C6.7: The document date picks the rate, never the typing date.
  v_date := coalesce((p ->> 'date')::date, core.today());
  IF p ->> 'party_id' IS NOT NULL THEN
    SELECT x.* INTO v_party FROM core.party x WHERE x.id = (p ->> 'party_id')::uuid;
    IF v_party.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
    END IF;
  END IF;

  v_purchase := EXISTS (SELECT 1 FROM core.template_line l
                         WHERE l.template_code = v_t.code AND l.template_version = v_t.version
                           AND l.amount_kind = 'tva' AND left(l.account_no, 4) = '3455');
  v_nd_all := v_purchase AND (coalesce((p ->> 'deductible')::boolean, true) = false
                              OR (v_party.id IS NOT NULL AND v_party.ice IS NULL));
  SELECT bool_or(l.amount_kind IN ('ht', 'tva', 'ttc')), bool_or(l.amount_kind = 'amount')
    INTO v_needs_items, v_needs_amount
    FROM core.template_line l WHERE l.template_code = v_t.code AND l.template_version = v_t.version;

  IF v_needs_items THEN
    IF jsonb_typeof(p -> 'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p -> 'items') = 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'items are required';
    END IF;
    FOR v_it, v_n IN SELECT x.e, x.o FROM jsonb_array_elements(p -> 'items') WITH ORDINALITY x(e, o) LOOP
      v_ht := (v_it ->> 'ht')::numeric;
      v_code := v_it ->> 'tva_code';
      -- C6.35: Engine step 2: per item, HT ≥ 0,01; rate for (code, date) or `SYNC-RULE-01`.
      IF v_ht IS NULL OR v_ht < 0.01 OR v_ht <> round(v_ht, 2) THEN
        RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
          MESSAGE = format('Item %s: HT must be at least 0,01, with at most 2 decimals', v_n);
      END IF;
      v_rate := core.tva_rate_on(v_code, v_date);
      -- C6.8: No rate for the code and date → `SYNC-RULE-01` naming the code and the date.
      IF v_rate IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('No TVA rate %s on date %s', coalesce(v_code, '—'), core.fmt_date(v_date)),
          HINT = 'SYNC-RULE-01';
      END IF;
      v_nd := v_nd_all;
      v_accs := '{}'::jsonb;
      FOR v_l IN SELECT l.* FROM core.template_line l
                  WHERE l.template_code = v_t.code AND l.template_version = v_t.version AND l.amount_kind = 'ht'
                  ORDER BY l.line_no LOOP
        v_acc := core.engine_account(v_l, v_it -> 'accounts', p -> 'accounts', v_j.account_no);
        v_accs := v_accs || jsonb_build_object(v_l.line_no::text, v_acc);
        IF v_purchase AND NOT v_nd AND core.engine_excluded(v_acc, v_date) THEN
          v_nd := true;
        END IF;
      END LOOP;
      v_items := v_items || jsonb_build_array(jsonb_build_object(
        'ht', v_ht, 'code', v_code, 'rate', v_rate, 'nd', v_nd, 'accs', v_accs));
    END LOOP;
  ELSE
    -- param accounts of `amount` lines are checked here.
    FOR v_l IN SELECT l.* FROM core.template_line l
                WHERE l.template_code = v_t.code AND l.template_version = v_t.version
                ORDER BY l.line_no LOOP
      PERFORM core.engine_account(v_l, NULL, p -> 'accounts', v_j.account_no);
    END LOOP;
  END IF;

  IF jsonb_typeof(p -> 'tax_override') = 'object' AND p -> 'tax_override' <> '{}'::jsonb THEN
    IF NOT v_purchase THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Printed TVA applies to purchases only';
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_object_keys(p -> 'tax_override') k
                WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) i WHERE i ->> 'code' = k)) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Printed TVA for a code with no item';
    END IF;
  END IF;

  -- Per code: tax once, then its non-deductible share.
  FOR v_c IN SELECT i ->> 'code' AS code,
                    sum((i ->> 'ht')::numeric) AS code_ht,
                    count(*) AS n,
                    sum(CASE WHEN (i ->> 'nd')::boolean THEN (i ->> 'ht')::numeric ELSE 0 END) AS nd_ht,
                    min((i ->> 'rate')::numeric) AS rate
               FROM jsonb_array_elements(v_items) i
              GROUP BY 1 ORDER BY 1 LOOP
    -- C6.37: Engine step 4: `tva` lines: one per code with rate > 0: `round(sum_ht × rate, 2)` once per code, carrying the code.
    v_tax := round(v_c.code_ht * v_c.rate, 2);
    IF p -> 'tax_override' ? v_c.code THEN
      v_ov := (p -> 'tax_override' ->> v_c.code)::numeric;
      IF v_ov IS NULL OR v_ov < 0 OR v_ov <> round(v_ov, 2) THEN
        RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
          MESSAGE = format('Printed TVA for %s must be an amount with at most 2 decimals', v_c.code);
      END IF;
      -- C6.38: Purchases may replace a code's computed tax with the supplier's printed amount if within ±0,01 × number of items of that code; else `SYNC-RULE-05`.
      IF abs(v_ov - v_tax) > 0.01 * v_c.n THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('Printed TVA %s differs from computed %s by more than %s',
                           core.fmt_amount(v_ov), core.fmt_amount(v_tax), core.fmt_amount(0.01 * v_c.n)),
          HINT = 'SYNC-RULE-05';
      END IF;
      v_tax := v_ov;
    END IF;
    v_nd_tax := CASE WHEN v_c.nd_ht = 0 THEN 0
                     WHEN v_c.nd_ht = v_c.code_ht THEN v_tax
                     ELSE round(v_tax * v_c.nd_ht / v_c.code_ht, 2) END;
    v_codes := v_codes || jsonb_build_object(v_c.code, jsonb_build_object(
      'tax', v_tax, 'nd_ht', v_c.nd_ht, 'nd_tax', v_nd_tax));
    -- C6.41: Engine step 6: `ttc` = Σ `ht` lines + Σ `tva` lines, never rounded on its own; `amount` = `params.amount`.
    v_ttc := v_ttc + v_c.code_ht + v_tax;
  END LOOP;

  IF v_needs_amount THEN
    v_amount := (p ->> 'amount')::numeric;
    IF v_amount IS NULL OR v_amount < 0.01 OR v_amount <> round(v_amount, 2) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
        MESSAGE = 'amount must be at least 0,01, with at most 2 decimals';
    END IF;
    v_amt_code := p ->> 'tva_code';
    IF v_amt_code IS NOT NULL AND core.tva_rate_on(v_amt_code, v_date) IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422',
        MESSAGE = format('No TVA rate %s on date %s', v_amt_code, core.fmt_date(v_date)), HINT = 'SYNC-RULE-01';
    END IF;
  END IF;

  FOR v_l IN SELECT l.* FROM core.template_line l
              WHERE l.template_code = v_t.code AND l.template_version = v_t.version
              ORDER BY l.line_no LOOP
    IF v_l.amount_kind = 'ht' THEN
      -- C6.36: Engine step 3: `ht` lines: one line per (resolved account, TVA code), HT summed over items, carrying the code.
      -- C6.39 (supplier without ICE, or `deductible = false`, or an excluded account; purchase templates only).
      -- C6.40: Split of non-deductible tax over several base lines: `round(tax × line_ht / code_ht, 2)`; the remaining cent goes to the largest line, the first by line order on a tie.
      v_out := v_out || coalesce((
        SELECT jsonb_agg(jsonb_build_object('l', v_l.line_no, 'k', r.k, 'side', v_l.side, 'account_no', r.account,
                                            'with_party', v_l.with_party, 'tax_code', r.code,
                                            'amt', r.ht + r.share + CASE WHEN r.nd AND r.rk = 1 THEN r.nd_tax - r.shares ELSE 0 END))
          FROM (
            SELECT s.*, sum(s.share) OVER (PARTITION BY s.code) AS shares,
                   row_number() OVER (PARTITION BY s.code, s.nd ORDER BY s.ht DESC, s.k) AS rk
              FROM (
                SELECT g.*, row_number() OVER (ORDER BY g.account, g.code, g.nd) AS k,
                       (v_codes -> g.code ->> 'nd_tax')::numeric AS nd_tax,
                       CASE WHEN g.nd THEN round((v_codes -> g.code ->> 'nd_tax')::numeric * g.ht
                                                 / (v_codes -> g.code ->> 'nd_ht')::numeric, 2)
                            ELSE 0 END AS share
                  FROM (
                    SELECT i -> 'accs' ->> v_l.line_no::text AS account, i ->> 'code' AS code,
                           (i ->> 'nd')::boolean AS nd, sum((i ->> 'ht')::numeric) AS ht
                      FROM jsonb_array_elements(v_items) i
                     GROUP BY 1, 2, 3) g) s) r), '[]'::jsonb);
    ELSIF v_l.amount_kind = 'tva' THEN
      v_acc := core.engine_account(v_l, NULL, p -> 'accounts', v_j.account_no);
      v_out := v_out || coalesce((
        SELECT jsonb_agg(jsonb_build_object('l', v_l.line_no, 'k', x.k, 'side', v_l.side, 'account_no', v_acc,
                                            'with_party', v_l.with_party, 'tax_code', x.code, 'amt', x.amt))
          FROM (SELECT c.key AS code, (c.value ->> 'tax')::numeric - (c.value ->> 'nd_tax')::numeric AS amt,
                       row_number() OVER (ORDER BY c.key) AS k
                  FROM jsonb_each(v_codes) c) x), '[]'::jsonb);
    ELSE
      v_acc := core.engine_account(v_l, NULL, p -> 'accounts', v_j.account_no);
      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'l', v_l.line_no, 'k', 1, 'side', v_l.side, 'account_no', v_acc, 'with_party', v_l.with_party,
        'tax_code', CASE WHEN v_l.amount_kind = 'amount' AND v_l.with_party THEN v_amt_code END,
        'amt', CASE v_l.amount_kind WHEN 'ttc' THEN v_ttc ELSE v_amount END));
    END IF;
  END LOOP;

  -- C6.42: Engine step 7: drop zero lines (a 0 % code makes no tax line; its base line stays); number lines in template order.
  RETURN QUERY
  SELECT NULL::uuid, NULL::uuid,
         (row_number() OVER (ORDER BY o.l, o.k))::smallint,
         o.account_no,
         CASE WHEN o.with_party THEN v_party.id END,
         NULL::text,
         o.tax_code,
         (CASE o.side WHEN 'D' THEN o.amt ELSE 0 END)::numeric(14,2),
         (CASE o.side WHEN 'C' THEN o.amt ELSE 0 END)::numeric(14,2)
    FROM jsonb_to_recordset(v_out) AS o(l int, k int, side text, account_no text, with_party boolean,
                                        tax_code text, amt numeric)
   WHERE o.amt <> 0
   ORDER BY o.l, o.k;
END
$$;

-- C6.47: `core.template_preview(code, params jsonb)`: caller `accountant`; returns lines.
-- C6.44: `core.template_preview` writes nothing.
CREATE FUNCTION core.template_preview(code text, params jsonb) RETURNS SETOF core.draft_line
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_t core.template;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT t.* INTO v_t FROM core.template t WHERE t.code = template_preview.code AND t.active;
  IF v_t.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No active template with this code';
  END IF;
  RETURN QUERY SELECT * FROM core.engine_lines(v_t.code, v_t.version, template_preview.params);
END
$$;

-- ---------------------------------------------------------------- draft problems

-- Core problems of one draft, in validation check order (checks 5 to 9), then warnings.
-- `state` is the SQLSTATE a refusal on that problem raises.
CREATE FUNCTION core.draft_core_problems(id uuid)
  RETURNS TABLE (ord int, severity text, code text, state text, message text)
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d     core.draft_entry;
  v_n     int;
  v_diff  numeric;
  v_l     record;
  v_jacc  text;
  v_p     core.period;
  v_y     core.fiscal_year;
  v_first int;
  v_tgt   record;
  v_dup   text;
BEGIN
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_core_problems.id;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;

  -- C8.9: Check 5: at least 2 lines (`SYNC-ECR-02`); total debit = total credit (`SYNC-ECR-01`).
  -- C7.9: An unbalanced draft can be saved, not submitted (`SYNC-ECR-01`); the UI shows the difference.
  SELECT count(*), coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0) INTO v_n, v_diff
    FROM core.draft_line l WHERE l.draft_id = v_d.id;
  IF v_n < 2 THEN
    ord := 1; severity := 'block'; code := 'SYNC-ECR-02'; state := 'PT422';
    message := 'An entry needs at least two lines';
    RETURN NEXT;
  END IF;
  IF v_diff <> 0 THEN
    ord := 2; severity := 'block'; code := 'SYNC-ECR-01'; state := 'PT422';
    message := format('Debit and credit differ by %s', core.fmt_amount(abs(v_diff)));
    RETURN NEXT;
  END IF;

  -- C8.10: Check 6: every account postable and active (`SYNC-ECR-03`); party on collective accounts (`SYNC-ECR-04`); bank and cash journals touch their account (`SYNC-ECR-13`).
  FOR v_l IN SELECT l.line_no, l.account_no, l.party_id, a.needs_party
               FROM core.draft_line l LEFT JOIN core.account a ON a.number = l.account_no
              WHERE l.draft_id = v_d.id ORDER BY l.line_no LOOP
    IF NOT core.is_postable(v_l.account_no) THEN
      ord := 3; severity := 'block'; code := 'SYNC-ECR-03'; state := 'PT422';
      message := format('Account %s can''t take entries (inactive or has sub-accounts)', v_l.account_no);
      RETURN NEXT;
    ELSIF v_l.needs_party AND v_l.party_id IS NULL THEN
      ord := 3; severity := 'block'; code := 'SYNC-ECR-04'; state := 'PT422';
      message := format('Account %s needs a customer or supplier', v_l.account_no);
      RETURN NEXT;
    END IF;
  END LOOP;
  SELECT j.account_no INTO v_jacc FROM core.journal j WHERE j.code = v_d.journal_code AND j.kind IN ('bank', 'cash');
  IF v_jacc IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM core.draft_line l
        WHERE l.draft_id = v_d.id AND left(l.account_no, length(v_jacc)) = v_jacc) THEN
    ord := 4; severity := 'block'; code := 'SYNC-ECR-13'; state := 'PT422';
    message := format('A bank or cash entry must use the journal''s account %s', v_jacc);
    RETURN NEXT;
  END IF;

  -- C8.11: Check 7: piece ref present (`SYNC-ECR-05`).
  -- C7.12: Piece ref is required to submit (`SYNC-ECR-05`).
  IF nullif(btrim(v_d.piece_ref), '') IS NULL THEN
    ord := 5; severity := 'block'; code := 'SYNC-ECR-05'; state := 'PT422';
    message := 'Add the piece reference';
    RETURN NEXT;
  END IF;

  -- C8.12: Check 8: date ≤ today (`SYNC-ECR-08`), inside an open period (`SYNC-ECR-06`, naming the first open period) of the open fiscal year (`SYNC-ECR-07`).
  SELECT x.* INTO v_p FROM core.period x WHERE v_d.entry_date BETWEEN x.starts_on AND x.ends_on;
  SELECT f.* INTO v_y FROM core.fiscal_year f WHERE f.id = v_p.fiscal_year_id;
  IF v_d.entry_date > core.today() THEN
    ord := 6; severity := 'block'; code := 'SYNC-ECR-08'; state := 'PT422';
    message := 'Date is after today';
    RETURN NEXT;
  ELSIF v_p.id IS NULL OR v_y.status <> 'open' THEN
    ord := 6; severity := 'block'; code := 'SYNC-ECR-07'; state := 'PT409';
    message := 'No open fiscal year for this date';
    RETURN NEXT;
  ELSIF v_p.status <> 'open' THEN
    SELECT x.id INTO v_first FROM core.period x
     WHERE x.fiscal_year_id = v_y.id AND x.status = 'open' ORDER BY x.starts_on LIMIT 1;
    ord := 6; severity := 'block'; code := 'SYNC-ECR-06'; state := 'PT409';
    message := format('Month %s is closed; date it in %s', core.fmt_period(v_p.id),
                      coalesce(core.fmt_period(v_first), 'the next fiscal year'));
    RETURN NEXT;
  END IF;

  -- C8.13: Check 9, reversals: target not already reversed (`SYNC-ECR-11`), not a reversal and not an opening entry (`SYNC-ECR-12`).
  IF v_d.reverses_entry_id IS NOT NULL THEN
    SELECT e.reverses_entry_id, j.kind INTO v_tgt
      FROM core.entry e JOIN core.journal j ON j.code = e.journal_code
     WHERE e.id = v_d.reverses_entry_id;
    IF EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = v_d.reverses_entry_id) THEN
      ord := 7; severity := 'block'; code := 'SYNC-ECR-11'; state := 'PT409';
      message := 'Already reversed, or a reversal is pending';
      RETURN NEXT;
    ELSIF v_tgt.reverses_entry_id IS NOT NULL OR v_tgt.kind = 'opening' THEN
      ord := 7; severity := 'block'; code := 'SYNC-ECR-12'; state := 'PT422';
      message := 'Reversals and opening entries can''t be reversed';
      RETURN NEXT;
    END IF;
  END IF;

  -- C7.14: Same party and same piece ref already posted or in another live draft → warning "possible duplicate".
  IF nullif(btrim(v_d.piece_ref), '') IS NOT NULL THEN
    SELECT coalesce(
      (SELECT e.ref FROM core.entry e JOIN core.entry_line el ON el.entry_id = e.id
        WHERE lower(btrim(e.piece_ref)) = lower(btrim(v_d.piece_ref))
          AND e.id IS DISTINCT FROM v_d.reverses_entry_id
          AND el.party_id IN (SELECT l.party_id FROM core.draft_line l WHERE l.draft_id = v_d.id)
        ORDER BY e.id LIMIT 1),
      (SELECT 'a draft' FROM core.draft_entry o JOIN core.draft_line ol ON ol.draft_id = o.id
        WHERE o.id <> v_d.id AND o.status IN ('draft', 'submitted', 'rejected')
          AND lower(btrim(o.piece_ref)) = lower(btrim(v_d.piece_ref))
          AND ol.party_id IN (SELECT l.party_id FROM core.draft_line l WHERE l.draft_id = v_d.id)
        LIMIT 1))
      INTO v_dup;
    IF v_dup IS NOT NULL THEN
      ord := 8; severity := 'warn'; code := NULL; state := NULL;
      message := format('Possible duplicate: piece %s for this party is already in %s', btrim(v_d.piece_ref), v_dup);
      RETURN NEXT;
    END IF;
  END IF;
END
$$;

-- Plugin draft checks (stud 6) for one draft and mode, in check code order; stops after the first
-- `block` when asked. Each check function is executed by sync_engine: its plugin grants EXECUTE.
CREATE FUNCTION core.draft_plugin_checks(id uuid, mode text, stop_on_block boolean DEFAULT false)
  RETURNS TABLE (source text, severity text, message text)
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_c record;
  v_r record;
BEGIN
  FOR v_c IN SELECT c.code, n.nspname, p.proname
               FROM core.draft_check c
               JOIN pg_catalog.pg_proc p ON p.oid = c.fn
               JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
              ORDER BY c.code LOOP
    FOR v_r IN EXECUTE format('SELECT x.severity, x.message FROM %I.%I($1, $2) x', v_c.nspname, v_c.proname)
               USING draft_plugin_checks.id, draft_plugin_checks.mode LOOP
      source := v_c.code; severity := v_r.severity; message := v_r.message;
      RETURN NEXT;
      IF draft_plugin_checks.stop_on_block AND v_r.severity = 'block' THEN
        RETURN;
      END IF;
    END LOOP;
  END LOOP;
END
$$;

-- Core problems, then plugin checks in mode `submit`; a plugin `block` carries SYNC-ECR-15.
CREATE FUNCTION core.draft_all_problems(id uuid)
  RETURNS TABLE (source text, severity text, code text, state text, message text)
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT 'core'::text, p.severity, p.code, p.state, p.message
    FROM core.draft_core_problems(draft_all_problems.id) p
   ORDER BY p.ord;
  RETURN QUERY
  SELECT c.source, c.severity,
         CASE WHEN c.severity = 'block' THEN 'SYNC-ECR-15' END,
         CASE WHEN c.severity = 'block' THEN 'PT409' END,
         CASE WHEN c.severity = 'block' THEN 'Blocked by: ' || c.message ELSE c.message END
    FROM core.draft_plugin_checks(draft_all_problems.id, 'submit') c;
END
$$;

-- C7.16: `core.draft_problems(id)` returns core problems plus every plugin draft check (mode `submit`) for one draft; called when a draft opens, never per row of a list.
CREATE FUNCTION core.draft_problems(id uuid)
  RETURNS TABLE (source text, severity text, code text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me();
  RETURN QUERY SELECT p.source, p.severity, p.code, p.message FROM core.draft_all_problems(draft_problems.id) p;
END
$$;

-- ---------------------------------------------------------------- drafts (maker)

-- C7.17: `core.draft_from_template(code, params jsonb)`: caller `accountant`; returns uuid.
-- params: as core.engine_lines, plus label (default the template's), piece_ref, document_id.
CREATE FUNCTION core.draft_from_template(code text, params jsonb) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  p     jsonb := coalesce(draft_from_template.params, '{}'::jsonb);
  v_me  uuid;
  v_t   core.template;
  v_id  uuid;
BEGIN
  v_me := core.me_as('accountant');
  SELECT t.* INTO v_t FROM core.template t WHERE t.code = draft_from_template.code AND t.active;
  IF v_t.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No active template with this code';
  END IF;
  p := p || jsonb_build_object('journal', coalesce(p ->> 'journal', v_t.journal_code),
                               'date', coalesce((p ->> 'date')::date, core.today()));
  PERFORM set_config('sync.audited', 'on', true);
  -- C16.3 (drafts are made as the calling user).
  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, document_id,
                                template_code, template_version, created_by)
  VALUES (p ->> 'journal', (p ->> 'date')::date, coalesce(nullif(btrim(p ->> 'label'), ''), v_t.label),
          nullif(btrim(p ->> 'piece_ref'), ''), (p ->> 'document_id')::uuid, v_t.code, v_t.version, v_me)
  RETURNING id INTO v_id;
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  SELECT v_id, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit
    FROM core.engine_lines(v_t.code, v_t.version, p) l;
  PERFORM core.audit('draft', 'draft_create', 'draft_entry', v_id::text, NULL, core.draft_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- C7.18: `core.draft_regenerate(id, version, params jsonb)`: caller `accountant` (maker); returns the new version.
-- Header fields given in params replace the draft's; the lines are rebuilt.
CREATE FUNCTION core.draft_regenerate(id uuid, version int, params jsonb) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  p        jsonb := coalesce(draft_regenerate.params, '{}'::jsonb);
  v_me     uuid;
  v_d      core.draft_entry;
  v_before jsonb;
  v_ver    int;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_regenerate.id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  IF v_d.version IS DISTINCT FROM draft_regenerate.version THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
  END IF;
  IF v_d.template_code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'This draft was not made from a template';
  END IF;
  p := p || jsonb_build_object('journal', coalesce(p ->> 'journal', v_d.journal_code),
                               'date', coalesce((p ->> 'date')::date, v_d.entry_date));
  v_before := core.draft_json(v_d.id);
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x
     SET journal_code = p ->> 'journal',
         entry_date   = (p ->> 'date')::date,
         label        = CASE WHEN p ? 'label' THEN coalesce(nullif(btrim(p ->> 'label'), ''), x.label) ELSE x.label END,
         piece_ref    = CASE WHEN p ? 'piece_ref' THEN nullif(btrim(p ->> 'piece_ref'), '') ELSE x.piece_ref END,
         document_id  = CASE WHEN p ? 'document_id' THEN (p ->> 'document_id')::uuid ELSE x.document_id END
   WHERE x.id = v_d.id;
  DELETE FROM core.draft_line l WHERE l.draft_id = v_d.id;
  -- C6.15: Drafts keep the template version they used and still validate after it is retired.
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  SELECT v_d.id, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit
    FROM core.engine_lines(v_d.template_code, v_d.template_version, p) l;
  PERFORM core.audit('draft', 'draft_regenerate', 'draft_entry', v_d.id::text, v_before, core.draft_json(v_d.id), NULL);
  SELECT x.version INTO v_ver FROM core.draft_entry x WHERE x.id = v_d.id;
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_ver;
END
$$;

-- C7.1: Transitions: `draft` →submit→ `submitted`; `submitted` →withdraw→ `draft`; `submitted` →validate→ `posted`; `submitted` →reject (reason)→ `rejected`; `rejected` →edit and submit→ `submitted`; `draft` or `rejected` →discard→ `discarded`. No other transition.

-- C7.19: `core.draft_submit(id)`: caller `accountant` (maker); returns warnings.
-- A refusal names the first blocker; DETAIL holds every problem as JSON.
CREATE FUNCTION core.draft_submit(id uuid) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud   text := current_setting('sync.audited', true);
  v_me    uuid;
  v_d     core.draft_entry;
  v_all   jsonb;
  v_first record;
  v_warn  jsonb;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_submit.id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  -- C7.10: Submit runs checks C8.9–C8.13 and every plugin draft check in mode `submit`, and lists all problems.
  SELECT coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) INTO v_all FROM core.draft_all_problems(v_d.id) p;
  -- C7.11: At submit, blockers refuse and warnings are returned and kept.
  SELECT w.value ->> 'code' AS code, w.value ->> 'state' AS state, w.value ->> 'message' AS message INTO v_first
    FROM jsonb_array_elements(v_all) WITH ORDINALITY w WHERE w.value ->> 'severity' = 'block'
   ORDER BY w.ordinality LIMIT 1;
  IF v_first.code IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = v_first.state, MESSAGE = v_first.message, HINT = v_first.code,
      DETAIL = (SELECT jsonb_agg(w - 'state') FROM jsonb_array_elements(v_all) w)::text;
  END IF;
  SELECT coalesce(jsonb_agg(w - 'state' - 'code'), '[]'::jsonb) INTO v_warn
    FROM jsonb_array_elements(v_all) w WHERE w ->> 'severity' = 'warn';
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x SET status = 'submitted', submitted_at = clock_timestamp() WHERE x.id = v_d.id;
  PERFORM core.audit('draft', 'draft_submit', 'draft_entry', v_d.id::text,
                     jsonb_build_object('status', v_d.status, 'version', v_d.version),
                     jsonb_build_object('status', 'submitted', 'version', v_d.version, 'warnings', v_warn), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_warn::json;
END
$$;

-- C7.20: `core.draft_withdraw(id)`: caller `accountant` (maker).
CREATE FUNCTION core.draft_withdraw(id uuid) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_me  uuid;
  v_d   core.draft_entry;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_withdraw.id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status <> 'submitted' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x SET status = 'draft', submitted_at = NULL WHERE x.id = v_d.id;
  PERFORM core.audit('draft', 'draft_withdraw', 'draft_entry', v_d.id::text,
                     jsonb_build_object('status', 'submitted'), jsonb_build_object('status', 'draft'), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
END
$$;

-- C7.21: `core.draft_discard(id, reason)`: caller `accountant` (maker; any accountant when the maker is inactive).
CREATE FUNCTION core.draft_discard(id uuid, reason text DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_me  uuid;
  v_d   core.draft_entry;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_discard.id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  -- C2.10: The drafts of a deactivated maker stay; another accountant may discard them (audited); while the maker is active, nobody else may.
  IF v_d.created_by <> v_me
     AND EXISTS (SELECT 1 FROM core.app_user u WHERE u.id = v_d.created_by AND u.active) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x
     SET status = 'discarded', discarded_by = v_me, discarded_at = clock_timestamp()
   WHERE x.id = v_d.id;
  PERFORM core.audit('draft', 'draft_discard', 'draft_entry', v_d.id::text,
                     jsonb_build_object('status', v_d.status, 'created_by', v_d.created_by),
                     jsonb_build_object('status', 'discarded'), nullif(btrim(draft_discard.reason), ''));
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
END
$$;

-- ---------------------------------------------------------------- drafts from plugins

-- C7.22: `core.draft_create_lines(journal, date, label, piece_ref, document_id, lines jsonb, meta jsonb)`: plugin only; returns uuid.
-- `lines`: array of {account_no, party_id, label, tax_code, debit, credit}, numbered in array order;
-- `meta` is stored under the calling plugin's key. Runs as the plugin role, which reads its own proof.
CREATE FUNCTION core.draft_create_lines(journal text, date date, label text, piece_ref text, document_id uuid,
                                        lines jsonb, meta jsonb) RETURNS uuid
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s core.plugin_secret;
BEGIN
  SELECT x.* INTO v_s FROM core.plugin_secret x WHERE x.db_role = current_user;
  RETURN core.draft_lines_put(draft_create_lines.journal, draft_create_lines.date, draft_create_lines.label,
                              draft_create_lines.piece_ref, draft_create_lines.document_id,
                              draft_create_lines.lines, draft_create_lines.meta, v_s.db_role, v_s.secret);
END
$$;

CREATE FUNCTION core.draft_lines_put(journal text, date date, label text, piece_ref text, document_id uuid,
                                     lines jsonb, meta jsonb, db_role name, secret bytea) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_key text;
  v_me  uuid;
  v_id  uuid;
BEGIN
  v_me := core.me_as('accountant');
  v_key := core.plugin_meta_key(draft_lines_put.db_role, draft_lines_put.secret);
  IF jsonb_typeof(draft_lines_put.lines) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'lines must be a JSON array';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, document_id, meta, created_by)
  VALUES (draft_lines_put.journal, draft_lines_put.date, btrim(draft_lines_put.label),
          nullif(btrim(draft_lines_put.piece_ref), ''), draft_lines_put.document_id,
          CASE WHEN draft_lines_put.meta IS NULL OR draft_lines_put.meta = 'null'::jsonb THEN '{}'::jsonb
               ELSE jsonb_build_object(v_key, draft_lines_put.meta) END,
          v_me)
  RETURNING id INTO v_id;
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  SELECT v_id, x.n, x.l ->> 'account_no', (x.l ->> 'party_id')::uuid, x.l ->> 'label', x.l ->> 'tax_code',
         coalesce((x.l ->> 'debit')::numeric, 0), coalesce((x.l ->> 'credit')::numeric, 0)
    FROM jsonb_array_elements(draft_lines_put.lines) WITH ORDINALITY x(l, n);
  PERFORM core.audit('draft', 'draft_create', 'draft_entry', v_id::text, NULL, core.draft_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- C7.23: `core.draft_set_meta(draft_id, value jsonb)`: plugin only; writes only the caller plugin's meta key.
-- A null value removes the key. Runs as the plugin role, which reads its own proof.
CREATE FUNCTION core.draft_set_meta(draft_id uuid, value jsonb) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s core.plugin_secret;
BEGIN
  SELECT x.* INTO v_s FROM core.plugin_secret x WHERE x.db_role = current_user;
  PERFORM core.draft_meta_put(draft_set_meta.draft_id, draft_set_meta.value, v_s.db_role, v_s.secret);
END
$$;

-- The maker's own live draft only; the row trigger writes the audit row.
CREATE FUNCTION core.draft_meta_put(draft_id uuid, value jsonb, db_role name, secret bytea) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_key text;
  v_me  uuid;
  v_d   core.draft_entry;
BEGIN
  v_me := core.me_as('accountant');
  v_key := core.plugin_meta_key(draft_meta_put.db_role, draft_meta_put.secret);
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_meta_put.draft_id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  UPDATE core.draft_entry x
     SET meta = CASE WHEN draft_meta_put.value IS NULL OR draft_meta_put.value = 'null'::jsonb THEN x.meta - v_key
                     ELSE jsonb_set(x.meta, ARRAY[v_key], draft_meta_put.value) END
   WHERE x.id = v_d.id;
END
$$;

-- F8.13: `core.draft_create_system` takes no lines from any caller, builds only from the closed year, journal `AN` only, at most one live AN draft per year; caller `sync_close` only.
-- year_id = the closed year; the draft opens the year that follows it. A rejected AN draft of that
-- year is discarded and built again; a draft or submitted one is refused.
CREATE FUNCTION core.draft_create_system(year_id int) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_y    core.fiscal_year;
  v_next core.fiscal_year;
  v_sys  uuid;
  v_old  core.draft_entry;
  v_id   uuid;
BEGIN
  v_me := core.me_as('finance_manager');
  SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = draft_create_system.year_id;
  IF v_y.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
  END IF;
  IF v_y.status <> 'closed' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  SELECT y.* INTO v_next FROM core.fiscal_year y WHERE y.starts_on = v_y.ends_on + 1;
  IF v_next.id IS NULL OR v_next.status <> 'open' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'No open fiscal year for this date', HINT = 'SYNC-ECR-07';
  END IF;
  SELECT u.id INTO v_sys FROM core.app_user u WHERE u.role = 'system' ORDER BY u.created_at LIMIT 1;
  IF v_sys IS NULL THEN
    RAISE EXCEPTION 'the system user is missing';
  END IF;
  IF EXISTS (SELECT 1 FROM core.entry e WHERE e.journal_code = 'AN' AND e.fiscal_year_id = v_next.id) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;

  PERFORM set_config('sync.audited', 'on', true);
  FOR v_old IN SELECT x.* FROM core.draft_entry x
                WHERE x.journal_code = 'AN' AND x.status IN ('draft', 'submitted', 'rejected')
                  AND x.entry_date BETWEEN v_next.starts_on AND v_next.ends_on
                FOR UPDATE LOOP
    IF v_old.status <> 'rejected' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
    END IF;
    UPDATE core.draft_entry x
       SET status = 'discarded', discarded_by = v_me, discarded_at = clock_timestamp()
     WHERE x.id = v_old.id;
    PERFORM core.audit('draft', 'draft_discard', 'draft_entry', v_old.id::text,
                       jsonb_build_object('status', 'rejected'), jsonb_build_object('status', 'discarded'),
                       'Opening entries rebuilt');
  END LOOP;

  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, status, submitted_at, created_by)
  VALUES ('AN', v_next.starts_on, 'Opening entries ' || v_next.label, 'AN-' || v_next.label,
          'submitted', clock_timestamp(), v_sys)
  RETURNING id INTO v_id;
  -- Classes 1 to 5: one line per account, or per party on collective accounts; then the result.
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, debit, credit)
  SELECT v_id, row_number() OVER (ORDER BY b.grp, b.account_no, b.party_name, b.party_id),
         b.account_no, b.party_id, greatest(b.bal, 0), greatest(-b.bal, 0)
    FROM (
      SELECT 1 AS grp, l.account_no, CASE WHEN a.needs_party THEN l.party_id END AS party_id,
             max(CASE WHEN a.needs_party THEN pa.name END) AS party_name, sum(l.debit - l.credit) AS bal
        FROM core.entry_line l
        JOIN core.entry e ON e.id = l.entry_id
        JOIN core.account a ON a.number = l.account_no
        LEFT JOIN core.party pa ON pa.id = l.party_id
       WHERE e.fiscal_year_id = v_y.id AND a.class BETWEEN 1 AND 5
       GROUP BY l.account_no, CASE WHEN a.needs_party THEN l.party_id END
      UNION ALL
      -- F8.12: AN result line: classes 6–7 result on 1181 "Résultats nets en instance d'affectation" (debit side for a loss).
      SELECT 2, '1181', NULL, NULL, sum(l.debit - l.credit)
        FROM core.entry_line l
        JOIN core.entry e ON e.id = l.entry_id
        JOIN core.account a ON a.number = l.account_no
       WHERE e.fiscal_year_id = v_y.id AND a.class IN (6, 7)) b
   WHERE b.bal <> 0;
  PERFORM core.audit('draft', 'draft_create_system', 'draft_entry', v_id::text, NULL, core.draft_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- ---------------------------------------------------------------- validation (checker)

-- C8.3: Validation copies the draft into the ledger in one transaction.
-- C8.4: Validation checks, in this order, refusing on the first failure. GUARD: stop at the first failed check; validation records one refusal code.
-- C8.26: `core.draft_approve(id, version)`: caller `finance_manager`; returns the entry id.
CREATE FUNCTION core.draft_approve(id uuid, version int) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_d    core.draft_entry;
  v_p    core.period;
  v_pb   record;
  v_no   int;
  v_eid  bigint;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    -- C8.1: `finance_manager` validates, or rejects with a reason of at least 10 characters.
    -- C8.5: Check 1: caller is `finance_manager` (`SYNC-PERM-01`).
    v_me := core.me_as('finance_manager');
    -- A caller's earlier SET CONSTRAINTS ALL IMMEDIATE would fire a_balance before the lines exist.
    SET CONSTRAINTS ALL DEFERRED;
    -- C8.15: `core.draft_approve` step 1: lock the draft row `FOR UPDATE` and its period row `FOR SHARE`.
    -- C10.9: Close and validation on the same period take row locks; whichever starts first wins.
    SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_approve.id FOR UPDATE;
    IF v_d.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
    END IF;
    SELECT x.* INTO v_p FROM core.period x WHERE v_d.entry_date BETWEEN x.starts_on AND x.ends_on FOR SHARE;
    -- C8.16: Step 2: run checks C8.5–C8.14.
    -- C8.6: Check 2: draft is `submitted` (`SYNC-ECR-10`).
    IF v_d.status <> 'submitted' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    -- C8.2: The validation request carries the draft version the manager saw.
    -- C8.7: Check 3: version matches (`SYNC-ECR-09`).
    IF v_d.version IS DISTINCT FROM draft_approve.version THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
    END IF;
    -- C8.8: Check 4: caller ≠ maker, compared by user id (`SYNC-PERM-02`).
    IF v_d.created_by = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403',
        MESSAGE = 'You wrote this draft; someone else must validate it', HINT = 'SYNC-PERM-02';
    END IF;
    -- Checks 5 to 9 (C8.9–C8.13), in order.
    SELECT p.* INTO v_pb FROM core.draft_core_problems(v_d.id) p WHERE p.severity = 'block' ORDER BY p.ord LIMIT 1;
    IF v_pb.code IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = v_pb.state, MESSAGE = v_pb.message, HINT = v_pb.code;
    END IF;
    -- C8.14: Check 10: every plugin draft check in mode `approve`, stopping on the first `block` (`SYNC-ECR-15`); then plugin walls at insert (C16).
    SELECT c.* INTO v_pb FROM core.draft_plugin_checks(v_d.id, 'approve', true) c WHERE c.severity = 'block' LIMIT 1;
    IF v_pb.message IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Blocked by: ' || v_pb.message, HINT = 'SYNC-ECR-15';
    END IF;

    -- C8.17: Step 3: `UPDATE core.journal_counter SET last_number = last_number + 1 … RETURNING last_number` for (fiscal year, journal).
    -- C8.23: Numbering uses a counter row in `core.journal_counter`. GUARD: counter row, not a sequence; a sequence keeps numbers of rolled-back transactions.
    -- C8.22: Entry numbers run per journal and fiscal year, from 1, with no gap, given at validation; shown as `ref` = `ACH-0004` (`journal_code || '-' || lpad(number, 4, '0')`).
    INSERT INTO core.journal_counter AS c (fiscal_year_id, journal_code, last_number)
    VALUES (v_p.fiscal_year_id, v_d.journal_code, 1)
    ON CONFLICT (fiscal_year_id, journal_code) DO UPDATE SET last_number = c.last_number + 1
    RETURNING c.last_number INTO v_no;

    -- C8.18: Step 4: insert `core.entry` with `validated_at = clock_timestamp()`, then its lines copied from the draft in line order.
    -- C16.4 (meta is copied to the entry at validation).
    INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, document_id,
                            reverses_entry_id, draft_id, template_code, template_version, meta,
                            created_by, validated_by, validated_at)
    VALUES (v_p.fiscal_year_id, v_d.journal_code, v_no, v_d.entry_date, v_d.label, btrim(v_d.piece_ref),
            v_d.document_id, v_d.reverses_entry_id, v_d.id, v_d.template_code, v_d.template_version, v_d.meta,
            v_d.created_by, v_me, clock_timestamp())
    RETURNING id INTO v_eid;
    INSERT INTO core.entry_line (entry_id, line_no, account_no, party_id, label, tax_code, debit, credit)
    SELECT v_eid, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit
      FROM core.draft_line l WHERE l.draft_id = v_d.id ORDER BY l.line_no;

    -- C8.19: Step 5: `SET CONSTRAINTS ALL IMMEDIATE`, so `a_balance`, plugin reactions `m_*` and `z_seal` run before the function returns.
    SET CONSTRAINTS ALL IMMEDIATE;

    -- C8.20: Step 6: set `sync.audited`, set the draft to `posted` with `posted_entry_id`.
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.draft_entry x SET status = 'posted', posted_entry_id = v_eid WHERE x.id = v_d.id;
    -- C8.21: Step 7: `core.audit('ledger', 'entry_validate', …)` with the entry and its lines as `after`.
    PERFORM core.audit('ledger', 'entry_validate', 'entry', v_eid::text, NULL, core.entry_json(v_eid), NULL);

    -- Every deferrable constraint is initially deferred: this puts the transaction back as it was.
    SET CONSTRAINTS ALL DEFERRED;
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_eid);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('draft_approve', 'draft_entry', draft_approve.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- C8.27: `core.draft_reject(id, version, reason)`: caller `finance_manager`.
CREATE FUNCTION core.draft_reject(id uuid, version int, reason text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_d    core.draft_entry;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('finance_manager');
    SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_reject.id FOR UPDATE;
    IF v_d.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
    END IF;
    IF v_d.status <> 'submitted' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    IF v_d.version IS DISTINCT FROM draft_reject.version THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
    END IF;
    IF v_d.created_by = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403',
        MESSAGE = 'You wrote this draft; someone else must validate it', HINT = 'SYNC-PERM-02';
    END IF;
    IF char_length(coalesce(btrim(draft_reject.reason), '')) < 10 THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.draft_entry x
       SET status = 'rejected', rejected_by = v_me, rejected_at = clock_timestamp(),
           reject_reason = btrim(draft_reject.reason)
     WHERE x.id = v_d.id;
    PERFORM core.audit('draft', 'draft_reject', 'draft_entry', v_d.id::text,
                       jsonb_build_object('status', 'submitted', 'version', v_d.version),
                       jsonb_build_object('status', 'rejected'), btrim(draft_reject.reason));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('draft_reject', 'draft_entry', draft_reject.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- reversal

-- C9.12: `core.entry_reverse(entry_id)`: caller `accountant`; returns the reversal draft uuid.
-- C9.1: `accountant` requests the reversal of a validated entry with `core.entry_reverse(entry_id)`; Sync creates a reversal draft that goes through C7 and C8.
CREATE FUNCTION core.entry_reverse(entry_id bigint) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_e    core.entry;
  v_kind text;
  v_id   uuid;
  v_pb   record;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('accountant');
    SELECT x.* INTO v_e FROM core.entry x WHERE x.id = entry_reverse.entry_id;
    IF v_e.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such entry';
    END IF;
    SELECT j.kind INTO v_kind FROM core.journal j WHERE j.code = v_e.journal_code;
    -- C9.8: Refused: target already reversed or with a reversal in a live draft (`SYNC-ECR-11`).
    IF EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = v_e.id)
       OR EXISTS (SELECT 1 FROM core.draft_entry d
                   WHERE d.reverses_entry_id = v_e.id AND d.status IN ('draft', 'submitted', 'rejected')) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already reversed, or a reversal is pending', HINT = 'SYNC-ECR-11';
    END IF;
    -- C9.9: Refused: target is a reversal or an opening entry (`SYNC-ECR-12`).
    IF v_e.reverses_entry_id IS NOT NULL OR v_kind = 'opening' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422',
        MESSAGE = 'Reversals and opening entries can''t be reversed', HINT = 'SYNC-ECR-12';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    -- C9.2: The reversal draft: same journal, same lines with debit and credit swapped, same TVA codes, label "Reversal of <ref>", `reverses_entry_id` = the original.
    -- C9.3: The reversal draft is dated today.
    INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, document_id, reverses_entry_id, created_by)
    VALUES (v_e.journal_code, core.today(), 'Reversal of ' || v_e.ref, v_e.piece_ref, v_e.document_id, v_e.id, v_me)
    RETURNING id INTO v_id;
    INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
    SELECT v_id, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.credit, l.debit
      FROM core.entry_line l WHERE l.entry_id = v_e.id ORDER BY l.line_no;
    -- C9.4: `core.entry_reverse` runs every plugin draft check in mode `reverse`; if one returns `block`, no draft is created.
    SELECT c.* INTO v_pb FROM core.draft_plugin_checks(v_id, 'reverse', true) c WHERE c.severity = 'block' LIMIT 1;
    IF v_pb.message IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Blocked by: ' || v_pb.message, HINT = 'SYNC-ECR-15';
    END IF;
    PERFORM core.audit('ledger', 'entry_reverse', 'entry', v_e.id::text, NULL,
                       jsonb_build_object('reversal_draft_id', v_id, 'draft', core.draft_json(v_id)), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_id);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('entry_reverse', 'entry', entry_reverse.entry_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- periods

-- C10.10: `core.period_close(period_id)` and `core.period_reopen(period_id, reason)`: caller `finance_manager`.
-- Both lock the fiscal year row first, so closes and reopens of one year run one at a time.
-- C10.1: `finance_manager` closes a month with `core.period_close(period_id)`.
CREATE FUNCTION core.period_close(period_id int) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  v_me     uuid;
  v_p      core.period;
  v_list   text;
  v_more   boolean;
  v_c      record;
  v_m      text;
  v_blocks text[] := '{}';
  v_st     text;
  v_msg    text;
  v_hint   text;
BEGIN
  BEGIN
    v_me := core.me_as('finance_manager');
    PERFORM 1 FROM core.fiscal_year y
     WHERE y.id = (SELECT x.fiscal_year_id FROM core.period x WHERE x.id = period_close.period_id) FOR UPDATE;
    SELECT x.* INTO v_p FROM core.period x WHERE x.id = period_close.period_id FOR UPDATE;
    IF v_p.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such period';
    END IF;
    IF v_p.status <> 'open' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    -- C10.2: Close is refused unless the period has ended: `ends_on < core.today()` (`SYNC-PER-06`). GUARD: today then always falls in an open period, so a reversal dated today can always post.
    IF NOT v_p.ends_on < core.today() THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'This month has not ended yet', HINT = 'SYNC-PER-06';
    END IF;
    -- C10.3: Close is refused while a live draft is dated in the period (`SYNC-PER-01`, listing the drafts).
    SELECT string_agg(format('%s (%s)', x.label, to_char(x.entry_date, 'DD/MM')), ', ' ORDER BY x.entry_date, x.label),
           bool_or(x.n > 10)
      INTO v_list, v_more
      FROM (SELECT d.label, d.entry_date, count(*) OVER () AS n
              FROM core.draft_entry d
             WHERE d.status IN ('draft', 'submitted', 'rejected')
               AND d.entry_date BETWEEN v_p.starts_on AND v_p.ends_on
             ORDER BY d.entry_date, d.label LIMIT 10) x;
    IF v_list IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Drafts still dated in this month: ' || v_list || CASE WHEN v_more THEN ', …' ELSE '' END,
        HINT = 'SYNC-PER-01';
    END IF;
    -- C10.4: Close is refused while an earlier period of the year is open (`SYNC-PER-02`).
    IF EXISTS (SELECT 1 FROM core.period x
                WHERE x.fiscal_year_id = v_p.fiscal_year_id AND x.starts_on < v_p.starts_on AND x.status = 'open') THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Close earlier months first', HINT = 'SYNC-PER-02';
    END IF;
    -- C10.5: Close is refused while any close check reports a blocker (`SYNC-PER-05`, listing the blockers).
    -- Each check function is executed by sync_engine: its plugin grants EXECUTE.
    FOR v_c IN SELECT c.code, n.nspname, p.proname
                 FROM core.close_check c
                 JOIN pg_catalog.pg_proc p ON p.oid = c.fn
                 JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
                ORDER BY c.code LOOP
      FOR v_m IN EXECUTE format('SELECT x FROM %I.%I($1) x', v_c.nspname, v_c.proname) USING v_p.id LOOP
        v_blocks := v_blocks || v_m;
      END LOOP;
    END LOOP;
    IF cardinality(v_blocks) > 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Blocked by: ' || array_to_string(v_blocks, '; '), HINT = 'SYNC-PER-05';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.period x SET status = 'closed', closed_at = clock_timestamp(), closed_by = v_me WHERE x.id = v_p.id;
    PERFORM core.audit('period', 'period_close', 'period', v_p.id::text,
                       jsonb_build_object('status', 'open'),
                       jsonb_build_object('status', 'closed', 'starts_on', v_p.starts_on, 'ends_on', v_p.ends_on), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('period_close', 'period', period_close.period_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- C10.7: Reopen with `core.period_reopen(period_id, reason)`: reason required (`SYNC-PER-04`), only the most recently closed period (`SYNC-PER-03`), never inside a closed fiscal year; audited.
-- "Most recently closed" = the latest closed period of the open fiscal year; a closed year has none.
CREATE FUNCTION core.period_reopen(period_id int, reason text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_p    core.period;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF coalesce(btrim(period_reopen.reason), '') = '' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    PERFORM 1 FROM core.fiscal_year y
     WHERE y.id = (SELECT x.fiscal_year_id FROM core.period x WHERE x.id = period_reopen.period_id) FOR UPDATE;
    SELECT x.* INTO v_p FROM core.period x WHERE x.id = period_reopen.period_id FOR UPDATE;
    IF v_p.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such period';
    END IF;
    IF v_p.status <> 'closed' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM core.fiscal_year y WHERE y.id = v_p.fiscal_year_id AND y.status = 'open')
       OR EXISTS (SELECT 1 FROM core.period x
                   WHERE x.fiscal_year_id = v_p.fiscal_year_id AND x.status = 'closed' AND x.starts_on > v_p.starts_on) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Only the latest closed month can reopen', HINT = 'SYNC-PER-03';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.period x SET status = 'open', closed_at = NULL, closed_by = NULL WHERE x.id = v_p.id;
    PERFORM core.audit('period', 'period_reopen', 'period', v_p.id::text,
                       jsonb_build_object('status', 'closed', 'closed_at', v_p.closed_at, 'closed_by', v_p.closed_by),
                       jsonb_build_object('status', 'open'), btrim(period_reopen.reason));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('period_reopen', 'period', period_reopen.period_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- exports

-- C15.11: `core.export_log(kind, params jsonb)`: caller per `core.export_role`; returns the stamp.
-- C15.4: `core.export_log` writes one `export` audit row and one `core.export_log` row, and returns the stamp.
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
    -- C15.2: `core.export_log` checks the role against `core.export_role (kind, role)` (`SYNC-EXP-01`).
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
    IF export_log.kind NOT IN ('party_data', 'audit_extract', 'security_log')
       AND (v_from IS NOT NULL OR v_to IS NOT NULL) THEN
      SELECT y.* INTO v_y FROM core.fiscal_year y WHERE coalesce(v_from, v_to) BETWEEN y.starts_on AND y.ends_on;
      IF v_y.id IS NULL OR coalesce(v_to, v_from) NOT BETWEEN coalesce(v_from, v_to) AND v_y.ends_on THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
      END IF;
    END IF;
    -- C15.8: `core.export_log.copy_no`: 1 for the first export of an invoice, 2+ after; 2+ prints "Copy".
    -- Advisory lock (1, 3) serialises copy numbers; it is taken before the audit lock.
    IF export_log.kind = 'invoice' THEN
      PERFORM pg_advisory_xact_lock(1, 3);
      SELECT count(*) + 1 INTO v_copy FROM core.export_log x
       WHERE x.kind = 'invoice' AND x.params ->> 'invoice_id' = p ->> 'invoice_id';
    END IF;
    SELECT s.id, s.hash INTO v_seal, v_hash FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1;
    INSERT INTO core.export_log (user_id, role, kind, params, period_from, period_to, upto_seal_id, head_hash, copy_no)
    VALUES (v_m.user_id, v_m.role, export_log.kind, p, v_from, v_to, v_seal, v_hash, v_copy)
    RETURNING * INTO v_row;
    SELECT u.* INTO v_u FROM core.app_user u WHERE u.id = v_m.user_id;
    -- C15.5: Stamp: export id, generated at (real time), user name and role, kind, period, `upto_seal` (last seal id now) and its hash, chain head.
    v_stamp := jsonb_build_object(
      'export_id', v_row.id, 'generated_at', v_row.at, 'user_name', v_u.full_name, 'role', v_row.role,
      'kind', v_row.kind, 'params', v_row.params, 'period_from', v_row.period_from, 'period_to', v_row.period_to,
      'upto_seal', v_row.upto_seal_id, 'head_hash', encode(v_row.head_hash, 'hex'), 'copy_no', v_row.copy_no);
    -- C15.7: The audit row stays even if no file is saved.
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

-- ---------------------------------------------------------------- documents

-- PostgREST answers with whatever Content-Type the function sets for this media type.
CREATE DOMAIN core."*/*" AS bytea;

-- C17.4: `core.document_upload()` takes the raw body (`Content-Type: application/octet-stream`) and the file name from header `Sync-Filename` (URL-encoded); caller `accountant`; returns uuid.
CREATE FUNCTION core.document_upload(bytea) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_body bytea := $1;
  v_mime text;
  v_name text;
  v_hash bytea;
  v_id   uuid;
BEGIN
  PERFORM core.me_as('accountant');
  -- C17.1: `core.document` holds files: PDF, JPEG or PNG, 1 byte to 5 242 880 bytes (`SYNC-DOC-01`, `SYNC-DOC-02`).
  IF length(v_body) > 5242880 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT413', MESSAGE = 'Files up to 5 MB', HINT = 'SYNC-DOC-02';
  END IF;
  -- C17.2: `mime` is set from the first bytes (`%PDF-` → `application/pdf`, `FF D8 FF` → `image/jpeg`, `89 50 4E 47 0D 0A 1A 0A` → `image/png`), never from the name or the client.
  v_mime := CASE WHEN substr(v_body, 1, 5) = '\x255044462d'::bytea THEN 'application/pdf'
                 WHEN substr(v_body, 1, 3) = '\xffd8ff'::bytea THEN 'image/jpeg'
                 WHEN substr(v_body, 1, 8) = '\x89504e470d0a1a0a'::bytea THEN 'image/png' END;
  IF v_body IS NULL OR v_mime IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Only PDF, JPEG or PNG files', HINT = 'SYNC-DOC-01';
  END IF;
  -- Base name only, no control characters, at most 200 characters; 'document' when absent.
  v_name := core.url_decode(core.request_header('sync-filename'));
  v_name := btrim(regexp_replace(regexp_replace(coalesce(v_name, ''), '^.*[/\\]', ''), '[[:cntrl:]]', '', 'g'));
  v_name := left(coalesce(nullif(v_name, ''), 'document'), 200);
  v_hash := sha256(v_body);
  -- C17.3: `sha256` is unique: the same file twice returns the existing document id.
  INSERT INTO core.document (filename, mime, size_bytes, sha256, content)
  VALUES (v_name, v_mime, length(v_body), v_hash, v_body)
  ON CONFLICT (sha256) DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN
    SELECT d.id INTO v_id FROM core.document d WHERE d.sha256 = v_hash;
  END IF;
  RETURN v_id;
END
$$;

-- C17.5: `core.document_file(id)` returns the bytes with `Content-Type` from `mime`, `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff`, set through `response.headers`; caller books readers.
CREATE FUNCTION core.document_file(id uuid) RETURNS core."*/*"
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d core.document;
BEGIN
  SELECT d.* INTO v_d FROM core.document d WHERE d.id = document_file.id;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such document';
  END IF;
  PERFORM set_config('response.headers', json_build_array(
    json_build_object('Content-Type', v_d.mime),
    json_build_object('Content-Disposition', core.content_disposition(v_d.filename)),
    json_build_object('X-Content-Type-Options', 'nosniff'))::text, true);
  RETURN v_d.content;
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

-- One secret per plugin owner role (N.15).
INSERT INTO core.plugin_secret (db_role, secret)
SELECT r, ext.gen_random_bytes(32)
  FROM unnest(ARRAY['sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep',
                    'sync_close', 'sync_home', 'sync_cmd']::name[]) r;

-- R.20: Database role `sync_engine`: no login; owns core write functions; INSERT and SELECT on ledger tables, `core.audit_log`, `core.export_log`, `core.document`; UPDATE on drafts, periods, fiscal years, counters, users, sessions.
ALTER FUNCTION core.fmt_date(date) OWNER TO sync_engine;
ALTER FUNCTION core.tva_rate_on(text, date) OWNER TO sync_engine;
ALTER FUNCTION core.draft_json(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.entry_json(bigint) OWNER TO sync_engine;
ALTER FUNCTION core.url_decode(text) OWNER TO sync_engine;
ALTER FUNCTION core.content_disposition(text) OWNER TO sync_engine;
ALTER FUNCTION core.plugin_meta_key(name, bytea) OWNER TO sync_engine;
ALTER FUNCTION core.company_update(jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.company_ready_for_sales() OWNER TO sync_engine;
ALTER FUNCTION core.journal_create(text, text, text, text) OWNER TO sync_engine;
ALTER FUNCTION core.journal_update(text, text, boolean) OWNER TO sync_engine;
ALTER FUNCTION core.fiscal_year_open(text, date, date) OWNER TO sync_engine;
ALTER FUNCTION core.t_account_deactivate() OWNER TO sync_engine;
ALTER FUNCTION core.trial_balance(date, date, boolean, bigint) OWNER TO sync_engine;
ALTER FUNCTION core.account_balance(text, date, date, bigint) OWNER TO sync_engine;
ALTER FUNCTION core.party_balance(uuid, date, bigint) OWNER TO sync_engine;
ALTER FUNCTION core.t_party_deactivate() OWNER TO sync_engine;
ALTER FUNCTION core.tva_rate_add(text, numeric, date, text) OWNER TO sync_engine;
ALTER FUNCTION core.template_publish(text, text, text, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.template_retire(text) OWNER TO sync_engine;
ALTER FUNCTION core.engine_account(core.template_line, jsonb, jsonb, text) OWNER TO sync_engine;
ALTER FUNCTION core.engine_excluded(text, date) OWNER TO sync_engine;
ALTER FUNCTION core.engine_lines(text, int, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.template_preview(text, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_core_problems(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_plugin_checks(uuid, text, boolean) OWNER TO sync_engine;
ALTER FUNCTION core.draft_all_problems(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_problems(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_from_template(text, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_regenerate(uuid, int, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_submit(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_withdraw(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_discard(uuid, text) OWNER TO sync_engine;
ALTER FUNCTION core.draft_create_lines(text, date, text, text, uuid, jsonb, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_lines_put(text, date, text, text, uuid, jsonb, jsonb, name, bytea) OWNER TO sync_engine;
ALTER FUNCTION core.draft_set_meta(uuid, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_meta_put(uuid, jsonb, name, bytea) OWNER TO sync_engine;
ALTER FUNCTION core.draft_create_system(int) OWNER TO sync_engine;
ALTER FUNCTION core.draft_approve(uuid, int) OWNER TO sync_engine;
ALTER FUNCTION core.draft_reject(uuid, int, text) OWNER TO sync_engine;
ALTER FUNCTION core.entry_reverse(bigint) OWNER TO sync_engine;
ALTER FUNCTION core.period_close(int) OWNER TO sync_engine;
ALTER FUNCTION core.period_reopen(int, text) OWNER TO sync_engine;
ALTER FUNCTION core.export_log(text, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.document_upload(bytea) OWNER TO sync_engine;
ALTER FUNCTION core.document_file(uuid) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.company_update(jsonb) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.company_ready_for_sales() TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION core.journal_create(text, text, text, text), core.journal_update(text, text, boolean)
  TO finance_manager;
GRANT EXECUTE ON FUNCTION core.fiscal_year_open(text, date, date) TO finance_manager;

GRANT EXECUTE ON FUNCTION core.tva_rate_add(text, numeric, date, text) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.template_publish(text, text, text, jsonb), core.template_retire(text) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.template_preview(text, jsonb) TO accountant;
-- F4.52 (the invoice check compares draft lines with the engine's).
GRANT EXECUTE ON FUNCTION core.engine_lines(text, int, jsonb) TO sync_inv;

GRANT EXECUTE ON FUNCTION core.draft_problems(uuid) TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION core.draft_from_template(text, jsonb), core.draft_regenerate(uuid, int, jsonb),
  core.draft_submit(uuid), core.draft_withdraw(uuid), core.draft_discard(uuid, text)
  TO accountant;
GRANT EXECUTE ON FUNCTION core.draft_approve(uuid, int), core.draft_reject(uuid, int, text) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.entry_reverse(bigint) TO accountant;

-- Plugin only (R.31): each plugin role reads its own proof and passes it on.
GRANT EXECUTE ON FUNCTION
  core.draft_create_lines(text, date, text, text, uuid, jsonb, jsonb),
  core.draft_lines_put(text, date, text, text, uuid, jsonb, jsonb, name, bytea),
  core.draft_set_meta(uuid, jsonb),
  core.draft_meta_put(uuid, jsonb, name, bytea)
  TO sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;
GRANT EXECUTE ON FUNCTION core.draft_create_system(int) TO sync_close;

GRANT EXECUTE ON FUNCTION core.period_close(int), core.period_reopen(int, text) TO finance_manager;

GRANT EXECUTE ON FUNCTION core.trial_balance(date, date, boolean, bigint),
  core.account_balance(text, date, date, bigint), core.party_balance(uuid, date, bigint)
  TO accountant, finance_manager, auditor;

GRANT EXECUTE ON FUNCTION core.export_log(text, jsonb) TO accountant, finance_manager, auditor, sysadmin;

GRANT EXECUTE ON FUNCTION core.document_upload(bytea) TO accountant;
GRANT EXECUTE ON FUNCTION core.document_file(uuid) TO accountant, finance_manager, auditor;
-- Run inside document_file with the caller's privileges.
GRANT EXECUTE ON FUNCTION core.content_disposition(text) TO accountant, finance_manager, auditor;

-- migrate:down
