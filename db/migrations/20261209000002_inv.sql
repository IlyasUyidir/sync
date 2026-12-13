-- migrate:up

-- Invoices, payments, matching. Rules: docs/build/features/invoices.md.
-- Conventions as core_base. Objects belong to sync_inv; functions run as sync_inv and reach core through
-- its studs (C16.1): reads (C16.2), drafts (C16.3), meta (C16.4), the reaction m_10_inv (C16.5) and draft checks (C16.8).

CREATE SCHEMA inv AUTHORIZATION sync_inv;
GRANT USAGE ON SCHEMA inv TO accountant, finance_manager, auditor, sync_engine;

-- ---------------------------------------------------------------- reads of core (stud 1)

-- C16.2
GRANT SELECT ON core.entry, core.entry_line, core.entry_seal, core.draft_entry, core.draft_line, core.party,
  core.company, core.journal, core.fiscal_year, core.period, core.account, core.template, core.tva_code
  TO sync_inv;
GRANT REFERENCES ON core.party, core.draft_entry, core.entry, core.entry_line, core.document, core.account,
  core.fiscal_year, core.tva_code TO sync_inv;
-- F4.27 (the signed agreement exists)
GRANT SELECT (id) ON core.document TO sync_inv;
CREATE POLICY sync_inv_select ON core.document    FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.entry       FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.entry_line  FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.entry_seal  FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.draft_entry FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.draft_line  FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.party       FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.company     FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.journal     FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.fiscal_year FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.period      FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.account     FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.template    FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_select ON core.tva_code    FOR SELECT TO sync_inv USING (true);
GRANT EXECUTE ON FUNCTION core.today(), core.company_ready_for_sales() TO sync_inv;
-- C16.16
GRANT EXECUTE ON FUNCTION core.draft_from_template(text, jsonb), core.draft_regenerate(uuid, int, jsonb) TO sync_inv;

SET LOCAL ROLE sync_inv;

-- ---------------------------------------------------------------- tables

CREATE TABLE inv.invoice (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind                text NOT NULL CHECK (kind IN ('sale', 'sale_credit', 'purchase', 'purchase_credit')),
  party_id            uuid NOT NULL REFERENCES core.party,
  invoice_date        date NOT NULL,
  due_date            date NOT NULL,
  posting_date        date NOT NULL,
  supplier_number     text CHECK (btrim(supplier_number) <> ''),
  credits_invoice_id  uuid REFERENCES inv.invoice,
  deductible          boolean NOT NULL DEFAULT true,
  notes               text,
  draft_id            uuid NOT NULL UNIQUE REFERENCES core.draft_entry,
  -- F4.3 (above 120 days: the trigger asks for the party's sector_decree_ref)
  CHECK (due_date BETWEEN invoice_date AND invoice_date + 180),
  -- F4.5
  CHECK ((kind IN ('purchase', 'purchase_credit')) = (supplier_number IS NOT NULL)),
  CHECK ((kind IN ('sale_credit', 'purchase_credit')) = (credits_invoice_id IS NOT NULL)),
  -- F4.15
  CHECK (kind IN ('purchase', 'purchase_credit') OR deductible)
);

CREATE TABLE inv.invoice_item (
  invoice_id       uuid NOT NULL REFERENCES inv.invoice ON DELETE CASCADE,
  line_no          smallint NOT NULL CHECK (line_no > 0),
  description      text NOT NULL CHECK (btrim(description) <> ''),
  -- F4.6
  quantity         numeric(12,3) NOT NULL CHECK (quantity > 0),
  unit_price       numeric(14,2) NOT NULL CHECK (unit_price >= 0),
  discount_pct     numeric(5,2) NOT NULL DEFAULT 0 CHECK (discount_pct BETWEEN 0 AND 100),
  tva_code         text NOT NULL REFERENCES core.tva_code,
  account_no       text NOT NULL REFERENCES core.account,
  -- F4.7
  ht               numeric(14,2) GENERATED ALWAYS AS (round(quantity * unit_price * (1 - discount_pct / 100), 2)) STORED,
  -- F4.22 (the line of the credited invoice (credit notes only, by trigger))
  credits_line_no  smallint,
  PRIMARY KEY (invoice_id, line_no)
);

-- F4.13 (purchase kinds only, by trigger)
CREATE TABLE inv.tax_override (
  invoice_id  uuid NOT NULL REFERENCES inv.invoice ON DELETE CASCADE,
  tva_code    text NOT NULL REFERENCES core.tva_code,
  amount      numeric(14,2) NOT NULL CHECK (amount >= 0),
  PRIMARY KEY (invoice_id, tva_code)
);

-- F4.19
CREATE TABLE inv.number_counter (
  fiscal_year_id  int NOT NULL REFERENCES core.fiscal_year,
  series          text NOT NULL CHECK (series IN ('FAC', 'AV')),
  last_number     int NOT NULL DEFAULT 0,
  PRIMARY KEY (fiscal_year_id, series)
);

CREATE TABLE inv.invoice_number (
  invoice_id      uuid PRIMARY KEY REFERENCES inv.invoice,
  series          text NOT NULL CHECK (series IN ('FAC', 'AV')),
  -- the entry's fiscal year; no foreign key: the key check of a referencing row needs UPDATE (G7.5)
  fiscal_year_id  int NOT NULL,
  number          int NOT NULL CHECK (number > 0),
  entry_id        bigint NOT NULL UNIQUE REFERENCES core.entry,
  ref             text NOT NULL,
  UNIQUE (series, fiscal_year_id, number)
);

-- F4.21
CREATE TABLE inv.invoice_snapshot (
  invoice_id  uuid PRIMARY KEY REFERENCES inv.invoice,
  seller      jsonb NOT NULL,
  customer    jsonb NOT NULL
);

-- F4.26, F4.27
CREATE TABLE inv.payment (
  entry_id         bigint PRIMARY KEY REFERENCES core.entry,
  method           text NOT NULL CHECK (method IN ('transfer', 'cheque', 'card', 'bill', 'compensation', 'cash')),
  reference        text CHECK (btrim(reference) <> ''),
  instrument_date  date,
  offset_doc_id    uuid REFERENCES core.document,
  CHECK (method IN ('cash', 'compensation') OR reference IS NOT NULL),
  CHECK (method <> 'compensation' OR offset_doc_id IS NOT NULL)
);

-- F4.31, F4.33
CREATE TABLE inv.allocation (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  kind            text NOT NULL CHECK (kind IN ('match', 'unmatch')),
  debit_line_id   bigint NOT NULL REFERENCES core.entry_line,
  credit_line_id  bigint NOT NULL REFERENCES core.entry_line,
  amount          numeric(14,2) NOT NULL CHECK (amount > 0),
  -- the match it undoes (checked by the trigger: a key check on this append-only table would need UPDATE)
  unmatches_id    bigint UNIQUE,
  source          text NOT NULL CHECK (source IN ('payment', 'manual', 'credit')),
  reason          text,
  -- F4.36
  on_date         date NOT NULL,
  created_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK ((kind = 'unmatch') = (unmatches_id IS NOT NULL)),
  CHECK (kind = 'match' OR btrim(reason) <> '')
);

CREATE INDEX allocation_debit_line ON inv.allocation (debit_line_id);
CREATE INDEX allocation_credit_line ON inv.allocation (credit_line_id);
CREATE INDEX invoice_credits ON inv.invoice (credits_invoice_id);
CREATE INDEX invoice_party ON inv.invoice (party_id);

-- ---------------------------------------------------------------- grants

-- G7.5
REVOKE UPDATE, DELETE, TRUNCATE ON inv.invoice_number, inv.invoice_snapshot, inv.payment, inv.allocation FROM sync_inv;
REVOKE TRUNCATE ON inv.invoice, inv.invoice_item, inv.tax_override, inv.number_counter FROM sync_inv;
REVOKE DELETE ON inv.invoice, inv.number_counter FROM sync_inv;
-- R.35
GRANT SELECT ON ALL TABLES IN SCHEMA inv TO accountant, finance_manager, auditor;

-- ---------------------------------------------------------------- row security

ALTER TABLE inv.invoice          ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE inv.invoice_item     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE inv.tax_override     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE inv.number_counter   ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE inv.invoice_number   ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE inv.invoice_snapshot ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE inv.payment          ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE inv.allocation       ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- sync_inv is reached only through functions that check their caller with core.me().
-- R.35, R.42
DO $$
DECLARE
  t text;
  r text;
BEGIN
  FOREACH t IN ARRAY ARRAY['invoice', 'invoice_item', 'tax_override', 'number_counter', 'invoice_number',
                           'invoice_snapshot', 'payment', 'allocation'] LOOP
    EXECUTE format('CREATE POLICY sync_inv_select ON inv.%I FOR SELECT TO sync_inv USING (true)', t);
    EXECUTE format('CREATE POLICY sync_inv_insert ON inv.%I FOR INSERT TO sync_inv WITH CHECK (true)', t);
    FOREACH r IN ARRAY ARRAY['accountant', 'finance_manager', 'auditor'] LOOP
      EXECUTE format('CREATE POLICY %I ON inv.%I FOR SELECT TO %I USING (true)', r || '_select', t, r);
    END LOOP;
  END LOOP;
  FOREACH t IN ARRAY ARRAY['invoice', 'invoice_item', 'tax_override', 'number_counter'] LOOP
    EXECUTE format('CREATE POLICY sync_inv_update ON inv.%I FOR UPDATE TO sync_inv USING (true) WITH CHECK (true)', t);
  END LOOP;
  -- G7.7
  FOREACH t IN ARRAY ARRAY['invoice_item', 'tax_override'] LOOP
    EXECUTE format('CREATE POLICY sync_inv_delete ON inv.%I FOR DELETE TO sync_inv USING (true)', t);
  END LOOP;
END
$$;

-- ---------------------------------------------------------------- helpers

-- G6.3 (the HTTP status of each code of SYNC-INV)
CREATE FUNCTION inv.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-INV-01', 'SYNC-INV-02', 'SYNC-INV-04', 'SYNC-INV-05', 'SYNC-INV-10',
                                 'SYNC-INV-12', 'SYNC-INV-18') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

-- N.8
CREATE FUNCTION inv.is_collective(account_no text) RETURNS boolean
  LANGUAGE sql IMMUTABLE
  SET search_path = inv, pg_temp
  RETURN left(account_no, 4) IN ('3421', '4411', '4481', '4421');

-- The entry an invoice posted, or null.
CREATE FUNCTION inv.invoice_entry(invoice_id uuid) RETURNS bigint
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT e.id FROM inv.invoice i JOIN core.entry e ON e.draft_id = i.draft_id WHERE i.id = invoice_id);

-- F4.11 (the TTC line with the party (3421 or 4411) of a posted invoice)
CREATE FUNCTION inv.party_line(invoice_id uuid) RETURNS bigint
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT l.id FROM core.entry_line l
           WHERE l.entry_id = inv.invoice_entry(invoice_id) AND l.party_id IS NOT NULL
             AND l.account_no IN ('3421', '4411')
           ORDER BY l.line_no LIMIT 1);

-- F4.56
CREATE FUNCTION inv.matched(line_id bigint) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT coalesce(sum(a.amount), 0) FROM inv.allocation a
           WHERE a.kind = 'match' AND line_id IN (a.debit_line_id, a.credit_line_id)
             AND NOT EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = a.id));

CREATE FUNCTION inv.line_remaining(line_id bigint) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT l.debit + l.credit - inv.matched(l.id) FROM core.entry_line l WHERE l.id = line_id);

-- TTC of an invoice: its party line, from the entry once posted, else from the draft.
CREATE FUNCTION inv.invoice_ttc(invoice_id uuid) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN coalesce(
    (SELECT l.debit + l.credit FROM core.entry_line l WHERE l.id = inv.party_line(invoice_id)),
    (SELECT sum(l.debit + l.credit) FROM inv.invoice i JOIN core.draft_line l ON l.draft_id = i.draft_id
      WHERE i.id = invoice_id AND l.party_id IS NOT NULL AND l.account_no IN ('3421', '4411')));

-- F4.24, F4.41: a posted invoice whose entry is reversed.
CREATE FUNCTION inv.is_reversed(invoice_id uuid) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = inv.invoice_entry(invoice_id));

-- F4.22, F4.41 (TTC of the credit notes of an invoice that count: posted and not reversed, or submitted unless
-- `posted_only`; other than `except_id`)
CREATE FUNCTION inv.credited(invoice_id uuid, except_id uuid, posted_only boolean) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN coalesce(
    (SELECT sum(inv.invoice_ttc(n.id)) FROM inv.invoice n JOIN core.draft_entry d ON d.id = n.draft_id
      WHERE n.credits_invoice_id = credited.invoice_id AND n.id IS DISTINCT FROM credited.except_id
        AND CASE WHEN inv.invoice_entry(n.id) IS NOT NULL THEN NOT inv.is_reversed(n.id)
                 ELSE d.status = 'submitted' AND NOT credited.posted_only END), 0);

-- F4.22 (what remains to credit, counting credit notes posted or submitted, other than `except_id`)
CREATE FUNCTION inv.credit_remaining(invoice_id uuid, except_id uuid) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN inv.invoice_ttc(invoice_id) - inv.credited(invoice_id, except_id, false);

-- F4.41 (a posted invoice whose entry is reversed, or a sale or purchase credited in full)
CREATE FUNCTION inv.is_cancelled(invoice_id uuid) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN inv.is_reversed(invoice_id)
      OR (SELECT i.kind IN ('sale', 'purchase') AND inv.invoice_entry(i.id) IS NOT NULL
                 AND inv.credited(i.id, NULL, true) >= inv.invoice_ttc(i.id)
            FROM inv.invoice i WHERE i.id = is_cancelled.invoice_id);

-- F4.22 (why the items of a credit note of `credits`, other than `self`, credit more of a line than it has: each
-- line named once, its HT at most what the credit notes posted, or submitted unless `posted_only`, left on it)
CREATE FUNCTION inv.credit_line_problem(credits uuid, items jsonb, self uuid, posted_only boolean) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_it   jsonb;
  v_seen smallint[] := '{}';
  v_src  inv.invoice_item;
  v_left numeric;
BEGIN
  FOR v_it IN SELECT x FROM jsonb_array_elements(credit_line_problem.items) x ORDER BY (x ->> 'line_no')::int LOOP
    IF (v_it ->> 'credits_line_no')::smallint = ANY (v_seen) THEN
      RETURN format('Item %s: line %s is credited once per credit note', v_it ->> 'line_no', v_it ->> 'credits_line_no');
    END IF;
    v_seen := v_seen || (v_it ->> 'credits_line_no')::smallint;
    SELECT x.* INTO v_src FROM inv.invoice_item x
     WHERE x.invoice_id = credit_line_problem.credits AND x.line_no = (v_it ->> 'credits_line_no')::smallint;
    v_left := v_src.ht - coalesce(
      (SELECT sum(it.ht) FROM inv.invoice n JOIN core.draft_entry d ON d.id = n.draft_id
         JOIN inv.invoice_item it ON it.invoice_id = n.id AND it.credits_line_no = v_src.line_no
        WHERE n.credits_invoice_id = credit_line_problem.credits AND n.id IS DISTINCT FROM credit_line_problem.self
          AND CASE WHEN inv.invoice_entry(n.id) IS NOT NULL THEN NOT inv.is_reversed(n.id)
                   ELSE d.status = 'submitted' AND NOT credit_line_problem.posted_only END), 0);
    IF (v_it ->> 'ht')::numeric > v_left THEN
      RETURN format('Item %s: line %s has %s left to credit', v_it ->> 'line_no', v_src.line_no, core.fmt_amount(greatest(v_left, 0)));
    END IF;
  END LOOP;
  RETURN NULL;
END
$$;

-- The items of an invoice, as inv.credit_line_problem reads them.
CREATE FUNCTION inv.items_json(invoice_id uuid) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('line_no', it.line_no, 'credits_line_no', it.credits_line_no, 'ht', it.ht)), '[]'::jsonb)
            FROM inv.invoice_item it WHERE it.invoice_id = items_json.invoice_id);

-- F4.22 (why an invoice cannot be credited by credit note `self` of `kind`, or null; cancelled as F4.41, but by others than `self`)
CREATE FUNCTION inv.credit_target_problem(target uuid, kind text, self uuid) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_t inv.invoice;
  v_want text := CASE credit_target_problem.kind WHEN 'sale_credit' THEN 'sale' ELSE 'purchase' END;
BEGIN
  SELECT x.* INTO v_t FROM inv.invoice x WHERE x.id = credit_target_problem.target;
  IF v_t.id IS NULL OR v_t.kind <> v_want OR inv.invoice_entry(v_t.id) IS NULL OR inv.is_reversed(v_t.id)
     OR inv.credited(v_t.id, credit_target_problem.self, true) >= inv.invoice_ttc(v_t.id) THEN
    RETURN format('A credit note needs a posted %s of the same party, not cancelled', v_want);
  END IF;
  RETURN NULL;
END
$$;

-- F4.4
CREATE FUNCTION inv.posting_default(invoice_date date) RETURNS date
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_from date := invoice_date;
  v_day  date;
  v_filed boolean := false;
BEGIN
  -- C16.12 (TVA locks are read once the tva plugin exists)
  IF to_regprocedure('tva.is_filed(date)') IS NOT NULL THEN
    EXECUTE 'SELECT tva.is_filed($1)' INTO v_filed USING invoice_date;
  END IF;
  IF NOT v_filed AND EXISTS (SELECT 1 FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id
                              WHERE p.status = 'open' AND y.status = 'open' AND invoice_date BETWEEN p.starts_on AND p.ends_on) THEN
    RETURN invoice_date;
  END IF;
  IF to_regprocedure('tva.first_unlocked_day()') IS NOT NULL THEN
    EXECUTE 'SELECT tva.first_unlocked_day()' INTO v_day;
    v_from := greatest(v_from, v_day);
  END IF;
  SELECT min(greatest(p.starts_on, v_from)) INTO v_day
    FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id
   WHERE p.status = 'open' AND y.status = 'open' AND p.ends_on >= v_from;
  RETURN coalesce(v_day, invoice_date);
END
$$;

-- F4.6 (the first problem of an item, or null)
CREATE FUNCTION inv.item_problem(item jsonb, kind text) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  q  numeric;
  pr numeric;
  dc numeric;
  pre text := CASE WHEN item_problem.kind LIKE 'sale%' THEN '71' ELSE '6' END;
BEGIN
  BEGIN
    q := (item ->> 'quantity')::numeric;
    pr := (item ->> 'unit_price')::numeric;
    dc := coalesce((item ->> 'discount_pct')::numeric, 0);
  EXCEPTION WHEN invalid_text_representation THEN
    RETURN 'quantity, unit price and discount must be numbers';
  END;
  IF coalesce(btrim(item ->> 'description'), '') = '' THEN
    RETURN 'a description is required';
  ELSIF q IS NULL OR q <= 0 OR q <> round(q, 3) OR q >= 1e9 THEN
    RETURN 'quantity must be above 0, with at most 3 decimals';
  ELSIF pr IS NULL OR pr < 0 OR pr <> round(pr, 2) OR pr >= 1e12 THEN
    RETURN 'unit price must be 0 or more, with at most 2 decimals';
  ELSIF dc < 0 OR dc > 100 OR dc <> round(dc, 2) THEN
    RETURN 'discount must be between 0 and 100 %';
  ELSIF NOT EXISTS (SELECT 1 FROM core.tva_code c WHERE c.code = item ->> 'tva_code' AND c.active) THEN
    RETURN format('TVA code %s does not exist', coalesce(item ->> 'tva_code', '—'));
  ELSIF left(coalesce(item ->> 'account_no', ''), length(pre)) <> pre THEN
    RETURN format('account %s is not under %s', coalesce(item ->> 'account_no', '—'), pre);
  END IF;
  RETURN NULL;
END
$$;

CREATE FUNCTION inv.template_of(kind text) RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = inv, pg_temp
  RETURN CASE kind WHEN 'sale' THEN 'SALE' WHEN 'sale_credit' THEN 'SALE_CREDIT'
                   WHEN 'purchase' THEN 'PUR_EXP' WHEN 'purchase_credit' THEN 'PUR_CREDIT' END;

-- F4.11 (engine parameters of an invoice, from its rows. Items with an HT of 0 make no line)
CREATE FUNCTION inv.engine_params(invoice_id uuid) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (
    SELECT jsonb_build_object(
             'date', i.posting_date,
             'document_date', coalesce(c.invoice_date, i.invoice_date),
             'party_id', i.party_id,
             'deductible', i.deductible,
             'items', coalesce((SELECT jsonb_agg(jsonb_build_object(
                         'ht', it.ht, 'tva_code', it.tva_code,
                         'accounts', jsonb_build_object(CASE WHEN i.kind LIKE 'sale%' THEN 'revenue' ELSE 'expense' END, it.account_no))
                         ORDER BY it.line_no)
                         FROM inv.invoice_item it WHERE it.invoice_id = i.id AND it.ht > 0), '[]'::jsonb),
             'tax_override', coalesce((SELECT jsonb_object_agg(o.tva_code, o.amount)
                                         FROM inv.tax_override o WHERE o.invoice_id = i.id), '{}'::jsonb))
      FROM inv.invoice i LEFT JOIN inv.invoice c ON c.id = i.credits_invoice_id
     WHERE i.id = engine_params.invoice_id);

CREATE FUNCTION inv.invoice_json(invoice_id uuid) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT to_jsonb(i) || jsonb_build_object(
            'items', coalesce((SELECT jsonb_agg(to_jsonb(it) - 'invoice_id' ORDER BY it.line_no)
                                 FROM inv.invoice_item it WHERE it.invoice_id = i.id), '[]'::jsonb),
            'tax_override', coalesce((SELECT jsonb_object_agg(o.tva_code, o.amount)
                                        FROM inv.tax_override o WHERE o.invoice_id = i.id), '{}'::jsonb))
            FROM inv.invoice i WHERE i.id = invoice_json.invoice_id);

-- F4.27, F4.28: the code and message of the first proof problem, or nulls.
CREATE FUNCTION inv.proof_problem(method text, reference text, offset_doc_id uuid, journal_code text,
                                  OUT code text, OUT message text)
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_kind text := (SELECT j.kind FROM core.journal j WHERE j.code = proof_problem.journal_code);
BEGIN
  -- F4.28 (cash in a cash journal; a compensation, which moves no money, in a general journal; the others in a bank journal)
  IF proof_problem.method IS NULL OR proof_problem.method NOT IN ('transfer', 'cheque', 'card', 'bill', 'compensation', 'cash')
     OR v_kind IS DISTINCT FROM (CASE proof_problem.method WHEN 'cash' THEN 'cash' WHEN 'compensation' THEN 'general' ELSE 'bank' END) THEN
    code := 'SYNC-INV-14';
    message := format('Method %s doesn''t fit journal %s', coalesce(proof_problem.method, '—'), proof_problem.journal_code);
  ELSIF proof_problem.method IN ('cheque', 'transfer', 'bill', 'card') AND coalesce(btrim(proof_problem.reference), '') = '' THEN
    code := 'SYNC-INV-13';
    message := 'Add the payment proof: ' || CASE proof_problem.method WHEN 'cheque' THEN 'cheque number'
                 WHEN 'transfer' THEN 'transfer reference' WHEN 'bill' THEN 'bill number' ELSE 'card authorisation number' END;
  ELSIF proof_problem.method = 'compensation'
        AND NOT EXISTS (SELECT 1 FROM core.document d WHERE d.id = proof_problem.offset_doc_id) THEN
    code := 'SYNC-INV-13';
    message := 'Add the payment proof: signed offset agreement';
  END IF;
END
$$;

-- F4.17 (why a sale to `party_id` cannot be numbered now: its code and message, first one first)
CREATE FUNCTION inv.sale_problems(party_id uuid) RETURNS TABLE (code text, message text)
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_miss text;
  v_p    core.party;
BEGIN
  SELECT string_agg(r, ', ') INTO v_miss FROM core.company_ready_for_sales() r;
  IF v_miss IS NOT NULL THEN
    code := 'SYNC-INV-06'; message := format('Company profile is missing %s', v_miss);
    RETURN NEXT;
  END IF;
  SELECT x.* INTO v_p FROM core.party x WHERE x.id = sale_problems.party_id;
  IF v_p.is_professional AND v_p.ice IS NULL THEN
    code := 'SYNC-INV-07'; message := format('Customer %s needs an ICE', v_p.name);
    RETURN NEXT;
  END IF;
END
$$;

-- Today for the views: they are read by users, who do not execute core.today().
CREATE FUNCTION inv.today() RETURNS date
  LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
  RETURN (SELECT core.today() FROM core.me());

-- ---------------------------------------------------------------- views

-- F4.56
CREATE VIEW inv.v_allocation_active AS
  SELECT a.id, a.debit_line_id, a.credit_line_id, a.amount, a.source, a.on_date, a.created_at
    FROM inv.allocation a
   WHERE a.kind = 'match' AND NOT EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = a.id);

-- F4.57, F4.41, F4.42
CREATE VIEW inv.v_invoice AS
  WITH b AS (
    SELECT i.*, d.status AS draft_status, e.id AS entry_id, n.ref AS number,
           (SELECT l.id FROM core.entry_line l
             WHERE l.entry_id = e.id AND l.party_id IS NOT NULL AND l.account_no IN ('3421', '4411')
             ORDER BY l.line_no LIMIT 1) AS party_line_id,
           EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id) AS reversed
      FROM inv.invoice i
      JOIN core.draft_entry d ON d.id = i.draft_id
      LEFT JOIN core.entry e ON e.draft_id = i.draft_id
      LEFT JOIN inv.invoice_number n ON n.invoice_id = i.id),
  t AS (
    SELECT b.*,
           coalesce((SELECT sum(l.debit + l.credit) FROM core.entry_line l WHERE l.id = b.party_line_id),
                    (SELECT sum(l.debit + l.credit) FROM core.draft_line l
                      WHERE l.draft_id = b.draft_id AND l.party_id IS NOT NULL AND l.account_no IN ('3421', '4411'))) AS ttc,
           CASE WHEN b.entry_id IS NOT NULL
                THEN (SELECT coalesce(sum(l.debit + l.credit), 0) FROM core.entry_line l
                       WHERE l.entry_id = b.entry_id AND left(l.account_no, 4) IN ('4455', '3455'))
                ELSE (SELECT coalesce(sum(l.debit + l.credit), 0) FROM core.draft_line l
                       WHERE l.draft_id = b.draft_id AND left(l.account_no, 4) IN ('4455', '3455')) END AS tva,
           (SELECT coalesce(sum(a.amount), 0) FROM inv.v_allocation_active a
             WHERE b.party_line_id IN (a.debit_line_id, a.credit_line_id)) AS matched,
           (SELECT coalesce(sum(cl.debit + cl.credit), 0)
              FROM inv.invoice c JOIN core.entry ce ON ce.draft_id = c.draft_id
              JOIN core.entry_line cl ON cl.entry_id = ce.id AND cl.party_id IS NOT NULL AND cl.account_no IN ('3421', '4411')
             WHERE c.credits_invoice_id = b.id AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = ce.id)) AS credited
      FROM b),
  s AS (
    SELECT t.*, CASE WHEN t.entry_id IS NOT NULL THEN t.ttc - t.matched END AS open_amount,
           CASE WHEN t.draft_status <> 'posted' THEN t.draft_status::text
                WHEN t.reversed OR (t.kind IN ('sale', 'purchase') AND t.credited >= t.ttc) THEN 'cancelled'
                WHEN t.ttc - t.matched = 0 THEN 'paid'
                WHEN t.kind IN ('sale', 'purchase') AND t.due_date < inv.today() THEN 'overdue'
                WHEN t.ttc - t.matched < t.ttc - t.credited THEN 'partly_paid'
                WHEN t.credited > 0 THEN 'credited'
                ELSE 'open' END AS status
      FROM t)
  SELECT s.id, s.kind, s.party_id, s.invoice_date, s.due_date, s.posting_date, s.supplier_number,
         s.credits_invoice_id, s.deductible, s.notes, s.draft_id, s.entry_id, s.party_line_id, s.number,
         s.ttc - s.tva AS ht, s.tva, s.ttc, s.credited, s.open_amount, s.status,
         CASE WHEN s.status = 'overdue' THEN inv.today() - s.due_date END AS days_late
    FROM s;

-- F4.58, F4.45, F4.35
CREATE VIEW inv.v_open_item AS
  SELECT l.id AS line_id, l.entry_id, e.entry_date, e.ref, e.journal_code, l.account_no, l.party_id,
         l.debit, l.credit, inv.matched(l.id) AS matched,
         l.debit + l.credit - inv.matched(l.id) AS open_amount,
         coalesce(i.due_date, e.entry_date + p.payment_terms_days) AS due_date, i.id AS invoice_id
    FROM core.entry_line l
    JOIN core.entry e ON e.id = l.entry_id
    JOIN core.party p ON p.id = l.party_id
    LEFT JOIN inv.invoice i ON i.draft_id = e.draft_id AND l.account_no IN ('3421', '4411')
   WHERE inv.is_collective(l.account_no) AND e.journal_code <> 'AN' AND e.reverses_entry_id IS NULL
     AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id);

-- ---------------------------------------------------------------- triggers

-- F4.16, G7.7, F4.3, F4.13, F4.22
CREATE FUNCTION inv.t_invoice_editable() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_id     uuid;
  v_i      inv.invoice;
  v_status core.draft_status;
  v_terms  int;
BEGIN
  IF TG_TABLE_NAME = 'invoice' THEN
    IF TG_OP = 'DELETE' THEN
      PERFORM inv.raise('SYNC-INV-01', 'This invoice can''t change once submitted');
    END IF;
    v_i := NEW;
  ELSE
    -- the invoice a row leaves, when it is not the one it goes to
    IF TG_OP = 'UPDATE' AND NEW.invoice_id IS DISTINCT FROM OLD.invoice_id
       AND NOT EXISTS (SELECT 1 FROM inv.invoice x JOIN core.draft_entry d ON d.id = x.draft_id
                        WHERE x.id = OLD.invoice_id AND d.status IN ('draft', 'rejected')) THEN
      PERFORM inv.raise('SYNC-INV-01', 'This invoice can''t change once submitted');
    END IF;
    v_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.invoice_id ELSE NEW.invoice_id END;
    SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = v_id;
  END IF;
  IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'invoice' THEN
    v_id := OLD.draft_id;
  ELSE
    v_id := v_i.draft_id;
  END IF;
  SELECT d.status INTO v_status FROM core.draft_entry d WHERE d.id = v_id;
  IF v_status IS NULL OR v_status NOT IN ('draft', 'rejected') THEN
    PERFORM inv.raise('SYNC-INV-01', 'This invoice can''t change once submitted');
  END IF;
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  IF TG_TABLE_NAME = 'invoice' THEN
    IF TG_OP = 'UPDATE' AND (NEW.kind, NEW.credits_invoice_id, NEW.draft_id) IS DISTINCT FROM (OLD.kind, OLD.credits_invoice_id, OLD.draft_id) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Kind, credited invoice and draft never change';
    END IF;
    -- F4.3
    SELECT CASE WHEN nullif(btrim(p.sector_decree_ref), '') IS NULL THEN 120 ELSE 180 END INTO v_terms
      FROM core.party p WHERE p.id = NEW.party_id;
    IF NEW.due_date < NEW.invoice_date OR NEW.due_date > NEW.invoice_date + v_terms THEN
      PERFORM inv.raise('SYNC-INV-16', format('Due date must be within %s days of the invoice date', v_terms));
    END IF;
  ELSIF TG_TABLE_NAME = 'invoice_item' THEN
    -- F4.22
    IF (v_i.kind IN ('sale_credit', 'purchase_credit')) <> (NEW.credits_line_no IS NOT NULL) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Only credit note items name a credited line';
    END IF;
  ELSIF v_i.kind NOT IN ('purchase', 'purchase_credit') THEN
    -- F4.13
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Printed TVA applies to purchases only';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_editable BEFORE INSERT OR UPDATE OR DELETE ON inv.invoice
  FOR EACH ROW EXECUTE FUNCTION inv.t_invoice_editable();
CREATE TRIGGER c_editable BEFORE INSERT OR UPDATE OR DELETE ON inv.invoice_item
  FOR EACH ROW EXECUTE FUNCTION inv.t_invoice_editable();
CREATE TRIGGER c_editable BEFORE INSERT OR UPDATE OR DELETE ON inv.tax_override
  FOR EACH ROW EXECUTE FUNCTION inv.t_invoice_editable();

-- F4.50, F4.51, F4.32, F4.35, F4.36
CREATE FUNCTION inv.t_allocation_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
DECLARE
  d   core.entry_line;
  c   core.entry_line;
  ed  core.entry;
  ec  core.entry;
  m   inv.allocation;
  rem numeric;
BEGIN
  -- F6.39 (once the tva plugin exists, C16.12: a match or unmatch waits for a return being stored)
  IF to_regclass('tva.lock') IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('tva'));
  END IF;
  IF NEW.kind = 'unmatch' THEN
    SELECT x.* INTO m FROM inv.allocation x WHERE x.id = NEW.unmatches_id;
    IF m.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such allocation';
    END IF;
    SELECT x.* INTO d FROM core.entry_line x WHERE x.id = m.debit_line_id;
    PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || d.party_id));
    IF m.kind <> 'match' OR EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = m.id) THEN
      PERFORM inv.raise('SYNC-INV-18', format('Allocation %s is not an active match', m.id));
    END IF;
    IF coalesce(btrim(NEW.reason), '') = '' THEN
      PERFORM inv.raise('SYNC-PER-04', 'A reason is required');
    END IF;
    NEW.debit_line_id := m.debit_line_id;
    NEW.credit_line_id := m.credit_line_id;
    NEW.amount := m.amount;
    NEW.reason := btrim(NEW.reason);
    NEW.on_date := core.today();
    RETURN NEW;
  END IF;

  SELECT x.* INTO d FROM core.entry_line x WHERE x.id = NEW.debit_line_id;
  SELECT x.* INTO c FROM core.entry_line x WHERE x.id = NEW.credit_line_id;
  IF d.id IS NULL OR c.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such line';
  END IF;
  -- F4.31
  IF d.party_id IS NULL OR d.party_id IS DISTINCT FROM c.party_id OR d.account_no <> c.account_no
     OR NOT inv.is_collective(d.account_no) OR d.debit <= 0 OR c.credit <= 0 THEN
    PERFORM inv.raise('SYNC-INV-08', 'Lines must belong to the same party and account');
  END IF;
  SELECT x.* INTO ed FROM core.entry x WHERE x.id = d.entry_id;
  SELECT x.* INTO ec FROM core.entry x WHERE x.id = c.entry_id;
  -- F4.35
  IF ed.journal_code = 'AN' OR ed.reverses_entry_id IS NOT NULL
     OR EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = ed.id) OR EXISTS (SELECT 1 FROM core.draft_entry x WHERE x.reverses_entry_id = ed.id AND x.status IN ('draft', 'submitted', 'rejected')) THEN
    PERFORM inv.raise('SYNC-INV-20', format('Line %s can''t be matched: opening entry, reversed entry or reversal', d.id));
  END IF;
  IF ec.journal_code = 'AN' OR ec.reverses_entry_id IS NOT NULL
     OR EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = ec.id) OR EXISTS (SELECT 1 FROM core.draft_entry x WHERE x.reverses_entry_id = ec.id AND x.status IN ('draft', 'submitted', 'rejected')) THEN
    PERFORM inv.raise('SYNC-INV-20', format('Line %s can''t be matched: opening entry, reversed entry or reversal', c.id));
  END IF;
  -- F4.32 (one party at a time, so two matches never both take the same remaining amount)
  PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || d.party_id));
  rem := least(inv.line_remaining(d.id), inv.line_remaining(c.id));
  IF NEW.amount > rem THEN
    PERFORM inv.raise('SYNC-INV-09', format('Amount is more than what remains to match (%s)', core.fmt_amount(greatest(rem, 0))));
  END IF;
  NEW.reason := nullif(btrim(NEW.reason), '');
  NEW.on_date := greatest(ed.entry_date, ec.entry_date);
  RETURN NEW;
END
$$;

CREATE TRIGGER c_insert BEFORE INSERT ON inv.allocation FOR EACH ROW EXECUTE FUNCTION inv.t_allocation_insert();

-- Matches line `planned` with the entry's own line on its account and party, on the other side.
CREATE FUNCTION inv.match_own_line(entry_id bigint, planned bigint, amount numeric, source text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
DECLARE
  t   core.entry_line;
  own bigint;
BEGIN
  SELECT x.* INTO t FROM core.entry_line x WHERE x.id = match_own_line.planned;
  SELECT l.id INTO own FROM core.entry_line l
   WHERE l.entry_id = match_own_line.entry_id AND l.account_no = t.account_no AND l.party_id = t.party_id
     AND ((t.debit > 0 AND l.credit > 0) OR (t.credit > 0 AND l.debit > 0))
   ORDER BY l.line_no LIMIT 1;
  IF t.id IS NULL OR own IS NULL THEN
    PERFORM inv.raise('SYNC-INV-08', 'Lines must belong to the same party and account');
  END IF;
  INSERT INTO inv.allocation (kind, debit_line_id, credit_line_id, amount, source, on_date)
  VALUES ('match', CASE WHEN t.debit > 0 THEN t.id ELSE own END, CASE WHEN t.debit > 0 THEN own ELSE t.id END,
          match_own_line.amount, match_own_line.source, '-infinity');
END
$$;

-- C16.5, F4.47, F4.48, F4.49, F4.66, F4.19, F4.21, F4.22 (stud 4, the reaction m_10_inv)
CREATE FUNCTION inv.t_reaction() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
DECLARE
  m      jsonb := NEW.meta -> 'inv';
  v_i    inv.invoice;
  v_y    core.fiscal_year;
  v_ser  text;
  v_no   int;
  v_own  bigint;
  v_tgt  bigint;
  v_rem  numeric;
  v_amt  numeric;
  v_pb   record;
  v_jk   text;
  v_a    jsonb;
  v_msg  text;
BEGIN
  IF m IS NULL OR jsonb_typeof(m) <> 'object' THEN
    RETURN NULL;
  END IF;

  IF m ? 'invoice_id' THEN
    SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = (m ->> 'invoice_id')::uuid AND x.draft_id = NEW.draft_id;
    IF v_i.id IS NULL THEN
      RAISE EXCEPTION 'meta.inv.invoice_id does not name the invoice of this draft';
    END IF;
    IF v_i.kind IN ('sale_credit', 'purchase_credit') THEN
      -- F4.22 (credit notes of one invoice are validated one at a time; the VTE or ACH entry counter already orders them,
      -- the lock keeps it so whatever journal they post in)
      PERFORM pg_advisory_xact_lock(hashtext('inv_credit:' || v_i.credits_invoice_id));
      v_msg := inv.credit_target_problem(v_i.credits_invoice_id, v_i.kind, v_i.id);
      IF v_msg IS NOT NULL THEN
        PERFORM inv.raise('SYNC-INV-15', v_msg);
      END IF;
      v_rem := inv.invoice_ttc(v_i.credits_invoice_id) - inv.credited(v_i.credits_invoice_id, v_i.id, true);
      IF inv.invoice_ttc(v_i.id) > v_rem THEN
        PERFORM inv.raise('SYNC-INV-03', format('Credit note exceeds what remains to credit (%s)', core.fmt_amount(greatest(v_rem, 0))));
      END IF;
      v_msg := inv.credit_line_problem(v_i.credits_invoice_id, inv.items_json(v_i.id), v_i.id, true);
      IF v_msg IS NOT NULL THEN
        PERFORM inv.raise('SYNC-INV-17', v_msg);
      END IF;
    END IF;
    IF v_i.kind = 'sale' THEN
      -- F4.17 (again at numbering: the company or the customer may have changed since the checks)
      SELECT x.code, x.message INTO v_pb FROM inv.sale_problems(v_i.party_id) x LIMIT 1;
      IF v_pb.code IS NOT NULL THEN
        PERFORM inv.raise(v_pb.code, v_pb.message);
      END IF;
    END IF;
    IF v_i.kind IN ('sale', 'sale_credit') THEN
      -- F4.19 (the fiscal year of the entry, which is the one of the posting date)
      v_ser := CASE v_i.kind WHEN 'sale' THEN 'FAC' ELSE 'AV' END;
      SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = NEW.fiscal_year_id;
      INSERT INTO inv.number_counter AS c (fiscal_year_id, series, last_number)
      VALUES (v_y.id, v_ser, 1)
      ON CONFLICT (fiscal_year_id, series) DO UPDATE SET last_number = c.last_number + 1
      RETURNING c.last_number INTO v_no;
      INSERT INTO inv.invoice_number (invoice_id, series, fiscal_year_id, number, entry_id, ref)
      VALUES (v_i.id, v_ser, v_y.id, v_no, NEW.id, v_ser || '-' || v_y.label || '-' || CASE WHEN v_no < 10000 THEN lpad(v_no::text, 4, '0') ELSE v_no::text END);
      -- F4.21
      INSERT INTO inv.invoice_snapshot (invoice_id, seller, customer)
      SELECT v_i.id,
             (SELECT jsonb_build_object('name', c.name, 'legal_form', c.legal_form, 'address', c.address, 'city', c.city,
                                        'ice', c.ice, 'if_number', c.if_number, 'rc_number', c.rc_number,
                                        'tp_number', c.tp_number, 'cnss_number', c.cnss_number, 'capital', c.capital,
                                        'phone', c.phone, 'email', c.email)
                FROM core.company c WHERE c.id = 1),
             jsonb_build_object('name', p.name, 'is_professional', p.is_professional, 'ice', p.ice,
                                'if_number', p.if_number, 'rc_number', p.rc_number, 'address', p.address, 'city', p.city)
        FROM core.party p WHERE p.id = v_i.party_id;
    END IF;
    IF v_i.kind IN ('sale_credit', 'purchase_credit') THEN
      -- F4.66
      v_tgt := inv.party_line(v_i.credits_invoice_id);
      SELECT l.id INTO v_own FROM core.entry_line l
       WHERE l.entry_id = NEW.id AND l.party_id IS NOT NULL AND l.account_no IN ('3421', '4411')
       ORDER BY l.line_no LIMIT 1;
      PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || v_i.party_id));
      v_amt := least(inv.line_remaining(v_own), inv.line_remaining(v_tgt));
      IF v_amt > 0 THEN
        PERFORM inv.match_own_line(NEW.id, v_tgt, v_amt, 'credit');
      END IF;
    END IF;
  END IF;

  IF m ? 'payment' THEN
    -- F4.48
    SELECT x.* INTO v_pb FROM inv.proof_problem(m -> 'payment' ->> 'method', m -> 'payment' ->> 'reference',
                                                (m -> 'payment' ->> 'offset_doc_id')::uuid, NEW.journal_code) x;
    IF v_pb.code IS NOT NULL THEN
      PERFORM inv.raise(v_pb.code, v_pb.message);
    END IF;
    INSERT INTO inv.payment (entry_id, method, reference, instrument_date, offset_doc_id)
    VALUES (NEW.id, m -> 'payment' ->> 'method', nullif(btrim(m -> 'payment' ->> 'reference'), ''),
            (m -> 'payment' ->> 'instrument_date')::date, (m -> 'payment' ->> 'offset_doc_id')::uuid);
  END IF;

  IF jsonb_typeof(m -> 'allocate') = 'array' THEN
    -- F4.49
    FOR v_a IN SELECT x FROM jsonb_array_elements(m -> 'allocate') x LOOP
      PERFORM inv.match_own_line(NEW.id, (v_a ->> 'line_id')::bigint, (v_a ->> 'amount')::numeric, 'payment');
    END LOOP;
  END IF;
  RETURN NULL;
END
$$;

-- ---------------------------------------------------------------- draft checks (stud 6)

-- Problems of an invoice draft: severity, code (null for a warning), message.
-- F4.52, F4.12, F4.17, F4.20, F4.22, F4.5
CREATE FUNCTION inv.invoice_problems(invoice_id uuid, check_mode text DEFAULT 'submit')
  RETURNS TABLE (severity text, code text, message text)
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_i     inv.invoice;
  v_d     core.draft_entry;
  v_tj    text;
  v_rem   numeric;
  v_last  date;
  v_fy    int;
  v_diff  boolean;
  v_msg   text;
BEGIN
  SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = invoice_problems.invoice_id;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = v_i.draft_id;
  SELECT t.journal_code INTO v_tj FROM core.template t
   WHERE t.code = inv.template_of(v_i.kind) AND t.version = v_d.template_version;
  -- F4.12
  IF v_d.template_code IS DISTINCT FROM inv.template_of(v_i.kind) OR v_d.journal_code IS DISTINCT FROM v_tj
     OR v_d.entry_date <> v_i.posting_date THEN
    v_diff := true;
  ELSE
    SELECT EXISTS (
             (SELECT l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit FROM core.draft_line l WHERE l.draft_id = v_d.id
              EXCEPT
              SELECT e.line_no, e.account_no, e.party_id, e.label, e.tax_code, e.debit, e.credit
                FROM core.engine_lines(v_d.template_code, v_d.template_version, inv.engine_params(v_i.id)) e)
             UNION ALL
             (SELECT e.line_no, e.account_no, e.party_id, e.label, e.tax_code, e.debit, e.credit
                FROM core.engine_lines(v_d.template_code, v_d.template_version, inv.engine_params(v_i.id)) e
              EXCEPT
              SELECT l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit FROM core.draft_line l WHERE l.draft_id = v_d.id))
      INTO v_diff;
  END IF;
  IF v_diff THEN
    severity := 'block'; code := 'SYNC-INV-05'; message := 'Lines were edited by hand; regenerate them from the invoice';
    RETURN NEXT;
  END IF;
  -- F4.6 (a code deactivated since the invoice was written; a credit note keeps its invoice's, F4.22)
  IF v_i.credits_invoice_id IS NULL THEN
    SELECT format('Item %s: TVA code %s is not active', it.line_no, it.tva_code) INTO v_msg
      FROM inv.invoice_item it JOIN core.tva_code c ON c.code = it.tva_code
     WHERE it.invoice_id = v_i.id AND NOT c.active ORDER BY it.line_no LIMIT 1;
    IF v_msg IS NOT NULL THEN
      severity := 'block'; code := 'SYNC-INV-17'; message := v_msg;
      RETURN NEXT;
    END IF;
  END IF;
  -- F4.22
  IF v_i.credits_invoice_id IS NOT NULL THEN
    v_msg := inv.credit_target_problem(v_i.credits_invoice_id, v_i.kind, v_i.id);
    IF v_msg IS NOT NULL THEN
      severity := 'block'; code := 'SYNC-INV-15'; message := v_msg;
      RETURN NEXT;
    ELSIF invoice_problems.check_mode = 'submit' THEN
      -- One credit note of an invoice submitted at a time, so a submitted one holds its amount;
      -- at validation the reaction checks it against the posted ones, under the same lock.
      PERFORM pg_advisory_xact_lock(hashtext('inv_credit:' || v_i.credits_invoice_id));
      v_rem := inv.credit_remaining(v_i.credits_invoice_id, v_i.id);
      IF inv.invoice_ttc(v_i.id) > v_rem THEN
        severity := 'block'; code := 'SYNC-INV-03';
        message := format('Credit note exceeds what remains to credit (%s)', core.fmt_amount(greatest(v_rem, 0)));
        RETURN NEXT;
      END IF;
      v_msg := inv.credit_line_problem(v_i.credits_invoice_id, inv.items_json(v_i.id), v_i.id, false);
      IF v_msg IS NOT NULL THEN
        severity := 'block'; code := 'SYNC-INV-17'; message := v_msg;
        RETURN NEXT;
      END IF;
    END IF;
  END IF;
  IF v_i.kind = 'sale' THEN
    -- F4.17
    RETURN QUERY SELECT 'block', x.code, x.message FROM inv.sale_problems(v_i.party_id) x;
  END IF;
  -- F4.5
  IF v_i.supplier_number IS NOT NULL AND inv.supplier_number_taken(v_i.party_id, v_i.supplier_number, v_i.id) THEN
    severity := 'block'; code := 'SYNC-INV-02';
    message := format('Supplier number %s already booked for this supplier', v_i.supplier_number);
    RETURN NEXT;
  END IF;
  -- F4.20
  IF v_i.kind IN ('sale', 'sale_credit') THEN
    SELECT p.fiscal_year_id INTO v_fy FROM core.period p WHERE v_i.posting_date BETWEEN p.starts_on AND p.ends_on;
    -- the date of the last one numbered, not the latest date
    SELECT o.invoice_date INTO v_last FROM inv.invoice_number n JOIN inv.invoice o ON o.id = n.invoice_id
     WHERE n.series = CASE v_i.kind WHEN 'sale' THEN 'FAC' ELSE 'AV' END AND n.fiscal_year_id = v_fy
     ORDER BY n.number DESC LIMIT 1;
    IF v_last > v_i.invoice_date THEN
      severity := 'warn'; code := NULL;
      message := format('inv_date_order: dated %s, before the last numbered one (%s)',
                        core.fmt_date(v_i.invoice_date), core.fmt_date(v_last));
      RETURN NEXT;
    END IF;
  END IF;
END
$$;

-- F4.67 (listed in mode submit; raised with its own code in modes approve and reverse)
CREATE FUNCTION inv.emit(check_mode text, sev text, code text, msg text)
  RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
BEGIN
  IF check_mode IN ('approve', 'reverse') THEN
    IF sev = 'block' THEN
      PERFORM inv.raise(code, msg);
    END IF;
    RETURN;
  END IF;
  RETURN QUERY SELECT sev, msg || CASE WHEN code IS NOT NULL THEN ' (' || code || ')' ELSE '' END;
END
$$;

-- F4.52
CREATE FUNCTION inv.check_consistency(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_id uuid;
BEGIN
  PERFORM core.me();
  IF check_consistency.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT i.id INTO v_id FROM inv.invoice i WHERE i.draft_id = check_consistency.draft_id;
  IF v_id IS NULL THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT x.severity, x.message
    FROM inv.invoice_problems(v_id, check_consistency.mode) p, inv.emit(check_consistency.mode, p.severity, p.code, p.message) x;
END
$$;

-- F4.53
CREATE FUNCTION inv.check_payment_evidence(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d  core.draft_entry;
  v_p  jsonb;
  v_pb record;
BEGIN
  PERFORM core.me();
  IF check_payment_evidence.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_payment_evidence.draft_id;
  v_p := v_d.meta -> 'inv' -> 'payment';
  IF v_p IS NULL THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_pb FROM inv.proof_problem(v_p ->> 'method', v_p ->> 'reference', (v_p ->> 'offset_doc_id')::uuid, v_d.journal_code) x;
  IF v_pb.code IS NOT NULL THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit(check_payment_evidence.mode, 'block', v_pb.code, v_pb.message) x;
  END IF;
  -- F4.37 (an advance line keeps its TVA code, F6.14)
  IF v_d.template_code = 'CUST_ADVANCE'
     AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND left(l.account_no, 4) = '4421' AND l.tax_code IS NULL) THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit(check_payment_evidence.mode, 'block', 'SYNC-INV-22', 'An advance needs its TVA code') x;
  END IF;
END
$$;

-- F4.54, F4.39 (limits from tva.cash_limit, once the tva plugin exists, C16.12)
CREATE FUNCTION inv.check_cash_limit(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d     core.draft_entry;
  v_j     core.journal;
  v_party uuid;
  v_amt   numeric;
  v_day   numeric;
  v_month numeric;
  v_lim   record;
BEGIN
  PERFORM core.me();
  IF check_cash_limit.mode <> 'submit' OR to_regclass('tva.cash_limit') IS NULL THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_cash_limit.draft_id;
  SELECT x.* INTO v_j FROM core.journal x WHERE x.code = v_d.journal_code;
  IF v_j.kind IS DISTINCT FROM 'cash' THEN
    RETURN;
  END IF;
  -- as F6.17: the supplier of its 4411 or 4481 line, else of its cash line (or a sub-account of it); the cash it pays that supplier
  SELECT l.party_id INTO v_party FROM core.draft_line l
   WHERE l.draft_id = v_d.id AND l.party_id IS NOT NULL
     AND (left(l.account_no, 4) IN ('4411', '4481') OR (l.account_no LIKE v_j.account_no || '%' AND l.credit > 0))
   ORDER BY l.line_no LIMIT 1;
  SELECT CASE WHEN bool_or(left(l.account_no, 4) IN ('4411', '4481'))
              THEN coalesce(sum(l.debit) FILTER (WHERE left(l.account_no, 4) IN ('4411', '4481') AND l.party_id = v_party), 0)
              ELSE coalesce(sum(l.credit) FILTER (WHERE l.account_no LIKE v_j.account_no || '%' AND l.party_id = v_party), 0) END
    INTO v_amt FROM core.draft_line l WHERE l.draft_id = v_d.id;
  IF v_party IS NULL OR v_amt = 0 THEN
    RETURN;
  END IF;
  EXECUTE 'SELECT x.per_day, x.per_month FROM tva.cash_limit x WHERE x.valid_from <= $1 ORDER BY x.valid_from DESC LIMIT 1'
    INTO v_lim USING v_d.entry_date;
  IF v_lim IS NULL THEN
    RETURN;
  END IF;
  -- F4.29 (every entry of a cash journal paying this supplier, with or without its inv.payment row)
  SELECT coalesce(sum(x.paid) FILTER (WHERE x.entry_date = v_d.entry_date), 0),
         coalesce(sum(x.paid) FILTER (WHERE date_trunc('month', x.entry_date) = date_trunc('month', v_d.entry_date)), 0)
    INTO v_day, v_month
    FROM (SELECT e.entry_date,
                 (SELECT CASE WHEN bool_or(left(l.account_no, 4) IN ('4411', '4481'))
                              THEN coalesce(sum(l.debit) FILTER (WHERE left(l.account_no, 4) IN ('4411', '4481') AND l.party_id = v_party), 0)
                              ELSE coalesce(sum(l.credit) FILTER (WHERE l.account_no LIKE j.account_no || '%' AND l.party_id = v_party), 0) END
                    FROM core.entry_line l WHERE l.entry_id = e.id) AS paid
            FROM core.entry e JOIN core.journal j ON j.code = e.journal_code AND j.kind = 'cash'
           WHERE date_trunc('month', e.entry_date) = date_trunc('month', v_d.entry_date)
             AND e.reverses_entry_id IS NULL AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)) x;
  IF v_day + v_amt > v_lim.per_day OR v_month + v_amt > v_lim.per_month THEN
    severity := 'warn';
    message := format('inv_cash_limit: cash to this supplier reaches %s this day and %s this month, above the limits %s and %s; TVA above the limit will not be deductible',
                      core.fmt_amount(v_day + v_amt), core.fmt_amount(v_month + v_amt),
                      core.fmt_amount(v_lim.per_day), core.fmt_amount(v_lim.per_month));
    RETURN NEXT;
  END IF;
END
$$;

-- F4.55, F4.23, F4.67
CREATE FUNCTION inv.check_reverse(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_target bigint;
  v_alloc  bigint;
BEGIN
  PERFORM core.me();
  IF check_reverse.mode NOT IN ('reverse', 'approve') THEN
    RETURN;
  END IF;
  -- F4.55 (in mode approve, again for a reversal draft: a match may have come after the request)
  SELECT d.reverses_entry_id INTO v_target FROM core.draft_entry d WHERE d.id = check_reverse.draft_id;
  IF v_target IS NULL THEN
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM core.entry e JOIN inv.invoice i ON i.draft_id = e.draft_id
              WHERE e.id = v_target AND i.kind IN ('sale', 'sale_credit')) THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit('reverse', 'block', 'SYNC-INV-04',
      'An issued invoice is cancelled by a credit note, not a reversal') x;
  END IF;
  SELECT a.id INTO v_alloc FROM inv.v_allocation_active a JOIN core.entry_line l ON l.id IN (a.debit_line_id, a.credit_line_id)
   WHERE l.entry_id = v_target ORDER BY a.id LIMIT 1;
  IF v_alloc IS NOT NULL THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit('reverse', 'block', 'SYNC-INV-10',
      format('Line is matched (allocation %s); unmatch it first', v_alloc)) x;
  END IF;
END
$$;

-- ---------------------------------------------------------------- invoices (maker)

-- F4.5 (a live or posted invoice of the supplier, not cancelled (F4.41), already holds the number)
CREATE FUNCTION inv.supplier_number_taken(party_id uuid, supplier_number text, except_id uuid) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN EXISTS (
    SELECT 1 FROM inv.invoice o JOIN core.draft_entry od ON od.id = o.draft_id
     WHERE o.party_id = supplier_number_taken.party_id AND o.id IS DISTINCT FROM except_id
       AND o.kind IN ('purchase', 'purchase_credit')
       AND lower(btrim(o.supplier_number)) = lower(btrim(supplier_number_taken.supplier_number))
       AND od.status <> 'discarded' AND NOT inv.is_cancelled(o.id));

-- The checked content of an invoice from the caller's JSON: header with its defaults, items with their HT.
-- `credits` = the credited invoice of a credit note; `self` = the invoice being changed, if any.
CREATE FUNCTION inv.invoice_content(kind text, invoice jsonb, credits uuid, self uuid) RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p       jsonb := coalesce(invoice_content.invoice, '{}'::jsonb);
  v_party core.party;
  v_c     inv.invoice;
  v_date  date;
  v_due   date;
  v_max   int;
  v_items jsonb := '[]'::jsonb;
  v_it    jsonb;
  v_n     int;
  v_src   inv.invoice_item;
  v_q     numeric;
  v_pr    numeric;
  v_dc    numeric;
  v_msg   text;
  v_sum   numeric := 0;
  v_sn    text := nullif(btrim(p ->> 'supplier_number'), '');
BEGIN
  IF invoice_content.credits IS NOT NULL THEN
    SELECT x.* INTO v_c FROM inv.invoice x WHERE x.id = invoice_content.credits;
  END IF;
  SELECT x.* INTO v_party FROM core.party x WHERE x.id = coalesce(v_c.party_id, (p ->> 'party_id')::uuid);
  IF v_party.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  IF v_party.kind <> 'both' AND v_party.kind <> (CASE WHEN invoice_content.kind LIKE 'sale%' THEN 'customer' ELSE 'supplier' END) THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
      MESSAGE = format('%s is not a %s', v_party.name, CASE WHEN invoice_content.kind LIKE 'sale%' THEN 'customer' ELSE 'supplier' END);
  END IF;
  IF invoice_content.kind LIKE 'purchase%' AND v_sn IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The supplier number is required';
  END IF;
  v_date := coalesce((p ->> 'invoice_date')::date, core.today());
  -- F4.3
  v_due := coalesce((p ->> 'due_date')::date, v_date + v_party.payment_terms_days);
  v_max := CASE WHEN nullif(btrim(v_party.sector_decree_ref), '') IS NULL THEN 120 ELSE 180 END;
  IF v_due < v_date OR v_due > v_date + v_max THEN
    PERFORM inv.raise('SYNC-INV-16', format('Due date must be within %s days of the invoice date', v_max));
  END IF;

  IF invoice_content.credits IS NULL THEN
    IF jsonb_typeof(p -> 'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p -> 'items') = 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'items are required';
    END IF;
    FOR v_it, v_n IN SELECT x.e, x.o FROM jsonb_array_elements(p -> 'items') WITH ORDINALITY x(e, o) LOOP
      -- F4.6
      v_msg := inv.item_problem(v_it, invoice_content.kind);
      IF v_msg IS NOT NULL THEN
        PERFORM inv.raise('SYNC-INV-17', format('Item %s: %s', v_n, v_msg));
      END IF;
      v_items := v_items || jsonb_build_array(jsonb_build_object(
        'line_no', v_n, 'description', btrim(v_it ->> 'description'), 'quantity', (v_it ->> 'quantity')::numeric,
        'unit_price', (v_it ->> 'unit_price')::numeric, 'discount_pct', coalesce((v_it ->> 'discount_pct')::numeric, 0),
        'tva_code', v_it ->> 'tva_code', 'account_no', v_it ->> 'account_no'));
    END LOOP;
  ELSE
    -- F4.22 (items name a line of the credited invoice; every line in full when none is given)
    IF jsonb_typeof(p -> 'items') = 'array' AND jsonb_array_length(p -> 'items') > 0 THEN
      FOR v_it, v_n IN SELECT x.e, x.o FROM jsonb_array_elements(p -> 'items') WITH ORDINALITY x(e, o) LOOP
        SELECT x.* INTO v_src FROM inv.invoice_item x
         WHERE x.invoice_id = invoice_content.credits AND x.line_no = (v_it ->> 'line_no')::smallint;
        IF v_src.line_no IS NULL THEN
          PERFORM inv.raise('SYNC-INV-17', format('Item %s: line %s is not on the credited invoice', v_n, coalesce(v_it ->> 'line_no', '—')));
        END IF;
        v_q := coalesce((v_it ->> 'quantity')::numeric, v_src.quantity);
        v_pr := coalesce((v_it ->> 'unit_price')::numeric, v_src.unit_price);
        IF v_q <= 0 OR v_q <> round(v_q, 3) OR v_q > v_src.quantity THEN
          PERFORM inv.raise('SYNC-INV-17', format('Item %s: quantity must be above 0 and at most %s', v_n, v_src.quantity));
        END IF;
        IF v_pr < 0 OR v_pr <> round(v_pr, 2) OR v_pr > v_src.unit_price THEN
          PERFORM inv.raise('SYNC-INV-17', format('Item %s: unit price must be at most %s', v_n, core.fmt_amount(v_src.unit_price)));
        END IF;
        v_items := v_items || jsonb_build_array(jsonb_build_object(
          'line_no', v_n, 'description', v_src.description, 'quantity', v_q, 'unit_price', v_pr,
          'discount_pct', v_src.discount_pct, 'tva_code', v_src.tva_code, 'account_no', v_src.account_no,
          'credits_line_no', v_src.line_no));
      END LOOP;
    ELSE
      SELECT jsonb_agg(jsonb_build_object('line_no', x.line_no, 'description', x.description, 'quantity', x.quantity,
               'unit_price', x.unit_price, 'discount_pct', x.discount_pct, 'tva_code', x.tva_code,
               'account_no', x.account_no, 'credits_line_no', x.line_no) ORDER BY x.line_no)
        INTO v_items FROM inv.invoice_item x WHERE x.invoice_id = invoice_content.credits;
    END IF;
  END IF;

  -- F4.7, F4.8
  SELECT coalesce(jsonb_agg(i || jsonb_build_object('ht', round((i ->> 'quantity')::numeric * (i ->> 'unit_price')::numeric
                              * (1 - (i ->> 'discount_pct')::numeric / 100), 2))), '[]'::jsonb)
    INTO v_items FROM jsonb_array_elements(v_items) i;
  SELECT coalesce(sum((i ->> 'ht')::numeric), 0) INTO v_sum FROM jsonb_array_elements(v_items) i;
  IF v_sum <= 0 THEN
    PERFORM inv.raise('SYNC-INV-11', 'Invoice total must be above 0');
  END IF;


  -- F4.5 (one party at a time)
  IF v_sn IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || v_party.id));
    IF inv.supplier_number_taken(v_party.id, v_sn, invoice_content.self) THEN
      PERFORM inv.raise('SYNC-INV-02', format('Supplier number %s already booked for this supplier', v_sn));
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'party_id', v_party.id, 'invoice_date', v_date, 'due_date', v_due,
    -- F4.4
    'posting_date', coalesce((p ->> 'posting_date')::date, inv.posting_default(v_date)),
    'supplier_number', CASE WHEN invoice_content.kind LIKE 'purchase%' THEN v_sn END,
    -- F4.15, F6.24 (a credit note deducts back only what its purchase deducted: the purchase's tax lines decide)
    'deductible', CASE WHEN invoice_content.kind NOT LIKE 'purchase%' THEN true
                       WHEN v_c.id IS NOT NULL THEN EXISTS (SELECT 1 FROM core.entry_line l
                                                             WHERE l.entry_id = inv.invoice_entry(v_c.id) AND left(l.account_no, 4) = '3455')
                       ELSE coalesce((p ->> 'deductible')::boolean, true) END,
    'notes', nullif(btrim(p ->> 'notes'), ''),
    'document_id', p ->> 'document_id',
    'items', v_items,
    'tax_override', CASE WHEN jsonb_typeof(p -> 'tax_override') = 'object' THEN p -> 'tax_override' ELSE '{}'::jsonb END);
END
$$;

-- F4.11 (the engine parameters of normalized content (same result as inv.engine_params on the rows it gives))
CREATE FUNCTION inv.params_of(kind text, n jsonb, credits uuid) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN jsonb_build_object(
    'date', n ->> 'posting_date',
    'document_date', coalesce((SELECT c.invoice_date FROM inv.invoice c WHERE c.id = credits)::text, n ->> 'invoice_date'),
    'party_id', n ->> 'party_id',
    'deductible', (n ->> 'deductible')::boolean,
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object('ht', (i ->> 'ht')::numeric, 'tva_code', i ->> 'tva_code',
                         'accounts', jsonb_build_object(CASE WHEN kind LIKE 'sale%' THEN 'revenue' ELSE 'expense' END, i ->> 'account_no'))
                         ORDER BY (i ->> 'line_no')::int)
                         FROM jsonb_array_elements(n -> 'items') i WHERE (i ->> 'ht')::numeric > 0), '[]'::jsonb),
    'tax_override', n -> 'tax_override');

-- The rows of invoice `id` from normalized content (inserted, or replaced while its draft is editable).
CREATE FUNCTION inv.write_rows(id uuid, kind text, n jsonb, draft_id uuid, credits uuid) RETURNS void
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  IF EXISTS (SELECT 1 FROM inv.invoice x WHERE x.id = write_rows.id) THEN
    DELETE FROM inv.invoice_item x WHERE x.invoice_id = write_rows.id;
    DELETE FROM inv.tax_override x WHERE x.invoice_id = write_rows.id;
    UPDATE inv.invoice x
       SET party_id = (n ->> 'party_id')::uuid, invoice_date = (n ->> 'invoice_date')::date, due_date = (n ->> 'due_date')::date,
           posting_date = (n ->> 'posting_date')::date, supplier_number = n ->> 'supplier_number',
           deductible = (n ->> 'deductible')::boolean, notes = n ->> 'notes'
     WHERE x.id = write_rows.id;
  ELSE
    INSERT INTO inv.invoice (id, kind, party_id, invoice_date, due_date, posting_date, supplier_number,
                             credits_invoice_id, deductible, notes, draft_id)
    VALUES (write_rows.id, write_rows.kind, (n ->> 'party_id')::uuid, (n ->> 'invoice_date')::date, (n ->> 'due_date')::date,
            (n ->> 'posting_date')::date, n ->> 'supplier_number', write_rows.credits, (n ->> 'deductible')::boolean,
            n ->> 'notes', write_rows.draft_id);
  END IF;
  INSERT INTO inv.invoice_item (invoice_id, line_no, description, quantity, unit_price, discount_pct, tva_code, account_no, credits_line_no)
  SELECT write_rows.id, (i ->> 'line_no')::smallint, i ->> 'description', (i ->> 'quantity')::numeric, (i ->> 'unit_price')::numeric,
         (i ->> 'discount_pct')::numeric, i ->> 'tva_code', i ->> 'account_no', (i ->> 'credits_line_no')::smallint
    FROM jsonb_array_elements(n -> 'items') i;
  -- F4.13
  INSERT INTO inv.tax_override (invoice_id, tva_code, amount)
  SELECT write_rows.id, o.key, (o.value #>> '{}')::numeric FROM jsonb_each(n -> 'tax_override') o;
END
$$;

CREATE FUNCTION inv.draft_label(kind text, party_id uuid) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT CASE kind WHEN 'sale' THEN 'Sale' WHEN 'sale_credit' THEN 'Credit note'
                           WHEN 'purchase' THEN 'Purchase' ELSE 'Supplier credit note' END || ' ' || p.name
            FROM core.party p WHERE p.id = party_id);

-- A new invoice: its draft from the engine (C16.3, made as the caller), its rows, its meta (C16.4).
CREATE FUNCTION inv.new_invoice(kind text, invoice jsonb, credits uuid) RETURNS uuid
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_id  uuid := gen_random_uuid();
  v_n   jsonb;
  v_d   uuid;
BEGIN
  v_n := inv.invoice_content(new_invoice.kind, new_invoice.invoice, new_invoice.credits, NULL);
  PERFORM set_config('sync.audited', 'on', true);
  -- F4.11
  v_d := core.draft_from_template(inv.template_of(new_invoice.kind), inv.params_of(new_invoice.kind, v_n, new_invoice.credits) || jsonb_build_object(
           'label', inv.draft_label(new_invoice.kind, (v_n ->> 'party_id')::uuid),
           'piece_ref', coalesce(v_n ->> 'supplier_number', 'INV-' || upper(left(v_id::text, 8))),
           'document_id', v_n ->> 'document_id'));
  PERFORM inv.write_rows(v_id, new_invoice.kind, v_n, v_d, new_invoice.credits);
  PERFORM core.draft_set_meta(v_d, jsonb_build_object('invoice_id', v_id));
  PERFORM core.audit('plugin', 'invoice_create', 'invoice', v_id::text, NULL, inv.invoice_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- F4.59
CREATE FUNCTION inv.invoice_create(invoice jsonb) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('accountant');
  IF coalesce(invoice_create.invoice ->> 'kind', '') NOT IN ('sale', 'purchase') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
      MESSAGE = 'kind must be sale or purchase; credit notes come from inv.credit_note_create';
  END IF;
  RETURN inv.new_invoice(invoice_create.invoice ->> 'kind', invoice_create.invoice, NULL);
END
$$;

-- F4.61, F4.22
CREATE FUNCTION inv.credit_note_create(invoice_id uuid, note jsonb) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_t   inv.invoice;
  v_k   text;
  v_msg text;
  v_id  uuid;
  v_rem numeric;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_t FROM inv.invoice x WHERE x.id = credit_note_create.invoice_id;
  IF v_t.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
  END IF;
  v_k := CASE WHEN v_t.kind LIKE 'sale%' THEN 'sale_credit' ELSE 'purchase_credit' END;
  PERFORM pg_advisory_xact_lock(hashtext('inv_credit:' || v_t.id));
  v_msg := inv.credit_target_problem(v_t.id, v_k, NULL);
  IF v_msg IS NOT NULL THEN
    PERFORM inv.raise('SYNC-INV-15', v_msg);
  END IF;
  v_id := inv.new_invoice(v_k, coalesce(credit_note_create.note, '{}'::jsonb) - 'party_id', v_t.id);
  v_rem := inv.credit_remaining(v_t.id, v_id);
  IF inv.invoice_ttc(v_id) > v_rem THEN
    PERFORM inv.raise('SYNC-INV-03', format('Credit note exceeds what remains to credit (%s)', core.fmt_amount(greatest(v_rem, 0))));
  END IF;
  v_msg := inv.credit_line_problem(v_t.id, inv.items_json(v_id), v_id, false);
  IF v_msg IS NOT NULL THEN
    PERFORM inv.raise('SYNC-INV-17', v_msg);
  END IF;
  RETURN v_id;
END
$$;

-- F4.60, F4.16
CREATE FUNCTION inv.invoice_update(id uuid, draft_version int, invoice jsonb) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  v_me     uuid;
  v_i      inv.invoice;
  v_d      core.draft_entry;
  v_n      jsonb;
  v_before jsonb;
  v_ver    int;
  v_rem    numeric;
  v_msg    text;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = invoice_update.id FOR UPDATE;
  IF v_i.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = v_i.draft_id;
  IF v_d.created_by <> v_me THEN
    PERFORM inv.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    PERFORM inv.raise('SYNC-INV-01', 'This invoice can''t change once submitted');
  END IF;
  v_n := inv.invoice_content(v_i.kind, coalesce(invoice_update.invoice, '{}'::jsonb)
                                 - CASE WHEN v_i.credits_invoice_id IS NULL THEN '' ELSE 'party_id' END,
                       v_i.credits_invoice_id, v_i.id);
  v_before := inv.invoice_json(v_i.id);
  PERFORM set_config('sync.audited', 'on', true);
  PERFORM inv.write_rows(v_i.id, v_i.kind, v_n, v_i.draft_id, v_i.credits_invoice_id);
  -- F4.11
  v_ver := core.draft_regenerate(v_i.draft_id, invoice_update.draft_version,
             inv.params_of(v_i.kind, v_n, v_i.credits_invoice_id) || jsonb_build_object(
               'journal', (SELECT t.journal_code FROM core.template t
                            WHERE t.code = inv.template_of(v_i.kind) AND t.version = v_d.template_version),
               'label', inv.draft_label(v_i.kind, (v_n ->> 'party_id')::uuid),
               'piece_ref', coalesce(v_n ->> 'supplier_number', v_d.piece_ref),
               'document_id', coalesce(v_n ->> 'document_id', v_d.document_id::text)));
  IF v_i.credits_invoice_id IS NOT NULL THEN
    v_rem := inv.credit_remaining(v_i.credits_invoice_id, v_i.id);
    IF inv.invoice_ttc(v_i.id) > v_rem THEN
      PERFORM inv.raise('SYNC-INV-03', format('Credit note exceeds what remains to credit (%s)', core.fmt_amount(greatest(v_rem, 0))));
    END IF;
    v_msg := inv.credit_line_problem(v_i.credits_invoice_id, inv.items_json(v_i.id), v_i.id, false);
    IF v_msg IS NOT NULL THEN
      PERFORM inv.raise('SYNC-INV-17', v_msg);
    END IF;
  END IF;
  PERFORM core.audit('plugin', 'invoice_update', 'invoice', v_i.id::text, v_before, inv.invoice_json(v_i.id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_ver;
END
$$;

-- ---------------------------------------------------------------- payments

-- A payment or advance draft from a template, with its meta; as the caller.
CREATE FUNCTION inv.payment_like(template text, params jsonb, meta jsonb) RETURNS uuid
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_d   uuid;
BEGIN
  PERFORM set_config('sync.audited', 'on', true);
  v_d := core.draft_from_template(payment_like.template, payment_like.params);
  PERFORM core.draft_set_meta(v_d, payment_like.meta);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_d;
END
$$;

-- The template for a side and journal: bank or cash; null journal → by method.
CREATE FUNCTION inv.pay_template(side text, journal text, method text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN side || CASE WHEN coalesce((SELECT j.kind FROM core.journal j WHERE j.code = journal),
                                    CASE WHEN method = 'cash' THEN 'cash' ELSE 'bank' END) = 'cash' THEN '_PAY_CASH' ELSE '_PAY' END;

-- F4.62, F4.25, F4.40
CREATE FUNCTION inv.payment_draft(party_id uuid, allocate jsonb, method text, reference text DEFAULT NULL,
                                  instrument_date date DEFAULT NULL, offset_doc_id uuid DEFAULT NULL,
                                  date date DEFAULT NULL, journal text DEFAULT NULL, amount numeric DEFAULT NULL)
  RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_a     jsonb;
  v_i     record;
  v_amt   numeric;
  v_total numeric := 0;
  v_side  text;
  v_plan  jsonb := '[]'::jsonb;
  v_date  date := coalesce(payment_draft.date, core.today());
  v_party core.party;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_party FROM core.party x WHERE x.id = payment_draft.party_id;
  IF v_party.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  IF jsonb_typeof(payment_draft.allocate) IS DISTINCT FROM 'array' OR jsonb_array_length(payment_draft.allocate) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'allocate needs at least one invoice';
  END IF;
  FOR v_a IN SELECT x FROM jsonb_array_elements(payment_draft.allocate) x LOOP
    SELECT v.* INTO v_i FROM inv.v_invoice v WHERE v.id = (v_a ->> 'invoice_id')::uuid;
    IF v_i.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
    END IF;
    IF v_i.party_id <> v_party.id THEN
      PERFORM inv.raise('SYNC-INV-08', 'Lines must belong to the same party and account');
    END IF;
    IF v_i.kind NOT IN ('sale', 'purchase') OR v_side <> v_i.kind THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'A payment settles sales or purchases of one side';
    END IF;
    v_side := v_i.kind;
    v_amt := coalesce((v_a ->> 'amount')::numeric, v_i.open_amount);
    -- F4.32
    IF v_i.entry_id IS NULL OR v_i.open_amount <= 0 OR v_amt > v_i.open_amount THEN
      PERFORM inv.raise('SYNC-INV-09', format('Amount is more than what remains to match (%s)', core.fmt_amount(coalesce(v_i.open_amount, 0))));
    END IF;
    IF v_amt <= 0 OR v_amt <> round(v_amt, 2) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Each allocation is an amount above 0';
    END IF;
    v_total := v_total + v_amt;
    v_plan := v_plan || jsonb_build_array(jsonb_build_object('line_id', v_i.party_line_id, 'amount', v_amt));
  END LOOP;
  -- F4.28
  IF payment_draft.method = 'compensation' THEN
    PERFORM inv.raise('SYNC-INV-14', format('Method compensation doesn''t fit journal %s', coalesce(payment_draft.journal,
      (SELECT t.journal_code FROM core.template t WHERE t.code = inv.pay_template(CASE v_side WHEN 'sale' THEN 'CUST' ELSE 'SUPP' END, NULL, 'compensation')
        ORDER BY t.version DESC LIMIT 1))));
  END IF;
  -- F4.25
  IF payment_draft.amount IS NOT NULL AND payment_draft.amount < v_total THEN
    PERFORM inv.raise('SYNC-INV-19', format('Allocations exceed the payment amount (%s)', core.fmt_amount(v_total)));
  END IF;
  RETURN inv.payment_like(
    inv.pay_template(CASE v_side WHEN 'sale' THEN 'CUST' ELSE 'SUPP' END, payment_draft.journal, payment_draft.method),
    jsonb_strip_nulls(jsonb_build_object('date', v_date, 'journal', payment_draft.journal, 'party_id', v_party.id,
      'amount', coalesce(payment_draft.amount, v_total), 'label', 'Payment ' || v_party.name,
      'piece_ref', coalesce(nullif(btrim(payment_draft.reference), ''), 'PAY-' || to_char(v_date, 'YYYYMMDD')))),
    jsonb_build_object('payment', jsonb_strip_nulls(jsonb_build_object('method', payment_draft.method,
                         'reference', nullif(btrim(payment_draft.reference), ''),
                         'instrument_date', payment_draft.instrument_date, 'offset_doc_id', payment_draft.offset_doc_id)),
                       'allocate', v_plan));
END
$$;

-- F4.68, F4.37
CREATE FUNCTION inv.advance_draft(party_id uuid, amount numeric, tva_code text, method text, reference text DEFAULT NULL,
                                  instrument_date date DEFAULT NULL, offset_doc_id uuid DEFAULT NULL,
                                  date date DEFAULT NULL, journal text DEFAULT NULL)
  RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_party core.party;
  v_date  date := coalesce(advance_draft.date, core.today());
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_party FROM core.party x WHERE x.id = advance_draft.party_id;
  IF v_party.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  IF v_party.kind NOT IN ('customer', 'both') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = format('%s is not a customer', v_party.name);
  END IF;
  -- F4.28
  IF advance_draft.method = 'compensation' THEN
    PERFORM inv.raise('SYNC-INV-14', format('Method compensation doesn''t fit journal %s', coalesce(advance_draft.journal,
      (SELECT t.journal_code FROM core.template t WHERE t.code = 'CUST_ADVANCE' ORDER BY t.version DESC LIMIT 1))));
  END IF;
  RETURN inv.payment_like('CUST_ADVANCE',
    jsonb_strip_nulls(jsonb_build_object('date', v_date, 'journal', advance_draft.journal, 'party_id', v_party.id,
      'amount', advance_draft.amount, 'tva_code', advance_draft.tva_code, 'label', 'Advance ' || v_party.name,
      'piece_ref', coalesce(nullif(btrim(advance_draft.reference), ''), 'ADV-' || to_char(v_date, 'YYYYMMDD')))),
    jsonb_build_object('payment', jsonb_strip_nulls(jsonb_build_object('method', advance_draft.method,
                         'reference', nullif(btrim(advance_draft.reference), ''),
                         'instrument_date', advance_draft.instrument_date, 'offset_doc_id', advance_draft.offset_doc_id))));
END
$$;

-- F4.68, F4.38
CREATE FUNCTION inv.advance_apply(invoice_id uuid, advance_line_id bigint, amount numeric, date date DEFAULT NULL)
  RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_i    record;
  v_l    core.entry_line;
  v_date date := coalesce(advance_apply.date, core.today());
  v_rem  numeric;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT v.* INTO v_i FROM inv.v_invoice v WHERE v.id = advance_apply.invoice_id;
  SELECT x.* INTO v_l FROM core.entry_line x WHERE x.id = advance_apply.advance_line_id;
  IF v_i.id IS NULL OR v_l.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice or line';
  END IF;
  IF v_i.kind <> 'sale' OR left(v_l.account_no, 4) <> '4421' OR v_l.credit <= 0 OR v_l.party_id IS DISTINCT FROM v_i.party_id THEN
    PERFORM inv.raise('SYNC-INV-08', 'Lines must belong to the same party and account');
  END IF;
  -- F4.38 (its TVA was declared at its code: an invoice with an item at another code would declare it twice)
  IF EXISTS (SELECT 1 FROM inv.invoice_item it WHERE it.invoice_id = v_i.id AND it.tva_code IS DISTINCT FROM v_l.tax_code) THEN
    PERFORM inv.raise('SYNC-INV-21', format('An advance at %s settles only items at %s', coalesce(v_l.tax_code, '—'), coalesce(v_l.tax_code, '—')));
  END IF;
  v_rem := least(coalesce(v_i.open_amount, 0), inv.line_remaining(v_l.id));
  IF advance_apply.amount IS NULL OR advance_apply.amount <= 0 OR advance_apply.amount > v_rem THEN
    PERFORM inv.raise('SYNC-INV-09', format('Amount is more than what remains to match (%s)', core.fmt_amount(v_rem)));
  END IF;
  RETURN inv.payment_like('ADVANCE_APPLY',
    jsonb_build_object('date', v_date, 'party_id', v_i.party_id, 'amount', advance_apply.amount,
                       'label', 'Advance applied to ' || coalesce(v_i.number, 'invoice'),
                       'piece_ref', coalesce(v_i.number, 'APP-' || to_char(v_date, 'YYYYMMDD'))),
    jsonb_build_object('allocate', jsonb_build_array(
      jsonb_build_object('line_id', v_l.id, 'amount', advance_apply.amount),
      jsonb_build_object('line_id', v_i.party_line_id, 'amount', advance_apply.amount))));
END
$$;

-- F4.63, F4.30
CREATE FUNCTION inv.payment_evidence_add(entry_id bigint, method text, reference text DEFAULT NULL,
                                         instrument_date date DEFAULT NULL, offset_doc_id uuid DEFAULT NULL)
  RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_e  core.entry;
  v_pb record;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_e FROM core.entry x WHERE x.id = payment_evidence_add.entry_id;
  IF v_e.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such entry';
  END IF;
  -- F6.39 (once the tva plugin exists, C16.12: evidence changes what a return counts, so it waits for one being stored)
  IF to_regclass('tva.lock') IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('tva'));
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('inv_payment:' || v_e.id));
  IF EXISTS (SELECT 1 FROM inv.payment p WHERE p.entry_id = v_e.id) THEN
    PERFORM inv.raise('SYNC-INV-12', 'This payment already has its evidence');
  END IF;
  SELECT x.* INTO v_pb FROM inv.proof_problem(payment_evidence_add.method, payment_evidence_add.reference,
                                              payment_evidence_add.offset_doc_id, v_e.journal_code) x;
  IF v_pb.code IS NOT NULL THEN
    PERFORM inv.raise(v_pb.code, v_pb.message);
  END IF;
  INSERT INTO inv.payment (entry_id, method, reference, instrument_date, offset_doc_id)
  VALUES (v_e.id, payment_evidence_add.method, nullif(btrim(payment_evidence_add.reference), ''),
          payment_evidence_add.instrument_date, payment_evidence_add.offset_doc_id);
  PERFORM core.audit('plugin', 'payment_evidence_add', 'entry', v_e.id::text, NULL,
                     (SELECT to_jsonb(p) FROM inv.payment p WHERE p.entry_id = v_e.id), NULL);
END
$$;

-- ---------------------------------------------------------------- matching

-- F4.64, F4.31
CREATE FUNCTION inv.allocate(debit_line_id bigint, credit_line_id bigint, amount numeric) RETURNS bigint
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_id bigint;
BEGIN
  PERFORM core.me_as('accountant');
  IF allocate.amount IS NULL OR allocate.amount <= 0 OR allocate.amount <> round(allocate.amount, 2) THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'amount must be above 0, with at most 2 decimals';
  END IF;
  INSERT INTO inv.allocation (kind, debit_line_id, credit_line_id, amount, source, on_date)
  VALUES ('match', allocate.debit_line_id, allocate.credit_line_id, allocate.amount, 'manual', '-infinity')
  RETURNING id INTO v_id;
  PERFORM core.audit('plugin', 'allocate', 'allocation', v_id::text, NULL,
                     (SELECT to_jsonb(a) FROM inv.allocation a WHERE a.id = v_id), NULL);
  RETURN v_id;
END
$$;

-- F4.64, F4.33
CREATE FUNCTION inv.unmatch(allocation_id bigint, reason text) RETURNS bigint
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_id bigint;
  v_m  inv.allocation;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_m FROM inv.allocation x WHERE x.id = unmatch.allocation_id;
  IF v_m.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such allocation';
  END IF;
  INSERT INTO inv.allocation (kind, debit_line_id, credit_line_id, amount, unmatches_id, source, reason, on_date)
  VALUES ('unmatch', v_m.debit_line_id, v_m.credit_line_id, v_m.amount, v_m.id, v_m.source, unmatch.reason, '-infinity')
  RETURNING id INTO v_id;
  PERFORM core.audit('plugin', 'unmatch', 'allocation', v_m.id::text, NULL,
                     (SELECT to_jsonb(a) FROM inv.allocation a WHERE a.id = v_id), btrim(unmatch.reason));
  RETURN v_id;
END
$$;

-- ---------------------------------------------------------------- reads

CREATE FUNCTION inv.check_reader() RETURNS void
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
BEGIN
  IF (SELECT m.role FROM core.me() m) NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    PERFORM inv.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
END
$$;

-- F4.65, F4.43, F4.44, F4.45
-- Open items as of a date: lines up to that date, matches and unmatches dated up to it; a reversed entry
-- and its reversal leave together once the reversal is dated up to that date.
CREATE FUNCTION inv.aged_balance(as_of date, side text, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (party_id uuid, party_name text, not_due numeric, d1_30 numeric, d31_60 numeric, d61_90 numeric,
                 d91_120 numeric, over_120 numeric, unapplied numeric, total numeric)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM inv.check_reader();
  IF aged_balance.side NOT IN ('customers', 'suppliers') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'side is customers or suppliers';
  END IF;
  RETURN QUERY
  -- F4.44 (a match counts only when both its lines are in; pinned to a seal, an entry or a reversal sealed after it is not)
  WITH lines AS (
    SELECT l.* FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
     WHERE left(l.account_no, 4) = ANY (CASE WHEN aged_balance.side = 'customers' THEN ARRAY['3421', '4421'] ELSE ARRAY['4411', '4481'] END)
       AND l.party_id IS NOT NULL AND e.entry_date <= aged_balance.as_of AND e.journal_code <> 'AN'
       AND (aged_balance.upto_seal IS NULL OR EXISTS (SELECT 1 FROM core.entry_seal s WHERE s.entry_id = e.id AND s.id <= aged_balance.upto_seal))
       AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id AND r.entry_date <= aged_balance.as_of
                         AND (aged_balance.upto_seal IS NULL
                              OR EXISTS (SELECT 1 FROM core.entry_seal s WHERE s.entry_id = r.id AND s.id <= aged_balance.upto_seal)))
       AND e.reverses_entry_id IS NULL),
  acts AS (
    SELECT a.* FROM inv.allocation a
     WHERE a.kind = 'match' AND a.on_date <= aged_balance.as_of
       AND NOT EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = a.id AND u.on_date <= aged_balance.as_of)
       AND a.debit_line_id IN (SELECT x.id FROM lines x) AND a.credit_line_id IN (SELECT x.id FROM lines x)),
  items AS (
    SELECT l.party_id, e.entry_date,
           coalesce(i.due_date, e.entry_date + p.payment_terms_days) AS due_date,
           -- natural sign: customers debit − credit, suppliers credit − debit
           CASE WHEN aged_balance.side = 'customers' THEN 1 ELSE -1 END
             * (l.debit - l.credit) AS signed,
           l.debit + l.credit - coalesce((SELECT sum(x.amount) FROM acts x WHERE l.id IN (x.debit_line_id, x.credit_line_id)), 0) AS open_amount
      FROM lines l
      JOIN core.entry e ON e.id = l.entry_id
      JOIN core.party p ON p.id = l.party_id
      LEFT JOIN inv.invoice i ON i.draft_id = e.draft_id AND l.account_no IN ('3421', '4411')),
  o AS (
    SELECT it.party_id, it.due_date, sign(it.signed) * it.open_amount AS amt, aged_balance.as_of - it.due_date AS late
      FROM items it WHERE it.open_amount <> 0)
  SELECT o.party_id, p.name,
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late <= 0), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 1 AND 30), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 31 AND 60), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 61 AND 90), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 91 AND 120), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late > 120), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt < 0), 0),
         sum(o.amt)
    FROM o JOIN core.party p ON p.id = o.party_id
   GROUP BY o.party_id, p.name
   ORDER BY p.name;
END
$$;

-- F4.65, F4.46
CREATE FUNCTION inv.party_history(party_id uuid) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today date := core.today();
BEGIN
  PERFORM inv.check_reader();
  RETURN (
    WITH inv_rows AS (SELECT v.* FROM inv.v_invoice v WHERE v.party_id = party_history.party_id),
    paid AS (
      SELECT r.invoice_date, (SELECT max(a.on_date) FROM inv.v_allocation_active a
                                WHERE r.party_line_id IN (a.debit_line_id, a.credit_line_id)) AS paid_on
        FROM inv_rows r WHERE r.kind IN ('sale', 'purchase') AND r.status = 'paid')
    SELECT json_build_object(
      'invoices', coalesce((SELECT json_agg(json_build_object('id', r.id, 'kind', r.kind, 'number', r.number,
                             'supplier_number', r.supplier_number, 'invoice_date', r.invoice_date, 'ttc', r.ttc,
                             'open_amount', r.open_amount, 'status', r.status) ORDER BY r.invoice_date, r.id)
                             FROM inv_rows r), '[]'),
      'payments', coalesce((SELECT json_agg(json_build_object('entry_id', e.id, 'ref', e.ref, 'date', e.entry_date,
                             'amount', l.debit + l.credit, 'method', p.method) ORDER BY e.entry_date, e.id)
                             FROM core.entry e JOIN core.journal j ON j.code = e.journal_code AND j.kind IN ('bank', 'cash')
                             JOIN core.entry_line l ON l.entry_id = e.id AND l.party_id = party_history.party_id
                             LEFT JOIN inv.payment p ON p.entry_id = e.id), '[]'),
      'open_amount', (SELECT coalesce(sum(CASE WHEN r.kind LIKE '%credit' THEN -r.open_amount ELSE r.open_amount END), 0)
                        FROM inv_rows r WHERE r.entry_id IS NOT NULL AND r.status <> 'cancelled'),
      'average_days_to_pay', (SELECT round(avg(x.paid_on - x.invoice_date), 1) FROM paid x
                               WHERE x.paid_on > (v_today - interval '12 months')::date AND x.paid_on <= v_today),
      'templates', coalesce((SELECT json_object_agg(t.code, t.n) FROM (
                               SELECT e.template_code AS code, count(DISTINCT e.id) AS n
                                 FROM core.entry e JOIN core.entry_line l ON l.entry_id = e.id AND l.party_id = party_history.party_id
                                WHERE e.template_code IS NOT NULL GROUP BY 1) t), '{}')));
END
$$;

-- ---------------------------------------------------------------- the reaction and the checks

RESET ROLE;

-- Created by the migration role: sync_inv does not execute core.t_forbid_change.
-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON inv.invoice_number FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON inv.invoice_number FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON inv.invoice_snapshot FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON inv.invoice_snapshot FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON inv.payment FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON inv.payment FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON inv.allocation FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON inv.allocation FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- C16.5, C16.6 GUARD
CREATE CONSTRAINT TRIGGER m_10_inv AFTER INSERT ON core.entry
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION inv.t_reaction();

-- C16.8
INSERT INTO core.draft_check (code, plugin, fn) VALUES
  ('inv_cash_limit', 'inv', 'inv.check_cash_limit(uuid, text)'),
  ('inv_consistency', 'inv', 'inv.check_consistency(uuid, text)'),
  ('inv_payment_evidence', 'inv', 'inv.check_payment_evidence(uuid, text)'),
  ('inv_reverse', 'inv', 'inv.check_reverse(uuid, text)');

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA inv FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
  inv.invoice_create(jsonb), inv.invoice_update(uuid, int, jsonb), inv.credit_note_create(uuid, jsonb),
  inv.payment_draft(uuid, jsonb, text, text, date, uuid, date, text, numeric),
  inv.advance_draft(uuid, numeric, text, text, text, date, uuid, date, text),
  inv.advance_apply(uuid, bigint, numeric, date),
  inv.payment_evidence_add(bigint, text, text, date, uuid),
  inv.allocate(bigint, bigint, numeric), inv.unmatch(bigint, text)
  TO accountant;
GRANT EXECUTE ON FUNCTION inv.aged_balance(date, text, bigint), inv.party_history(uuid), inv.today()
  TO accountant, finance_manager, auditor;
-- F4.58 (a view's caller executes the functions it calls)
GRANT EXECUTE ON FUNCTION inv.matched(bigint), inv.is_collective(text) TO accountant, finance_manager, auditor;
-- C16.15
GRANT EXECUTE ON FUNCTION inv.check_cash_limit(uuid, text), inv.check_consistency(uuid, text),
  inv.check_payment_evidence(uuid, text), inv.check_reverse(uuid, text)
  TO sync_engine;
GRANT SELECT ON inv.v_invoice, inv.v_open_item, inv.v_allocation_active TO accountant, finance_manager, auditor;

-- migrate:down
