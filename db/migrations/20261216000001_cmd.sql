-- migrate:up

-- Command bar. Rules: docs/build/features/command-bar.md.
-- Read only (F10.2): the bar fills the normal forms, which make every record. The functions run with the caller's
-- rights, so every read goes through the caller's grants and row security; only cmd.name_score runs as sync_cmd,
-- to reach ext.similarity without granting ext to a user role.

CREATE SCHEMA cmd AUTHORIZATION sync_cmd;
GRANT USAGE ON SCHEMA cmd TO accountant, finance_manager, auditor;

SET LOCAL ROLE sync_cmd;

-- ---------------------------------------------------------------- words

-- F10.3
CREATE TABLE cmd.word (
  word    text PRIMARY KEY,
  lang    text NOT NULL CHECK (lang IN ('en', 'fr')),
  action  text NOT NULL CHECK (action IN ('supplier_payment', 'customer_payment', 'bank_fee', 'sale_invoice'))
);

-- F10.16, G5.3 GUARD
ALTER TABLE cmd.word ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
CREATE POLICY sync_cmd_insert ON cmd.word FOR INSERT TO sync_cmd WITH CHECK (true);
CREATE POLICY accountant_select ON cmd.word FOR SELECT TO accountant USING (true);

-- ---------------------------------------------------------------- helpers (no table read, R.30)

CREATE FUNCTION cmd.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = cmd, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING ERRCODE = CASE WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END, MESSAGE = message, HINT = code;
END
$$;

-- F10.6, G2.2-G2.5 (read from the text as typed; numeric only once the text is known to be an amount)
CREATE FUNCTION cmd.amount(typed text) RETURNS numeric
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = cmd, pg_temp
AS $$
DECLARE
  s text := btrim(regexp_replace(coalesce(typed, ''), '\s+', ' ', 'g'));
  v numeric;
BEGIN
  IF s !~ '^[0-9][0-9 ]*([.,][0-9]{1,2})?$' OR s ~ ' [.,]'
     OR length(ltrim(replace(split_part(replace(s, ',', '.'), '.', 1), ' ', ''), '0')) > 12 THEN
    PERFORM cmd.raise('SYNC-CMD-01', 'Couldn''t read the amount (both comma and dot?)');
  END IF;
  v := replace(replace(s, ' ', ''), ',', '.')::numeric;
  IF v <= 0 THEN
    PERFORM cmd.raise('SYNC-CMD-01', 'Couldn''t read the amount (both comma and dot?)');
  END IF;
  RETURN v::numeric(14,2);
END
$$;

-- F10.6, N.9 (today is passed in, so the helper reads no table)
CREATE FUNCTION cmd.day(typed text, today date) RETURNS date
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = cmd, pg_temp
AS $$
DECLARE
  s text := lower(btrim(coalesce(typed, '')));
  m text[];
  d date;
BEGIN
  IF s IN ('', 'today') THEN
    RETURN today;
  ELSIF s = 'yesterday' THEN
    RETURN today - 1;
  END IF;
  m := regexp_match(s, '^([0-9]{1,2})/([0-9]{1,2})(/([0-9]{4}))?$');
  BEGIN
    IF m IS NULL THEN
      RAISE EXCEPTION 'no date';
    END IF;
    d := make_date(coalesce(m[4]::int, extract(year FROM today)::int), m[2]::int, m[1]::int);
    -- dd/mm: the last time that day came round
    IF m[4] IS NULL AND d > today THEN
      d := make_date(extract(year FROM today)::int - 1, m[2]::int, m[1]::int);
    END IF;
  EXCEPTION WHEN others THEN
    PERFORM cmd.raise('SYNC-CMD-03', 'That date doesn''t exist: use dd/mm or dd/mm/yyyy');
  END;
  RETURN d;
END
$$;

-- ---------------------------------------------------------------- name similarity

-- F10.9, G5.4, R.26 (the only function of cmd that runs as its owner: it reads no table and returns a score)
CREATE FUNCTION cmd.name_score(a text, b text) RETURNS real
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = cmd, pg_temp
AS $$
BEGIN
  PERFORM core.me_as('accountant');
  RETURN ext.similarity(lower(a), lower(b));
END
$$;

-- ---------------------------------------------------------------- proposal

-- F10.8 (active parties of the action's side, exact names first, then by score)
CREATE FUNCTION cmd.party_candidates(action text, typed text) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = cmd, pg_temp
BEGIN ATOMIC
  WITH q AS (SELECT lower(btrim(regexp_replace(typed, '\s+', ' ', 'g'))) AS t),
  c AS (
    SELECT p.id, p.name, p.kind, p.ice, p.city,
           lower(btrim(regexp_replace(p.name, '\s+', ' ', 'g'))) = q.t AS exact,
           cmd.name_score(btrim(regexp_replace(p.name, '\s+', ' ', 'g')), q.t) AS score
      FROM core.party p, q
     WHERE p.active
       AND p.kind IN (CASE WHEN action = 'supplier_payment' THEN 'supplier' ELSE 'customer' END, 'both')),
  k AS (
    SELECT c.* FROM c WHERE c.exact OR c.score >= 0.30
     ORDER BY c.exact DESC, c.score DESC, c.name, c.id LIMIT 10)
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'name', k.name, 'kind', k.kind, 'ice', k.ice, 'city', k.city,
                                               'exact', k.exact, 'score', round(k.score::numeric, 2))
                            ORDER BY k.exact DESC, k.score DESC, k.name, k.id), '[]')
    FROM k;
END;

-- F10.7, F10.3, F10.5, F10.6
CREATE FUNCTION cmd.propose(action text, party_text text, amount text, date text, cash boolean, code text) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_pay   boolean := propose.action IN ('supplier_payment', 'customer_payment');
  v_party text := nullif(btrim(regexp_replace(coalesce(propose.party_text, ''), '\s+', ' ', 'g')), '');
  v_typed text := btrim(regexp_replace(coalesce(propose.amount, ''), '\s+', ' ', 'g'));
  v_amt   numeric;
  v_date  date;
  v_reads jsonb := '[]';
  v_c     jsonb;
  v_alt   jsonb;
BEGIN
  -- F10.16
  IF v_role IS DISTINCT FROM 'accountant' THEN
    PERFORM cmd.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  -- F10.7 (only the combinations of F10.3)
  IF propose.action IS NULL OR propose.action NOT IN ('supplier_payment', 'customer_payment', 'bank_fee', 'sale_invoice')
     OR (propose.action = 'bank_fee') <> (v_party IS NULL)
     OR (coalesce(propose.cash, false) AND NOT v_pay)
     OR (propose.code IS NOT NULL AND propose.action <> 'sale_invoice')
     OR (propose.code IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.tva_code t WHERE t.code = upper(btrim(propose.code)) AND t.active)) THEN
    PERFORM cmd.raise('SYNC-CMD-04', 'These parts don''t fit this command: check the party, cash and code');
  END IF;
  v_amt := cmd.amount(v_typed);
  v_date := cmd.day(propose.date, core.today());

  -- F10.5 (the longest amount run is the first reading; dropping its first group gives the other, shown when its
  -- party text names a party exactly)
  IF v_party IS NOT NULL THEN
    v_c := cmd.party_candidates(propose.action, v_party);
    v_reads := jsonb_build_array(jsonb_build_object('party_text', v_party, 'amount', v_amt::text, 'party_candidates', v_c));
    IF strpos(v_typed, ' ') > 0 THEN
      BEGIN
        v_alt := jsonb_build_object('party_text', v_party || ' ' || split_part(v_typed, ' ', 1),
                                    'amount', cmd.amount(substr(v_typed, strpos(v_typed, ' ') + 1))::text);
        v_alt := v_alt || jsonb_build_object('party_candidates', cmd.party_candidates(propose.action, v_alt ->> 'party_text'));
        IF jsonb_path_exists(v_alt -> 'party_candidates', '$[*] ? (@.exact == true)') THEN
          v_reads := v_reads || jsonb_build_array(v_alt);
        END IF;
      EXCEPTION WHEN sqlstate 'PT422' THEN
        NULL;
      END;
    END IF;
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

-- F10.10 (an exact open amount, on the action's side, matchable now, across years)
CREATE FUNCTION cmd.payment_candidates(action text, party_id uuid, amount text)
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

-- F10.15 (exact, then starting with, then containing; 5 per kind)
CREATE FUNCTION cmd.search(text text) RETURNS TABLE (kind text, id text, label text, detail text)
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  q text := lower(btrim(regexp_replace(coalesce(search.text, ''), '\s+', ' ', 'g')));
BEGIN
  IF (core.whoami() ->> 'role') IS NULL OR (core.whoami() ->> 'role') NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    PERFORM cmd.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  IF q = '' THEN
    RETURN;
  END IF;
  RETURN QUERY
  WITH hits AS (
    SELECT 'entry'::text AS kind, e.id::text AS id, e.ref AS label,
           concat_ws(' · ', y.label, to_char(e.entry_date, 'DD/MM/YYYY'), e.label) AS detail,
           CASE WHEN lower(e.ref) = q THEN 0 WHEN starts_with(lower(e.ref), q) THEN 1 ELSE 2 END AS rank
      FROM core.v_entry e JOIN core.fiscal_year y ON y.id = e.fiscal_year_id
     WHERE strpos(lower(e.ref), q) > 0
    UNION ALL
    SELECT 'invoice', v.id::text, coalesce(v.number, v.supplier_number),
           concat_ws(' · ', p.name, to_char(v.invoice_date, 'DD/MM/YYYY'), v.status),
           CASE WHEN lower(coalesce(v.number, v.supplier_number)) = q THEN 0
                WHEN starts_with(lower(coalesce(v.number, v.supplier_number)), q) THEN 1 ELSE 2 END
      FROM inv.v_invoice v JOIN core.party p ON p.id = v.party_id
     WHERE strpos(lower(coalesce(v.number, v.supplier_number)), q) > 0
    UNION ALL
    SELECT 'party', p.id::text, p.name, concat_ws(' · ', p.kind, p.ice, p.city),
           CASE WHEN lower(p.name) = q OR p.ice = q THEN 0 WHEN starts_with(lower(p.name), q) OR starts_with(p.ice, q) THEN 1 ELSE 2 END
      FROM core.party p
     WHERE strpos(lower(p.name), q) > 0 OR strpos(coalesce(p.ice, ''), q) > 0
    UNION ALL
    SELECT 'account', a.number, a.number || ' ' || a.label, NULL,
           CASE WHEN a.number = q OR lower(a.label) = q THEN 0 WHEN starts_with(a.number, q) OR starts_with(lower(a.label), q) THEN 1 ELSE 2 END
      FROM core.account a
     WHERE starts_with(a.number, q) OR strpos(lower(a.label), q) > 0),
  ranked AS (
    SELECT h.*, row_number() OVER (PARTITION BY h.kind ORDER BY h.rank, h.label, h.id) AS n FROM hits h)
  SELECT r.kind, r.id, r.label, r.detail
    FROM ranked r WHERE r.n <= 5
   ORDER BY array_position(ARRAY['entry', 'invoice', 'party', 'account'], r.kind), r.n;
END
$$;

-- ---------------------------------------------------------------- seeds

-- F10.3, P3.7 (as the owner role; the seed audit row is written below, P3.10)
INSERT INTO cmd.word (word, lang, action) VALUES
  ('paid', 'en', 'supplier_payment'), ('payé', 'fr', 'supplier_payment'),
  ('received', 'en', 'customer_payment'), ('reçu', 'fr', 'customer_payment'),
  ('fee', 'en', 'bank_fee'), ('frais', 'fr', 'bank_fee'),
  ('invoice', 'en', 'sale_invoice'), ('facture', 'fr', 'sale_invoice');

RESET ROLE;

-- P3.10
SELECT core.audit('rule', 'seed', 'migration', 'cmd', NULL, jsonb_build_object('words', 8),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA cmd FROM PUBLIC;
-- F10.16, R.30 (the helpers read no table and run inside the accountant's functions)
GRANT SELECT ON cmd.word TO accountant;
GRANT EXECUTE ON FUNCTION cmd.propose(text, text, text, text, boolean, text), cmd.payment_candidates(text, uuid, text),
  cmd.name_score(text, text), cmd.party_candidates(text, text), cmd.amount(text), cmd.day(text, date), cmd.raise(text, text)
  TO accountant;
GRANT EXECUTE ON FUNCTION cmd.search(text) TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION cmd.raise(text, text) TO finance_manager, auditor;

-- migrate:down
