-- migrate:up

-- Posting engine: from a template to draft lines. Rules: docs/build/core/rules-engine.md.

SET LOCAL ROLE sync_owner;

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
  -- C6.34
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

-- C6.32, C6.33, C6.43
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
  -- C6.12
  SELECT x.kind INTO v_tkind FROM core.journal x WHERE x.code = v_t.journal_code;
  SELECT x.* INTO v_j FROM core.journal x WHERE x.code = coalesce(p ->> 'journal', v_t.journal_code);
  IF v_j.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such journal';
  END IF;
  IF v_j.kind <> v_tkind THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
      MESSAGE = format('Journal %s is not of kind %s', v_j.code, v_tkind);
  END IF;
  -- C6.7
  v_date := coalesce((p ->> 'date')::date, core.today());
  IF p ->> 'party_id' IS NOT NULL THEN
    SELECT x.* INTO v_party FROM core.party x WHERE x.id = (p ->> 'party_id')::uuid;
    IF v_party.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
    END IF;
  END IF;

  v_purchase := EXISTS (SELECT 1 FROM core.template_line l
                         WHERE l.template_code = v_t.code AND l.template_version = v_t.version
                           AND l.amount_kind = 'tva' AND left(coalesce(l.account_no, l.allowed_prefix), 4) = '3455');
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
      -- C6.35
      IF v_ht IS NULL OR v_ht < 0.01 OR v_ht <> round(v_ht, 2) THEN
        RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
          MESSAGE = format('Item %s: HT must be at least 0,01, with at most 2 decimals', v_n);
      END IF;
      v_rate := core.tva_rate_on(v_code, v_date);
      -- C6.8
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
    -- C6.37
    v_tax := round(v_c.code_ht * v_c.rate, 2);
    IF p -> 'tax_override' ? v_c.code THEN
      v_ov := (p -> 'tax_override' ->> v_c.code)::numeric;
      IF v_ov IS NULL OR v_ov < 0 OR v_ov <> round(v_ov, 2) THEN
        RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
          MESSAGE = format('Printed TVA for %s must be an amount with at most 2 decimals', v_c.code);
      END IF;
      -- C6.38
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
    -- C6.41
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
      -- C6.36
      -- C6.39 (supplier without ICE, or `deductible = false`, or an excluded account; purchase templates only).
      -- C6.40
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

  -- C6.42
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

-- C6.47, C6.44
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

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.engine_account(core.template_line, jsonb, jsonb, text) OWNER TO sync_engine;
ALTER FUNCTION core.engine_excluded(text, date) OWNER TO sync_engine;
ALTER FUNCTION core.engine_lines(text, int, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.template_preview(text, jsonb) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.template_preview(text, jsonb) TO accountant;

-- F4.52 (the invoice check compares draft lines with the engine's).
GRANT EXECUTE ON FUNCTION core.engine_lines(text, int, jsonb) TO sync_inv;

-- migrate:down
