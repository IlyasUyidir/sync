-- migrate:up

-- Command bar fixes. Rules: docs/build/features/command-bar.md.

-- ---------------------------------------------------------------- a read-only plugin holds no write stud

-- F10.2, C16.12 (cmd makes no draft and attaches no meta, so it holds neither the functions nor the proof)
REVOKE EXECUTE ON FUNCTION
  core.draft_create_lines(text, date, text, text, uuid, jsonb, jsonb),
  core.draft_lines_put(text, date, text, text, uuid, jsonb, jsonb, name, bytea),
  core.draft_set_meta(uuid, jsonb),
  core.draft_meta_put(uuid, jsonb, name, bytea)
  FROM sync_cmd;
REVOKE SELECT ON core.plugin_secret FROM sync_cmd;
DROP POLICY sync_cmd_select ON core.plugin_secret;

SET LOCAL ROLE sync_cmd;

-- ---------------------------------------------------------------- comparison key, amount, date

-- F10.4, F10.15 (one key for both sides of every comparison: NFC, outer spaces trimmed, inner runs as one space, lowercase)
CREATE FUNCTION cmd.key(s text) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN lower(btrim(regexp_replace(normalize(coalesce(s, ''), NFC), '\s+', ' ', 'g')));

-- F10.6, G2.2-G2.5 (the text as typed: digits, spaces, one separator, 1 or 2 decimals; checked before any cast)
CREATE OR REPLACE FUNCTION cmd.amount(typed text) RETURNS numeric
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = cmd, pg_temp
AS $$
DECLARE
  s text := btrim(coalesce(typed, ''), E'   ');
BEGIN
  IF s !~ E'^[0-9]+([   ]+[0-9]+)*([.,][0-9]{1,2})?$' OR s !~ '[1-9]'
     OR length(ltrim(regexp_replace(split_part(translate(s, ',', '.'), '.', 1), E'[   ]', '', 'g'), '0')) > 12 THEN
    PERFORM cmd.raise('SYNC-CMD-01', 'Couldn''t read the amount (both comma and dot?)');
  END IF;
  RETURN regexp_replace(translate(s, ',', '.'), E'[   ]', '', 'g')::numeric(14,2);
END
$$;

-- F10.6, N.9 (d/m or dd/mm: the last time that day came round, this year or the one before)
CREATE OR REPLACE FUNCTION cmd.day(typed text, today date) RETURNS date
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = cmd, pg_temp
AS $$
DECLARE
  s text := lower(btrim(coalesce(typed, '')));
  m text[] := regexp_match(s, '^([0-9]{1,2})/([0-9]{1,2})(/([0-9]{4}))?$');
  y int := extract(year FROM today)::int;
  d date;
BEGIN
  IF s IN ('', 'today') THEN
    RETURN today;
  ELSIF s = 'yesterday' THEN
    RETURN today - 1;
  ELSIF m IS NOT NULL AND m[4] IS NOT NULL THEN
    BEGIN
      RETURN make_date(m[4]::int, m[2]::int, m[1]::int);
    EXCEPTION WHEN others THEN
      NULL;
    END;
  ELSIF m IS NOT NULL THEN
    FOREACH y IN ARRAY ARRAY[y, y - 1] LOOP
      BEGIN
        d := make_date(y, m[2]::int, m[1]::int);
        IF d <= today THEN
          RETURN d;
        END IF;
      EXCEPTION WHEN others THEN
        NULL;
      END;
    END LOOP;
  END IF;
  PERFORM cmd.raise('SYNC-CMD-03', 'That date doesn''t exist: use dd/mm or dd/mm/yyyy');
END
$$;

-- ---------------------------------------------------------------- proposal

-- F10.8 (only the actions that take a party; ordered on the raw score, shown rounded)
CREATE OR REPLACE FUNCTION cmd.party_candidates(action text, typed text) RETURNS jsonb
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
DECLARE
  r jsonb;
BEGIN
  IF party_candidates.action IS NULL OR party_candidates.action NOT IN ('supplier_payment', 'customer_payment', 'sale_invoice') THEN
    PERFORM cmd.raise('SYNC-CMD-04', 'These parts don''t fit this command: check the party, cash and code');
  END IF;
  WITH c AS (
    SELECT p.id, p.name, p.kind, p.ice, p.city,
           cmd.key(p.name) = cmd.key(typed) AS exact,
           cmd.name_score(cmd.key(p.name), cmd.key(typed)) AS score
      FROM core.party p
     WHERE p.active
       AND p.kind IN (CASE WHEN party_candidates.action = 'supplier_payment' THEN 'supplier' ELSE 'customer' END, 'both')),
  k AS (
    SELECT c.*, row_number() OVER (ORDER BY c.exact DESC, c.score DESC, c.name, c.id) AS n
      FROM c WHERE c.exact OR c.score >= 0.30)
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'kind', k.kind, 'ice', k.ice, 'city', k.city,
                                               'exact', k.exact, 'score', round(k.score::numeric, 2)) ORDER BY k.n), '[]')
    INTO r FROM k WHERE k.n <= 10;
  RETURN r;
END
$$;

-- F10.7, F10.3, F10.5, F10.6
CREATE OR REPLACE FUNCTION cmd.propose(action text, party_text text, amount text, date text, cash boolean, code text) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_pay   boolean := propose.action IN ('supplier_payment', 'customer_payment');
  v_party text := nullif(btrim(regexp_replace(coalesce(propose.party_text, ''), '\s+', ' ', 'g')), '');
  v_amt   numeric;
  v_date  date;
  v_words text[];
  v_reads jsonb := '[]';
  v_alt   jsonb;
  i       int;
BEGIN
  -- F10.16
  IF v_role IS DISTINCT FROM 'accountant' THEN
    PERFORM cmd.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  -- F10.7 (only the combinations of F10.3: a sale takes no date, a fee no party, cash only on a payment, a code only on a sale)
  IF propose.action IS NULL OR propose.action NOT IN ('supplier_payment', 'customer_payment', 'bank_fee', 'sale_invoice')
     OR (propose.action = 'bank_fee') <> (v_party IS NULL)
     OR (coalesce(propose.cash, false) AND NOT v_pay)
     OR (propose.action = 'sale_invoice' AND nullif(btrim(propose.date), '') IS NOT NULL)
     OR (propose.code IS NOT NULL AND propose.action <> 'sale_invoice')
     OR (propose.code IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.tva_code t WHERE t.code = upper(btrim(propose.code)) AND t.active)) THEN
    PERFORM cmd.raise('SYNC-CMD-04', 'These parts don''t fit this command: check the party, cash and code');
  END IF;
  v_amt := cmd.amount(propose.amount);
  v_date := cmd.day(propose.date, core.today());

  -- F10.5 (the whole amount first; then each shorter run, its first words joined to the party text, when that names a party exactly)
  IF v_party IS NOT NULL THEN
    v_reads := jsonb_build_array(jsonb_build_object('party_text', v_party, 'amount', v_amt::text,
                                                    'party_candidates', cmd.party_candidates(propose.action, v_party)));
    v_words := regexp_split_to_array(btrim(propose.amount, E'   '), E'[   ]+');
    FOR i IN 1 .. coalesce(array_length(v_words, 1), 0) - 1 LOOP
      BEGIN
        v_alt := jsonb_build_object('party_text', v_party || ' ' || array_to_string(v_words[1:i], ' '),
                                    'amount', cmd.amount(array_to_string(v_words[i + 1:], ' '))::text);
        v_alt := v_alt || jsonb_build_object('party_candidates', cmd.party_candidates(propose.action, v_alt ->> 'party_text'));
        IF jsonb_path_exists(v_alt -> 'party_candidates', '$[*] ? (@.exact == true)') THEN
          v_reads := v_reads || jsonb_build_array(v_alt);
        END IF;
      EXCEPTION WHEN sqlstate 'PT422' THEN
        NULL;
      END;
    END LOOP;
  END IF;

  RETURN json_build_object(
    'action', propose.action,
    'template', CASE propose.action
                  WHEN 'supplier_payment' THEN CASE WHEN propose.cash THEN 'SUPP_PAY_CASH' ELSE 'SUPP_PAY' END
                  WHEN 'customer_payment' THEN CASE WHEN propose.cash THEN 'CUST_PAY_CASH' ELSE 'CUST_PAY' END
                  WHEN 'bank_fee' THEN 'BANK_FEE' END,
    'amount', v_amt::text,
    'date', v_date,
    'cash', coalesce(propose.cash, false),
    'code', upper(btrim(propose.code)),
    'readings', v_reads);
END
$$;

-- F10.10 (an exact open amount, on the action's side, matchable now, across years; an unknown party is not found)
CREATE OR REPLACE FUNCTION cmd.payment_candidates(action text, party_id uuid, amount text)
  RETURNS TABLE (id uuid, reference text, due_date date, open_amount numeric)
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_amt numeric;
BEGIN
  IF (core.whoami() ->> 'role') IS DISTINCT FROM 'accountant' THEN
    PERFORM cmd.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  IF payment_candidates.action IS NULL OR payment_candidates.action NOT IN ('supplier_payment', 'customer_payment')
     OR payment_candidates.party_id IS NULL THEN
    PERFORM cmd.raise('SYNC-CMD-04', 'These parts don''t fit this command: check the party, cash and code');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.party p WHERE p.id = payment_candidates.party_id) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  v_amt := cmd.amount(payment_candidates.amount);
  RETURN QUERY
    SELECT v.id, coalesce(v.number, v.supplier_number), v.due_date, v.open_amount
      FROM inv.v_invoice v
     WHERE v.party_id = payment_candidates.party_id
       AND v.kind = CASE payment_candidates.action WHEN 'supplier_payment' THEN 'purchase' ELSE 'sale' END
       AND v.entry_id IS NOT NULL
       AND v.status IN ('open', 'overdue', 'partly_paid', 'credited')
       AND v.open_amount > 0 AND v.open_amount = v_amt
       AND NOT EXISTS (SELECT 1 FROM core.draft_entry x
                        WHERE x.reverses_entry_id = v.entry_id AND x.status IN ('draft', 'submitted', 'rejected'))
     ORDER BY v.due_date, coalesce(v.number, v.supplier_number), v.id;
END
$$;

-- ---------------------------------------------------------------- search

-- F10.15 (one key on both sides; exact, then starting with, then containing; ties by label, then the native id; 5 per kind)
CREATE OR REPLACE FUNCTION cmd.search(text text) RETURNS TABLE (kind text, id text, label text, detail text)
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  q text := cmd.key(search.text);
BEGIN
  IF (core.whoami() ->> 'role') IS NULL OR (core.whoami() ->> 'role') NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    PERFORM cmd.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  IF q = '' THEN
    RETURN;
  END IF;
  RETURN QUERY
  WITH src AS (
    SELECT 'entry'::text AS kind, e.id::text AS id, lpad(e.id::text, 20, '0') AS sort, e.ref AS label,
           concat_ws(' · ', y.label, to_char(e.entry_date, 'DD/MM/YYYY'), e.label) AS detail, ARRAY[cmd.key(e.ref)] AS keys
      FROM core.v_entry e JOIN core.fiscal_year y ON y.id = e.fiscal_year_id
    UNION ALL
    SELECT 'invoice', v.id::text, v.id::text, coalesce(v.number, v.supplier_number),
           concat_ws(' · ', p.name, to_char(v.invoice_date, 'DD/MM/YYYY'), v.status), ARRAY[cmd.key(coalesce(v.number, v.supplier_number))]
      FROM inv.v_invoice v JOIN core.party p ON p.id = v.party_id
     WHERE coalesce(v.number, v.supplier_number) IS NOT NULL
    UNION ALL
    SELECT 'party', p.id::text, p.id::text, p.name, concat_ws(' · ', p.kind, p.ice, p.city), ARRAY[cmd.key(p.name), coalesce(p.ice, '')]
      FROM core.party p
    UNION ALL
    SELECT 'account', a.number, a.number, a.number || ' ' || a.label, NULL, ARRAY[a.number, cmd.key(a.label)]
      FROM core.account a),
  hits AS (
    SELECT s.*, (SELECT min(CASE WHEN k = q THEN 0 WHEN starts_with(k, q) THEN 1 WHEN strpos(k, q) > 0 THEN 2 END)
                   FROM unnest(s.keys) k) AS rank
      FROM src s),
  ranked AS (
    SELECT h.*, row_number() OVER (PARTITION BY h.kind ORDER BY h.rank, cmd.key(h.label), h.sort) AS n
      FROM hits h WHERE h.rank IS NOT NULL)
  SELECT r.kind, r.id, r.label, r.detail
    FROM ranked r WHERE r.n <= 5
   ORDER BY array_position(ARRAY['entry', 'invoice', 'party', 'account'], r.kind), r.n;
END
$$;

RESET ROLE;

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA cmd FROM PUBLIC;
-- F10.16, R.30
GRANT EXECUTE ON FUNCTION cmd.key(text) TO accountant, finance_manager, auditor;

-- migrate:down
