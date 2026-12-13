-- migrate:up

-- TVA settings, returns, locks, filing, deadlines. Rules: docs/build/features/tva.md.
-- Conventions as inv. Objects belong to sync_tva; functions run as sync_tva and reach core through its studs (C16.1):
-- reads (C16.2), drafts (C16.3), meta (C16.4), the reaction m_30_tva (C16.5), the wall (C16.7), draft checks (C16.8)
-- and the close check (C16.9). It reads inv's invoices and matches (C16.12).

CREATE SCHEMA tva AUTHORIZATION sync_tva;
GRANT USAGE ON SCHEMA tva TO accountant, finance_manager, auditor, sync_engine, sync_inv;

-- ---------------------------------------------------------------- reads of core and inv (stud 1, C16.12)

-- C16.2
GRANT SELECT ON core.entry, core.entry_line, core.draft_entry, core.draft_line, core.party, core.company,
  core.journal, core.fiscal_year, core.period, core.account, core.tva_code, core.tva_rate
  TO sync_tva;
GRANT REFERENCES ON core.draft_entry, core.account TO sync_tva;
CREATE POLICY sync_tva_select ON core.entry       FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.entry_line  FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.draft_entry FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.draft_line  FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.party       FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.company     FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.journal     FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.fiscal_year FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.period      FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.account     FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.tva_code    FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON core.tva_rate    FOR SELECT TO sync_tva USING (true);
GRANT EXECUTE ON FUNCTION core.today(), core.is_postable(text) TO sync_tva;
-- C16.16
GRANT EXECUTE ON FUNCTION core.draft_from_template(text, jsonb), core.draft_discard(uuid, text) TO sync_tva;

-- C16.12 (tva → inv: invoices, matches)
GRANT USAGE ON SCHEMA inv TO sync_tva;
GRANT SELECT ON inv.invoice, inv.invoice_item, inv.allocation, inv.payment TO sync_tva;
CREATE POLICY sync_tva_select ON inv.invoice      FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON inv.invoice_item FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON inv.allocation   FOR SELECT TO sync_tva USING (true);
CREATE POLICY sync_tva_select ON inv.payment      FOR SELECT TO sync_tva USING (true);

SET LOCAL ROLE sync_tva;

-- ---------------------------------------------------------------- tables

-- F6.1, F6.2, F6.3
CREATE TABLE tva.setting (
  valid_from          date PRIMARY KEY CHECK (extract(day FROM valid_from) = 1),
  regime              text NOT NULL CHECK (regime IN ('encaissements', 'debits')),
  periodicity         text NOT NULL CHECK (periodicity IN ('monthly', 'quarterly')),
  -- the date the débits option was declared to the DGI
  option_declared_on  date,
  CHECK (regime = 'encaissements' OR option_declared_on IS NOT NULL)
);

-- F6.4
CREATE TABLE tva.deadline_rule (
  valid_from    date PRIMARY KEY,
  months_after  smallint NOT NULL DEFAULT 1 CHECK (months_after >= 0),
  -- null = the last day of that month
  day_of_month  smallint CHECK (day_of_month BETWEEN 1 AND 31)
);

-- F6.5 (CGI art. 106-II)
CREATE TABLE tva.cash_limit (
  valid_from  date PRIMARY KEY,
  per_day     numeric(14,2) NOT NULL CHECK (per_day > 0),
  per_month   numeric(14,2) NOT NULL CHECK (per_month > 0),
  over_limit  text NOT NULL DEFAULT 'whole' CHECK (over_limit IN ('whole', 'excess'))
);

-- F6.6 (CGI art. 106-I exclusions, data)
CREATE TABLE tva.nondeductible_prefix (
  account_prefix  text PRIMARY KEY CHECK (account_prefix ~ '^[0-9]+$'),
  valid_from      date NOT NULL,
  label           text NOT NULL CHECK (btrim(label) <> '')
);

-- F6.7, N.11
CREATE TABLE tva.account_role (
  account_no  text PRIMARY KEY REFERENCES core.account,
  role        text NOT NULL CHECK (role IN ('collected', 'deductible_goods', 'deductible_assets', 'due', 'credit'))
);

-- F6.28, F6.32, F6.59 (no draft: a nil return)
CREATE TABLE tva.return (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  period_from  date NOT NULL,
  period_to    date NOT NULL,
  draft_id     uuid UNIQUE REFERENCES core.draft_entry,
  created_at   timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (period_from <= period_to),
  UNIQUE (period_from, period_to)
);

-- F6.8, F6.36. No foreign keys: a key check on a row of this append-only table would need UPDATE (G7.5).
CREATE TABLE tva.return_item (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  return_id      uuid NOT NULL,
  source         text NOT NULL CHECK (source IN ('line', 'allocation')),
  entry_line_id  bigint,
  allocation_id  bigint,
  section        text NOT NULL CHECK (section IN ('collected', 'exempt_with_deduction', 'exempt_without_deduction', 'export',
                                                  'suspension', 'deductible_goods', 'deductible_assets')),
  tax_code       text NOT NULL,
  item_date      date NOT NULL,
  base           numeric(14,2) NOT NULL,
  tax            numeric(14,2) NOT NULL,
  -- F6.18 (over the cash limit)
  refused_tax    numeric(14,2) NOT NULL DEFAULT 0,
  late           boolean NOT NULL DEFAULT false,
  CHECK ((source = 'line' AND entry_line_id IS NOT NULL AND allocation_id IS NULL)
      OR (source = 'allocation' AND allocation_id IS NOT NULL AND entry_line_id IS NULL))
);
CREATE UNIQUE INDEX return_item_line ON tva.return_item (entry_line_id, section) WHERE entry_line_id IS NOT NULL;
CREATE UNIQUE INDEX return_item_allocation ON tva.return_item (allocation_id, section, tax_code) WHERE allocation_id IS NOT NULL;
CREATE INDEX return_item_return ON tva.return_item (return_id);

-- F6.36, F6.37
CREATE TABLE tva.lock (
  return_id    uuid PRIMARY KEY,
  period_from  date NOT NULL,
  period_to    date NOT NULL
);

-- F6.46 (the return as filed with the DGI; filed_on ≤ today is checked by tva.record_filing)
CREATE TABLE tva.filing (
  return_id    uuid PRIMARY KEY,
  filed_on     date NOT NULL,
  -- SIMPL acknowledgement number
  receipt_ref  text NOT NULL CHECK (btrim(receipt_ref) <> '')
);

-- ---------------------------------------------------------------- grants

-- G7.5
REVOKE UPDATE, DELETE, TRUNCATE ON tva.setting, tva.deadline_rule, tva.cash_limit, tva.return_item, tva.lock, tva.filing FROM sync_tva;
REVOKE DELETE, TRUNCATE ON tva.nondeductible_prefix, tva.account_role, tva.return FROM sync_tva;
-- R.35
GRANT SELECT ON ALL TABLES IN SCHEMA tva TO accountant, finance_manager, auditor;
-- C16.17, C16.12
GRANT SELECT ON tva.nondeductible_prefix TO sync_engine;
GRANT SELECT ON tva.cash_limit TO sync_inv;

-- ---------------------------------------------------------------- row security

ALTER TABLE tva.setting              ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.deadline_rule        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.cash_limit           ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.nondeductible_prefix ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.account_role         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.return               ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.return_item          ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.lock                 ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE tva.filing               ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- sync_tva is reached only through functions that check their caller with core.me().
-- R.35, R.42
DO $$
DECLARE
  t text;
  r text;
BEGIN
  FOREACH t IN ARRAY ARRAY['setting', 'deadline_rule', 'cash_limit', 'nondeductible_prefix', 'account_role', 'return',
                           'return_item', 'lock', 'filing'] LOOP
    EXECUTE format('CREATE POLICY sync_tva_select ON tva.%I FOR SELECT TO sync_tva USING (true)', t);
    EXECUTE format('CREATE POLICY sync_tva_insert ON tva.%I FOR INSERT TO sync_tva WITH CHECK (true)', t);
    FOREACH r IN ARRAY ARRAY['accountant', 'finance_manager', 'auditor'] LOOP
      EXECUTE format('CREATE POLICY %I ON tva.%I FOR SELECT TO %I USING (true)', r || '_select', t, r);
    END LOOP;
  END LOOP;
  FOREACH t IN ARRAY ARRAY['nondeductible_prefix', 'account_role', 'return'] LOOP
    EXECUTE format('CREATE POLICY sync_tva_update ON tva.%I FOR UPDATE TO sync_tva USING (true) WITH CHECK (true)', t);
  END LOOP;
END
$$;
-- C16.17, C16.12
CREATE POLICY sync_engine_select ON tva.nondeductible_prefix FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_inv_select ON tva.cash_limit FOR SELECT TO sync_inv USING (true);

-- ---------------------------------------------------------------- seeds

-- F6.4, F6.5, F6.6, F6.7
INSERT INTO tva.deadline_rule (valid_from, months_after, day_of_month) VALUES ('2000-01-01', 1, NULL);
INSERT INTO tva.cash_limit (valid_from, per_day, per_month, over_limit) VALUES ('2000-01-01', 5000, 50000, 'whole');
INSERT INTO tva.nondeductible_prefix (account_prefix, valid_from, label) VALUES ('6143', '2000-01-01', 'Déplacements, missions et réceptions');
INSERT INTO tva.account_role (account_no, role) VALUES
  ('4455', 'collected'), ('34552', 'deductible_goods'), ('34551', 'deductible_assets'), ('4456', 'due'), ('3456', 'credit');

-- ---------------------------------------------------------------- helpers

-- G6.3 (the HTTP status of each code of SYNC-TVA, and of the shared codes tva raises)
CREATE FUNCTION tva.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = tva, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-TVA-01', 'SYNC-TVA-03', 'SYNC-TVA-04', 'SYNC-TVA-07', 'SYNC-TVA-09', 'SYNC-TVA-12',
                                 'SYNC-TVA-13', 'SYNC-REF-02', 'SYNC-ECR-10') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

CREATE FUNCTION tva.month_end(d date) RETURNS date
  LANGUAGE sql IMMUTABLE
  SET search_path = tva, pg_temp
  RETURN (date_trunc('month', d) + interval '1 month - 1 day')::date;

-- A TVA period as text: 06/2025, or 01/04/2025–30/06/2025.
CREATE FUNCTION tva.fmt_period(period_from date, period_to date) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN CASE WHEN period_from = date_trunc('month', period_from) AND period_to = tva.month_end(period_from)
              THEN to_char(period_from, 'MM/YYYY')
              ELSE core.fmt_date(period_from) || '–' || core.fmt_date(period_to) END;

-- N.8
CREATE FUNCTION tva.is_collective(account_no text) RETURNS boolean
  LANGUAGE sql IMMUTABLE
  SET search_path = tva, pg_temp
  RETURN left(account_no, 4) IN ('3421', '4411', '4481', '4421');

-- F6.7 (the role of an account or of the account it is under)
CREATE FUNCTION tva.role_of(account_no text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT r.role FROM tva.account_role r WHERE role_of.account_no LIKE r.account_no || '%'
           ORDER BY length(r.account_no) DESC LIMIT 1);

-- F6.33 (the account a settlement posts a role on: the role's account, else its first postable sub-account)
CREATE FUNCTION tva.role_account(role text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT a.number FROM tva.account_role r JOIN core.account a ON a.number LIKE r.account_no || '%'
           WHERE r.role = role_account.role AND core.is_postable(a.number)
           ORDER BY a.number <> r.account_no, a.number LIMIT 1);

-- N.11
CREATE FUNCTION tva.is_tva_account(account_no text) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN coalesce(tva.role_of(account_no) IN ('collected', 'deductible_goods', 'deductible_assets'), false);

-- The section of a line with a TVA code, or null when it makes no item (F6.25: out of scope; a 0 % purchase).
-- Sales side: lines on the collected account or under 7; deductions: the deductible accounts, or under 6 or 2.
CREATE FUNCTION tva.section_of(account_no text, tax_code text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (
    SELECT CASE
             WHEN tva.role_of(section_of.account_no) = 'collected' OR section_of.account_no LIKE '7%' THEN
               CASE c.treatment WHEN 'taxable' THEN 'collected' WHEN 'out_of_scope' THEN NULL ELSE c.treatment END
             WHEN c.treatment <> 'taxable' THEN NULL
             -- F6.6 (an excluded expense: its TVA is part of its cost, never a base of a deduction)
             WHEN EXISTS (SELECT 1 FROM tva.nondeductible_prefix n WHERE section_of.account_no LIKE n.account_prefix || '%') THEN NULL
             WHEN tva.role_of(section_of.account_no) = 'deductible_assets' OR section_of.account_no LIKE '2%' THEN 'deductible_assets'
             WHEN tva.role_of(section_of.account_no) = 'deductible_goods' OR section_of.account_no LIKE '6%' THEN 'deductible_goods'
           END
      FROM core.tva_code c WHERE c.code = section_of.tax_code);

CREATE FUNCTION tva.is_deductible(section text) RETURNS boolean
  LANGUAGE sql IMMUTABLE
  SET search_path = tva, pg_temp
  RETURN section IN ('deductible_goods', 'deductible_assets');

CREATE FUNCTION tva.rate_on(tax_code text, on_date date) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT r.rate FROM core.tva_rate r WHERE r.code = rate_on.tax_code AND r.valid_from <= rate_on.on_date
           ORDER BY r.valid_from DESC LIMIT 1);

-- F6.1, F6.2 (the setting in force on a day; before the first row: encaissements, monthly)
CREATE FUNCTION tva.regime_on(d date) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN coalesce((SELECT s.regime FROM tva.setting s WHERE s.valid_from <= d ORDER BY s.valid_from DESC LIMIT 1), 'encaissements');

-- F6.60 (taxable sales of a fiscal year)
CREATE FUNCTION tva.taxable_sales(starts_on date, ends_on date) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT coalesce(sum(l.credit - l.debit), 0)
            FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.tva_code c ON c.code = l.tax_code
           WHERE l.account_no LIKE '71%' AND c.treatment IN ('taxable', 'exempt_with_deduction', 'export', 'suspension')
             AND e.entry_date BETWEEN taxable_sales.starts_on AND taxable_sales.ends_on);

-- F6.3 (a quarterly setting holds in a fiscal year only while the taxable sales of the year before stay below 1 000 000 MAD)
CREATE FUNCTION tva.periodicity_on(d date) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN CASE
    WHEN coalesce((SELECT s.periodicity FROM tva.setting s WHERE s.valid_from <= d ORDER BY s.valid_from DESC LIMIT 1), 'monthly') = 'monthly'
      THEN 'monthly'
    WHEN (SELECT tva.taxable_sales(p.starts_on, p.ends_on) >= 1000000
            FROM core.fiscal_year y JOIN core.fiscal_year p ON p.ends_on = y.starts_on - 1
           WHERE periodicity_on.d BETWEEN y.starts_on AND y.ends_on)
      THEN 'monthly'
    ELSE 'quarterly' END;

-- F6.26 (the TVA period holding a day: its month, or its calendar quarter cut where the periodicity changes)
CREATE FUNCTION tva.period_of(d date, OUT period_from date, OUT period_to date)
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_last_monthly date;
  v_run_start    date;
  v_run_end      date;
BEGIN
  IF tva.periodicity_on(d) = 'monthly' THEN
    period_from := date_trunc('month', d)::date;
    period_to := tva.month_end(d);
    RETURN;
  END IF;
  SELECT max(s.valid_from) INTO v_last_monthly FROM tva.setting s WHERE s.periodicity = 'monthly' AND s.valid_from <= d;
  SELECT min(s.valid_from) INTO v_run_start FROM tva.setting s
   WHERE s.periodicity = 'quarterly' AND s.valid_from <= d AND s.valid_from > coalesce(v_last_monthly, '-infinity'::date);
  SELECT min(s.valid_from) - 1 INTO v_run_end FROM tva.setting s WHERE s.periodicity = 'monthly' AND s.valid_from > d;
  period_from := greatest(date_trunc('quarter', d)::date, v_run_start);
  period_to := least((date_trunc('quarter', d) + interval '3 months - 1 day')::date, coalesce(v_run_end, 'infinity'::date));
END
$$;

-- F6.4 (the deadline of a period ending on `period_to`)
CREATE FUNCTION tva.deadline(period_to date) RETURNS date
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT CASE WHEN r.day_of_month IS NULL THEN tva.month_end(m)
                      ELSE least(m + r.day_of_month - 1, tva.month_end(m)) END
            FROM tva.deadline_rule r,
                 LATERAL (SELECT (date_trunc('month', deadline.period_to) + make_interval(months => r.months_after))::date AS m) x
           WHERE r.valid_from <= deadline.period_to ORDER BY r.valid_from DESC LIMIT 1);

-- The kind of an entry for TVA (F6.9–F6.16): 'advance' (a 4421 line with a TVA code in a bank or cash journal),
-- 'sale' or 'purchase' (an invoice: a collective line with a party and lines that make items), 'plain' (lines that
-- make items and no collective line, or in a bank or cash journal), else null.
CREATE FUNCTION tva.entry_kind(entry_id bigint) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (
    SELECT CASE
             WHEN bool_or(left(l.account_no, 4) = '4421' AND l.tax_code IS NOT NULL) AND max(j.kind) IN ('bank', 'cash') THEN 'advance'
             WHEN NOT coalesce(bool_or(l.tax_code IS NOT NULL AND NOT tva.is_collective(l.account_no)
                                       AND tva.section_of(l.account_no, l.tax_code) IS NOT NULL), false) THEN NULL
             -- F6.16 (a bank fee on a payment: the payment's collective lines make it no invoice)
             WHEN max(j.kind) IN ('bank', 'cash') THEN 'plain'
             WHEN bool_or(left(l.account_no, 4) = '3421' AND l.party_id IS NOT NULL)
                  AND NOT bool_or(left(l.account_no, 4) IN ('4411', '4481', '4421')) THEN 'sale'
             WHEN bool_or(left(l.account_no, 4) IN ('4411', '4481') AND l.party_id IS NOT NULL)
                  AND NOT bool_or(left(l.account_no, 4) IN ('3421', '4421')) THEN 'purchase'
             WHEN NOT bool_or(tva.is_collective(l.account_no)) THEN 'plain'
           END
      FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.journal j ON j.code = e.journal_code
     WHERE l.entry_id = entry_kind.entry_id);

-- F6.21 (the document date of an entry: its invoice's date, the credited invoice's for a credit note, else the entry date)
CREATE FUNCTION tva.doc_date(entry_id bigint) RETURNS date
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN coalesce(
    (SELECT coalesce(c.invoice_date, i.invoice_date)
       FROM core.entry e JOIN inv.invoice i ON i.draft_id = e.draft_id LEFT JOIN inv.invoice c ON c.id = i.credits_invoice_id
      WHERE e.id = doc_date.entry_id),
    (SELECT e.entry_date FROM core.entry e WHERE e.id = doc_date.entry_id));

-- F6.14 (the item an advance line makes: signed base and tax)
CREATE FUNCTION tva.advance_tax(line_id bigint, OUT base numeric, OUT tax numeric, OUT section text, OUT tax_code text)
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_l    core.entry_line;
  v_date date;
  v_amt  numeric;
BEGIN
  SELECT x.* INTO v_l FROM core.entry_line x WHERE x.id = advance_tax.line_id;
  SELECT e.entry_date INTO v_date FROM core.entry e WHERE e.id = v_l.entry_id;
  v_amt := v_l.credit - v_l.debit;
  tax := v_amt - round(v_amt / (1 + coalesce(tva.rate_on(v_l.tax_code, v_date), 0)), 2);
  base := v_amt - tax;
  section := tva.section_of('4455', v_l.tax_code);
  tax_code := v_l.tax_code;
END
$$;

-- F6.17 (the supplier a cash journal entry pays: the party of its 4411 or 4481 line, else of its cash line)
CREATE FUNCTION tva.cash_supplier(entry_id bigint) RETURNS uuid
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT l.party_id FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
            JOIN core.journal j ON j.code = e.journal_code AND j.kind = 'cash'
           WHERE l.entry_id = cash_supplier.entry_id AND l.party_id IS NOT NULL
             AND (left(l.account_no, 4) IN ('4411', '4481') OR (l.account_no LIKE j.account_no || '%' AND l.credit > 0))
           ORDER BY l.line_no LIMIT 1);

-- F6.17 (the cash a cash journal entry pays out to one supplier: its 4411 and 4481 debits with that party, else the credits
-- of its cash account, or a sub-account of it, with that party (a cash purchase))
CREATE FUNCTION tva.cash_out(entry_id bigint, party_id uuid) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT CASE WHEN bool_or(left(l.account_no, 4) IN ('4411', '4481'))
                      THEN coalesce(sum(l.debit) FILTER (WHERE left(l.account_no, 4) IN ('4411', '4481') AND l.party_id = cash_out.party_id), 0)
                      ELSE coalesce(sum(l.credit) FILTER (WHERE l.account_no LIKE j.account_no || '%' AND l.party_id = cash_out.party_id), 0) END
            FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.journal j ON j.code = e.journal_code
           WHERE l.entry_id = cash_out.entry_id);

-- F6.17, F6.18 (a cash payment to a supplier: its amount, what the limits leave for it, and the over_limit rule)
CREATE FUNCTION tva.cash_allowance(payment_entry_id bigint, party_id uuid, OUT amount numeric, OUT allowance numeric, OUT over_limit text)
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_e     core.entry;
  v_party uuid := coalesce(cash_allowance.party_id, tva.cash_supplier(cash_allowance.payment_entry_id));
  v_lim   tva.cash_limit;
  v_day   numeric;
  v_month numeric;
BEGIN
  SELECT x.* INTO v_e FROM core.entry x WHERE x.id = cash_allowance.payment_entry_id;
  amount := tva.cash_out(v_e.id, v_party);
  SELECT x.* INTO v_lim FROM tva.cash_limit x WHERE x.valid_from <= v_e.entry_date ORDER BY x.valid_from DESC LIMIT 1;
  over_limit := v_lim.over_limit;
  IF v_party IS NULL OR v_lim.valid_from IS NULL THEN
    allowance := amount;
    RETURN;
  END IF;
  -- The cash paid to the supplier before this entry, in (entry date, id) order, on its day and in its month,
  -- with or without its payment record.
  SELECT coalesce(sum(x.paid) FILTER (WHERE x.entry_date = v_e.entry_date), 0), coalesce(sum(x.paid), 0)
    INTO v_day, v_month
    FROM (SELECT e.entry_date, tva.cash_out(e.id, v_party) AS paid
            FROM core.entry e JOIN core.journal j ON j.code = e.journal_code AND j.kind = 'cash'
           WHERE date_trunc('month', e.entry_date) = date_trunc('month', v_e.entry_date)
             AND (e.entry_date, e.id) < (v_e.entry_date, v_e.id)
             AND e.reverses_entry_id IS NULL AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)) x;
  allowance := greatest(least(v_lim.per_day - v_day, v_lim.per_month - v_month), 0);
END
$$;

-- ---------------------------------------------------------------- candidates (F6.8–F6.31)

CREATE TYPE tva.candidate AS (
  source           text,
  entry_line_id    bigint,
  allocation_id    bigint,
  entry_id         bigint,     -- the entry of the line, or the invoice entry of the allocation
  payment_entry_id bigint,     -- allocation items: the payment entry
  party_id         uuid,
  section          text,
  tax_code         text,
  item_date        date,
  base             numeric,
  tax              numeric,
  refused_tax      numeric,
  status           text,       -- counted, no_evidence, expired
  account_no       text        -- the TVA account its tax sits on (null: the role's account, F6.33)
);

-- Per (section, code) of an invoice entry: signed base and tax of its lines, and its TTC (the collective lines).
-- Sales: credit − debit; purchases: debit − credit; so a credit note is negative.
CREATE FUNCTION tva.invoice_figures(entry_id bigint, kind text, OUT ttc numeric, OUT keys jsonb)
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_sign int := CASE invoice_figures.kind WHEN 'sale' THEN 1 ELSE -1 END;
BEGIN
  SELECT abs(sum(l.debit - l.credit)) INTO ttc FROM core.entry_line l
   WHERE l.entry_id = invoice_figures.entry_id AND tva.is_collective(l.account_no) AND l.party_id IS NOT NULL;
  SELECT coalesce(jsonb_object_agg(k.key, jsonb_build_object('base', k.base, 'tax', k.tax, 'acc', k.acc)), '{}'::jsonb) INTO keys
    FROM (SELECT tva.section_of(l.account_no, l.tax_code) || '|' || l.tax_code AS key,
                 max(CASE WHEN tva.is_tva_account(l.account_no) THEN l.account_no END) AS acc,
                 sum(CASE WHEN tva.is_tva_account(l.account_no) THEN 0 ELSE v_sign * (l.credit - l.debit) END) AS base,
                 sum(CASE WHEN tva.is_tva_account(l.account_no) THEN v_sign * (l.credit - l.debit) ELSE 0 END) AS tax
            FROM core.entry_line l
           WHERE l.entry_id = invoice_figures.entry_id AND l.tax_code IS NOT NULL AND NOT tva.is_collective(l.account_no)
             AND tva.section_of(l.account_no, l.tax_code) IS NOT NULL
           GROUP BY 1) k
   -- F6.6, F6.24: a deduction exists only where the entry has its tax line
   WHERE NOT (k.key LIKE 'deductible%' AND k.tax = 0);
END
$$;

-- F6.11 (a credit note of a `kind` invoice: an entry of that kind, or an inv credit note of that side,
-- which makes no item when its items are all exempt)
CREATE FUNCTION tva.is_credit_of(entry_id bigint, kind text) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN tva.entry_kind(is_credit_of.entry_id) = is_credit_of.kind
      OR EXISTS (SELECT 1 FROM core.entry e JOIN inv.invoice i ON i.draft_id = e.draft_id
                  WHERE e.id = is_credit_of.entry_id AND i.kind = is_credit_of.kind || '_credit');

-- F6.15 (what an application entry draws on now: per (section, code) of its advances, [base, tax] of each active match of
-- its 4421 line to an advance line, at `round(matched × advance tax / advance amount, 2)`; and the amount they back)
CREATE FUNCTION tva.applied_shares(entry_id bigint, OUT shares jsonb, OUT backed numeric)
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_m  record;
  v_at record;
  v_t  numeric;
  v_k  text;
BEGIN
  shares := '{}'::jsonb;
  backed := 0;
  FOR v_m IN
    SELECT a.amount, a.credit_line_id FROM inv.allocation a JOIN core.entry_line d ON d.id = a.debit_line_id
     WHERE d.entry_id = applied_shares.entry_id AND left(d.account_no, 4) = '4421' AND a.kind = 'match'
       AND NOT EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = a.id)
       AND tva.entry_kind((SELECT c.entry_id FROM core.entry_line c WHERE c.id = a.credit_line_id)) = 'advance'
     ORDER BY a.id LOOP
    SELECT x.* INTO v_at FROM tva.advance_tax(v_m.credit_line_id) x;
    backed := backed + v_m.amount;
    CONTINUE WHEN v_at.section IS NULL OR v_at.base + v_at.tax = 0;
    v_t := round(v_m.amount * v_at.tax / (v_at.base + v_at.tax), 2);
    v_k := v_at.section || '|' || v_at.tax_code;
    shares := jsonb_set(shares, ARRAY[v_k], jsonb_build_array(
      coalesce((shares -> v_k ->> 0)::numeric, 0) + v_m.amount - v_t, coalesce((shares -> v_k ->> 1)::numeric, 0) + v_t));
  END LOOP;
END
$$;

-- The allocation items of one invoice entry (F6.10–F6.15, F6.21), every one of them, stored or not, in id order.
-- GUARD: cumulative per (section, code): each payment's tax = round(settled × code tax / TTC, 2) − tax already counted,
-- with TTC and code tax net of credit notes, so the invoice's tax is declared exactly once whatever the rounding.
-- A stored item keeps its stored figures, and they count as already counted.
CREATE FUNCTION tva.invoice_items(entry_id bigint) RETURNS SETOF tva.candidate
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_kind    text := tva.entry_kind(invoice_items.entry_id);
  v_regime  text;
  v_f       record;
  v_party   uuid;
  v_credit  boolean;
  v_ttc     numeric;
  v_keys    jsonb;
  v_cm      record;
  v_of      record;
  v_cum     jsonb := '{}'::jsonb;    -- per credit note entry: amount matched so far
  v_prev    numeric;
  v_a       record;
  v_other   core.entry_line;
  v_cat     text;
  v_p       numeric := 0;
  v_inc     numeric;
  v_done    jsonb := '{}'::jsonb;    -- per key: [base, tax] already counted
  v_comp    jsonb := '{}'::jsonb;    -- per allocation id: {items, extra, p, payment, emit, counts, cat}
  v_stored  jsonb;
  v_refused jsonb;
  v_items   jsonb;
  v_extra   jsonb;
  v_k       text;
  v_v       jsonb;
  v_tax     numeric;
  v_base    numeric;
  v_sh      record;
  v_m       jsonb;
  v_counts  boolean;
  v_emit    boolean;
BEGIN
  IF v_kind IS NULL OR v_kind NOT IN ('sale', 'purchase') THEN
    RETURN;
  END IF;
  -- F6.21
  v_regime := CASE WHEN v_kind = 'sale' THEN tva.regime_on(tva.doc_date(invoice_items.entry_id)) END;
  SELECT x.* INTO v_f FROM tva.invoice_figures(invoice_items.entry_id, v_kind) x;
  v_ttc := v_f.ttc;
  v_keys := v_f.keys;
  v_credit := (SELECT coalesce(sum((v.value ->> 'base')::numeric + (v.value ->> 'tax')::numeric), 0) FROM jsonb_each(v_f.keys) v) < 0;
  SELECT l.party_id INTO v_party FROM core.entry_line l
   WHERE l.entry_id = invoice_items.entry_id AND tva.is_collective(l.account_no) AND l.party_id IS NOT NULL
   ORDER BY l.line_no LIMIT 1;

  -- F6.10 (net of credit notes matched to the invoice: each active match between an invoice and a credit note of its
  -- side takes the credit note's share of the matched amount off the invoice, and the same share off the credit note;
  -- shares rounded on what is matched so far per credit note, so a credit note matched in parts comes off once)
  FOR v_cm IN
    SELECT a.amount, o.entry_id AS other
      FROM inv.allocation a
      JOIN core.entry_line s ON s.id IN (a.debit_line_id, a.credit_line_id) AND s.entry_id = invoice_items.entry_id
      JOIN core.entry_line o ON o.id IN (a.debit_line_id, a.credit_line_id) AND o.id <> s.id
     WHERE a.kind = 'match' AND NOT EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = a.id)
       AND tva.is_credit_of(o.entry_id, v_kind)
     ORDER BY a.id LOOP
    v_prev := coalesce((v_cum ->> v_cm.other::text)::numeric, 0);
    v_cum := v_cum || jsonb_build_object(v_cm.other::text, v_prev + v_cm.amount);
    IF v_credit THEN
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_f.keys) LOOP
        v_keys := jsonb_set(v_keys, ARRAY[v_k], jsonb_build_object(
          'base', (v_keys -> v_k ->> 'base')::numeric - round((v_prev + v_cm.amount) * (v_v ->> 'base')::numeric / v_f.ttc, 2)
                                                      + round(v_prev * (v_v ->> 'base')::numeric / v_f.ttc, 2),
          'tax', (v_keys -> v_k ->> 'tax')::numeric - round((v_prev + v_cm.amount) * (v_v ->> 'tax')::numeric / v_f.ttc, 2)
                                                    + round(v_prev * (v_v ->> 'tax')::numeric / v_f.ttc, 2)));
      END LOOP;
    ELSE
      SELECT x.* INTO v_of FROM tva.invoice_figures(v_cm.other, v_kind) x;
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_of.keys) LOOP
        v_keys := jsonb_set(v_keys, ARRAY[v_k], jsonb_build_object(
          'base', coalesce((v_keys -> v_k ->> 'base')::numeric, 0) + round((v_prev + v_cm.amount) * (v_v ->> 'base')::numeric / v_of.ttc, 2)
                                                                   - round(v_prev * (v_v ->> 'base')::numeric / v_of.ttc, 2),
          'tax', coalesce((v_keys -> v_k ->> 'tax')::numeric, 0) + round((v_prev + v_cm.amount) * (v_v ->> 'tax')::numeric / v_of.ttc, 2)
                                                                 - round(v_prev * (v_v ->> 'tax')::numeric / v_of.ttc, 2)));
      END LOOP;
    END IF;
    v_ttc := v_ttc - v_cm.amount;
  END LOOP;
  -- Credited in full (v_ttc 0): nothing more is due, and what was declared comes back by the unmatches.
  v_ttc := greatest(v_ttc, 0);

  -- What settles it, in id order: payments and compensations (F6.10, F6.12, F6.13; a refund of a credit note, F6.11),
  -- advances applied (F6.15), credit notes (F6.11), and unmatches (F6.11).
  FOR v_a IN
    SELECT a.*, CASE WHEN s.id = a.debit_line_id THEN a.credit_line_id ELSE a.debit_line_id END AS other_line
      FROM inv.allocation a
      JOIN core.entry_line s ON s.id IN (a.debit_line_id, a.credit_line_id) AND s.entry_id = invoice_items.entry_id
     ORDER BY a.id LOOP
    SELECT x.* INTO v_other FROM core.entry_line x WHERE x.id = v_a.other_line;
    SELECT coalesce(jsonb_object_agg(r.section || '|' || r.tax_code, jsonb_build_array(r.base, r.tax)), '{}'::jsonb) INTO v_stored
      FROM tva.return_item r WHERE r.allocation_id = v_a.id;
    -- F6.11 (a match undone before a validated return stored it never happened for TVA: neither it nor its unmatch is an item)
    CONTINUE WHEN v_a.kind = 'match' AND v_stored = '{}'::jsonb
              AND EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = v_a.id);
    v_items := '{}'::jsonb;
    v_extra := '{}'::jsonb;
    v_refused := '{}'::jsonb;

    IF v_a.kind = 'unmatch' THEN
      v_m := v_comp -> v_a.unmatches_id::text;
      CONTINUE WHEN v_m IS NULL;
      v_p := v_p - (v_m ->> 'p')::numeric;
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_m -> 'items') LOOP
        v_items := v_items || jsonb_build_object(v_k, jsonb_build_array(-(v_v ->> 0)::numeric, -(v_v ->> 1)::numeric));
      END LOOP;
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_m -> 'extra') LOOP
        v_extra := v_extra || jsonb_build_object(v_k, jsonb_build_array(-(v_v ->> 0)::numeric, -(v_v ->> 1)::numeric));
      END LOOP;
      -- F6.18 (the refused tax the match stored, given back)
      SELECT coalesce(jsonb_object_agg(r.section || '|' || r.tax_code, -r.refused_tax), '{}'::jsonb) INTO v_refused
        FROM tva.return_item r WHERE r.allocation_id = v_a.unmatches_id;
      v_counts := (v_m ->> 'counts')::boolean;
      v_emit := (v_m ->> 'emit')::boolean;
      v_cat := v_m ->> 'cat';
    ELSE
      v_cat := CASE WHEN tva.is_credit_of(v_other.entry_id, v_kind) THEN 'credit'
                    WHEN v_kind = 'sale' AND (SELECT e.template_code FROM core.entry e WHERE e.id = v_other.entry_id) = 'ADVANCE_APPLY' THEN 'apply'
                    ELSE 'payment' END;
      v_counts := true;
      v_emit := v_kind = 'purchase' OR v_regime = 'encaissements';
      v_inc := 0;
      IF v_cat = 'payment' THEN
        -- F6.13 (a payment, or a settlement without money: a compensation)
        v_inc := v_a.amount;
      ELSIF v_cat = 'apply' THEN
        -- F6.15 (what its advances back now; under debits a negative item of their tax, else counted, not declared)
        SELECT x.* INTO v_sh FROM tva.applied_shares(v_other.entry_id) x;
        v_inc := least(v_sh.backed, v_a.amount);
        IF v_regime = 'debits' THEN
          FOR v_k, v_v IN SELECT * FROM jsonb_each(v_sh.shares) LOOP
            v_items := v_items || jsonb_build_object(v_k, jsonb_build_array(-(v_v ->> 0)::numeric, -(v_v ->> 1)::numeric));
          END LOOP;
          v_counts := false;
        ELSE
          v_extra := v_sh.shares;
        END IF;
      END IF;
      v_p := v_p + v_inc;
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_extra) LOOP
        v_done := jsonb_set(v_done, ARRAY[v_k], jsonb_build_array(
          coalesce((v_done -> v_k ->> 0)::numeric, 0) + (v_v ->> 0)::numeric, coalesce((v_done -> v_k ->> 1)::numeric, 0) + (v_v ->> 1)::numeric));
      END LOOP;
      -- F6.10 GUARD: cumulative per (section, code). A payment always; an application or a credit note once the invoice is
      -- settled in full, so what the rounding of earlier items or a later credit note left is declared too.
      IF v_cat = 'payment' OR (v_counts AND v_p >= v_ttc) THEN
        FOR v_k IN SELECT x FROM jsonb_object_keys(v_keys) x UNION SELECT x FROM jsonb_object_keys(v_done) x LOOP
          v_base := CASE WHEN v_ttc > 0 THEN round(least(v_p, v_ttc) * coalesce((v_keys -> v_k ->> 'base')::numeric, 0) / v_ttc, 2) ELSE 0 END
                    - coalesce((v_done -> v_k ->> 0)::numeric, 0);
          v_tax := CASE WHEN v_ttc > 0 THEN round(least(v_p, v_ttc) * coalesce((v_keys -> v_k ->> 'tax')::numeric, 0) / v_ttc, 2) ELSE 0 END
                   - coalesce((v_done -> v_k ->> 1)::numeric, 0);
          IF v_base <> 0 OR v_tax <> 0 THEN
            v_items := v_items || jsonb_build_object(v_k, jsonb_build_array(v_base, v_tax));
          END IF;
        END LOOP;
      END IF;
      IF v_cat = 'apply' AND v_regime = 'debits' THEN
        v_emit := true;
      END IF;
      v_comp := v_comp || jsonb_build_object(v_a.id::text, jsonb_build_object(
        'items', v_items, 'extra', v_extra, 'p', v_inc, 'payment', CASE WHEN v_cat = 'payment' THEN v_other.entry_id END,
        'counts', v_counts, 'emit', v_emit, 'cat', v_cat));
    END IF;

    -- A stored item keeps its figures.
    IF v_emit AND v_stored <> '{}'::jsonb THEN
      v_items := v_stored;
      v_comp := jsonb_set(v_comp, ARRAY[coalesce(v_a.unmatches_id, v_a.id)::text, 'items'],
                          CASE WHEN v_a.kind = 'match' THEN v_stored ELSE v_comp -> v_a.unmatches_id::text -> 'items' END);
    END IF;
    IF v_counts THEN
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_items) LOOP
        v_done := jsonb_set(v_done, ARRAY[v_k], jsonb_build_array(
          coalesce((v_done -> v_k ->> 0)::numeric, 0) + (v_v ->> 0)::numeric,
          coalesce((v_done -> v_k ->> 1)::numeric, 0) + (v_v ->> 1)::numeric));
      END LOOP;
    END IF;
    IF v_a.kind = 'unmatch' THEN
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_extra) LOOP
        v_done := jsonb_set(v_done, ARRAY[v_k], jsonb_build_array(
          coalesce((v_done -> v_k ->> 0)::numeric, 0) + (v_v ->> 0)::numeric, coalesce((v_done -> v_k ->> 1)::numeric, 0) + (v_v ->> 1)::numeric));
      END LOOP;
    END IF;
    IF v_emit THEN
      FOR v_k, v_v IN SELECT * FROM jsonb_each(v_items) LOOP
        RETURN NEXT ('allocation', NULL, v_a.id, invoice_items.entry_id,
                     CASE WHEN v_cat = 'payment' THEN coalesce((v_m ->> 'payment')::bigint, v_other.entry_id) END, v_party,
                     split_part(v_k, '|', 1), split_part(v_k, '|', 2), v_a.on_date, (v_v ->> 0)::numeric, (v_v ->> 1)::numeric,
                     coalesce((v_refused ->> v_k)::numeric, 0), 'counted', v_f.keys -> v_k ->> 'acc')::tva.candidate;
      END LOOP;
    END IF;
    v_m := NULL;
  END LOOP;
END
$$;

-- F6.17, F6.18, F6.19 (the status and refused tax of a deductible item paid by `payment_entry_id`)
CREATE FUNCTION tva.finish(c tva.candidate) RETURNS tva.candidate
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_jk   text;
  v_cash record;
BEGIN
  IF NOT tva.is_deductible(c.section) OR c.payment_entry_id IS NULL
     OR (c.source = 'allocation' AND EXISTS (SELECT 1 FROM inv.allocation u WHERE u.id = c.allocation_id AND u.kind = 'unmatch')) THEN
    RETURN c;
  END IF;
  SELECT j.kind INTO v_jk FROM core.entry e JOIN core.journal j ON j.code = e.journal_code WHERE e.id = c.payment_entry_id;
  IF c.source = 'allocation' AND v_jk IN ('bank', 'cash') AND NOT EXISTS (SELECT 1 FROM inv.payment p WHERE p.entry_id = c.payment_entry_id) THEN
    c.status := 'no_evidence';
  ELSIF v_jk = 'cash' AND c.tax > 0 THEN
    SELECT x.* INTO v_cash FROM tva.cash_allowance(c.payment_entry_id, c.party_id) x;
    IF v_cash.amount > v_cash.allowance THEN
      c.refused_tax := CASE v_cash.over_limit WHEN 'excess' THEN round(c.tax * (v_cash.amount - v_cash.allowance) / v_cash.amount, 2)
                            ELSE c.tax END;
    END IF;
  END IF;
  RETURN c;
END
$$;

-- F6.31 (every item not in a validated return and dated up to `period_to`, with its status; nothing is stored)
CREATE FUNCTION tva.candidates(period_to date) RETURNS SETOF tva.candidate
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_c   tva.candidate;
  v_e   bigint;
BEGIN
  -- Line items: F6.9 (sales under débits), F6.16 (no collective line), F6.14 (advances).
  FOR v_c IN
    SELECT 'line', l.id, NULL::bigint, e.id, CASE WHEN j.kind = 'cash' THEN e.id END, tva.cash_supplier(e.id), x.section, l.tax_code, e.entry_date,
           CASE WHEN tva.is_tva_account(l.account_no) THEN 0 ELSE x.amount END,
           CASE WHEN tva.is_tva_account(l.account_no) THEN x.amount ELSE 0 END, 0, 'counted',
           CASE WHEN tva.is_tva_account(l.account_no) THEN l.account_no END
      FROM core.entry e
      JOIN core.journal j ON j.code = e.journal_code
      JOIN core.entry_line l ON l.entry_id = e.id
      CROSS JOIN LATERAL (SELECT tva.section_of(l.account_no, l.tax_code) AS section) s
      CROSS JOIN LATERAL (SELECT s.section,
                                 CASE WHEN tva.is_deductible(s.section) THEN l.debit - l.credit ELSE l.credit - l.debit END AS amount) x
      CROSS JOIN LATERAL (SELECT tva.entry_kind(e.id) AS kind) k
     WHERE e.entry_date <= candidates.period_to AND l.tax_code IS NOT NULL AND x.section IS NOT NULL
       AND NOT tva.is_collective(l.account_no)
       AND (k.kind = 'plain' OR (k.kind = 'sale' AND NOT tva.is_deductible(x.section) AND tva.regime_on(tva.doc_date(e.id)) = 'debits'))
       AND (NOT tva.is_deductible(x.section)
            OR EXISTS (SELECT 1 FROM core.entry_line t WHERE t.entry_id = e.id AND t.tax_code = l.tax_code AND tva.is_tva_account(t.account_no)
                         AND tva.section_of(t.account_no, t.tax_code) = x.section AND t.debit - t.credit <> 0))
       AND NOT EXISTS (SELECT 1 FROM tva.return_item r WHERE r.entry_line_id = l.id AND r.section = x.section)
     ORDER BY e.entry_date, l.id LOOP
    RETURN NEXT tva.finish(v_c);
  END LOOP;
  FOR v_c IN
    SELECT 'line', l.id, NULL::bigint, e.id, NULL::bigint, l.party_id, a.section, a.tax_code, e.entry_date, a.base, a.tax, 0, 'counted',
           NULL::text
      FROM core.entry e
      JOIN core.entry_line l ON l.entry_id = e.id
      CROSS JOIN LATERAL tva.advance_tax(l.id) a
     WHERE e.entry_date <= candidates.period_to AND left(l.account_no, 4) = '4421' AND l.tax_code IS NOT NULL
       AND tva.entry_kind(e.id) = 'advance' AND a.section IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM tva.return_item r WHERE r.entry_line_id = l.id AND r.section = a.section)
     ORDER BY e.entry_date, l.id LOOP
    RETURN NEXT v_c;
  END LOOP;

  -- Allocation items (F6.10–F6.15), with their status (F6.19, F6.20) and refused tax (F6.17, F6.18).
  FOR v_e IN
    SELECT DISTINCT l.entry_id FROM inv.allocation a JOIN core.entry_line l ON l.id IN (a.debit_line_id, a.credit_line_id)
     WHERE tva.is_collective(l.account_no) ORDER BY 1 LOOP
    FOR v_c IN SELECT x.* FROM tva.invoice_items(v_e) x LOOP
      CONTINUE WHEN v_c.item_date > candidates.period_to
                 OR EXISTS (SELECT 1 FROM tva.return_item r WHERE r.allocation_id = v_c.allocation_id
                              AND r.section = v_c.section AND r.tax_code = v_c.tax_code);
      RETURN NEXT tva.finish(v_c);
    END LOOP;
  END LOOP;
END
$$;

-- F6.20, F6.29: the candidates of a return, with `late` and expired items.
CREATE FUNCTION tva.return_candidates(period_from date, period_to date)
  RETURNS TABLE (source text, entry_line_id bigint, allocation_id bigint, entry_id bigint, payment_entry_id bigint, party_id uuid,
                 section text, tax_code text, item_date date, base numeric, tax numeric, refused_tax numeric, late boolean, status text,
                 account_no text)
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
BEGIN ATOMIC
  SELECT c.source, c.entry_line_id, c.allocation_id, c.entry_id, c.payment_entry_id, c.party_id, c.section, c.tax_code,
         c.item_date, c.base, c.tax, c.refused_tax, c.item_date < return_candidates.period_from,
         -- F6.20 (from the payment's month; a deduction, its base line too)
         CASE WHEN c.status = 'counted' AND tva.is_deductible(c.section) AND (c.tax > 0 OR (c.tax = 0 AND c.base > 0))
                   AND return_candidates.period_to > (date_trunc('month', coalesce((SELECT e.entry_date FROM core.entry e WHERE e.id = c.payment_entry_id),
                                                                                    c.item_date)) + interval '13 months - 1 day')::date
              THEN 'expired' ELSE c.status END, c.account_no
    FROM tva.candidates(return_candidates.period_to) c;
END;

-- ---------------------------------------------------------------- figures and settlement (F6.23, F6.33)

-- F6.23 (the new credit of the validated return just before a period, from its settlement entry)
CREATE FUNCTION tva.credit_before(period_from date) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN coalesce((
    SELECT sum(l.debit) FROM tva.lock k JOIN tva.return r ON r.id = k.return_id
      JOIN core.entry e ON e.draft_id = r.draft_id JOIN core.entry_line l ON l.entry_id = e.id
     WHERE k.period_to = credit_before.period_from - 1 AND tva.role_of(l.account_no) = 'credit'), 0);

-- The figures of a period from its candidates: what a settlement for it would hold.
CREATE FUNCTION tva.figures(period_from date, period_to date,
                            OUT collected numeric, OUT deductible_goods numeric, OUT deductible_assets numeric,
                            OUT credit_in numeric, OUT due numeric, OUT new_credit numeric, OUT accounts jsonb)
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_net numeric;
BEGIN
  -- F6.33 (per section, the amount on each TVA account)
  SELECT coalesce(jsonb_agg(jsonb_build_object('section', a.section, 'account_no', a.acc, 'amount', a.amt) ORDER BY a.section, a.acc), '[]'::jsonb)
    INTO accounts
    FROM (SELECT c.section, coalesce(c.account_no, tva.role_account(c.section)) AS acc,
                 sum(CASE WHEN c.section = 'collected' THEN c.tax ELSE c.tax - c.refused_tax END) AS amt
            FROM tva.return_candidates(figures.period_from, figures.period_to) c
           WHERE c.status = 'counted' AND c.section IN ('collected', 'deductible_goods', 'deductible_assets')
           GROUP BY 1, 2) a
   WHERE a.amt <> 0;
  SELECT coalesce(sum(c.tax) FILTER (WHERE c.section = 'collected'), 0),
         coalesce(sum(c.tax - c.refused_tax) FILTER (WHERE c.section = 'deductible_goods'), 0),
         coalesce(sum(c.tax - c.refused_tax) FILTER (WHERE c.section = 'deductible_assets'), 0)
    INTO collected, deductible_goods, deductible_assets
    FROM tva.return_candidates(figures.period_from, figures.period_to) c WHERE c.status = 'counted';
  credit_in := tva.credit_before(figures.period_from);
  -- F6.23
  v_net := collected - deductible_goods - deductible_assets - credit_in;
  due := greatest(v_net, 0);
  new_credit := greatest(-v_net, 0);
END
$$;

-- F6.33 (settlement lines; one per TVA account; a negative figure flips its line's side; zero lines are left out)
CREATE FUNCTION tva.settlement_lines(f record) RETURNS jsonb
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_out jsonb := '[]'::jsonb;
  v_l   record;
BEGIN
  FOR v_l IN
    SELECT * FROM (
      SELECT CASE a ->> 'section' WHEN 'collected' THEN 1 WHEN 'deductible_goods' THEN 2 ELSE 3 END AS n, a ->> 'account_no' AS acc,
             CASE a ->> 'section' WHEN 'collected' THEN 'TVA collected' WHEN 'deductible_goods' THEN 'TVA deductible on goods and services'
                  ELSE 'TVA deductible on fixed assets' END AS label,
             CASE WHEN a ->> 'section' = 'collected' THEN 1 ELSE -1 END * (a ->> 'amount')::numeric AS amt
        FROM jsonb_array_elements(f.accounts) a
      UNION ALL VALUES
        (4, tva.role_account('credit'), 'TVA credit carried in', -f.credit_in),
        (5, tva.role_account('due'), 'TVA due', -f.due),
        (6, tva.role_account('credit'), 'New TVA credit', f.new_credit)) x
    WHERE x.amt <> 0 ORDER BY x.n, x.acc LOOP
    v_out := v_out || jsonb_build_array(jsonb_build_object('account_no', v_l.acc, 'label', v_l.label,
               'debit', greatest(v_l.amt, 0), 'credit', greatest(-v_l.amt, 0)));
  END LOOP;
  RETURN v_out;
END
$$;

-- F6.41, F6.37: a line `tva_lock_wall` would refuse on this date: the lock, else null.
CREATE FUNCTION tva.lock_on(account_no text, tax_code text, on_date date) RETURNS tva.lock
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (SELECT k FROM tva.lock k
           WHERE (lock_on.tax_code IS NOT NULL OR tva.is_tva_account(lock_on.account_no))
             AND lock_on.on_date BETWEEN k.period_from AND k.period_to
           ORDER BY k.period_from LIMIT 1);

CREATE FUNCTION tva.locked_message(k tva.lock) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN format('TVA for period %s is filed; date it in the current period', tva.fmt_period(k.period_from, k.period_to));

-- F6.36, F6.59: store a return's counted items and its lock. Called under the exclusive lock of F6.39.
CREATE FUNCTION tva.store(return_id uuid) RETURNS void
  LANGUAGE plpgsql
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_r tva.return;
BEGIN
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = store.return_id;
  INSERT INTO tva.return_item (return_id, source, entry_line_id, allocation_id, section, tax_code, item_date, base, tax, refused_tax, late)
  SELECT v_r.id, c.source, c.entry_line_id, c.allocation_id, c.section, c.tax_code, c.item_date, c.base, c.tax, c.refused_tax, c.late
    FROM tva.return_candidates(v_r.period_from, v_r.period_to) c WHERE c.status = 'counted';
  INSERT INTO tva.lock (return_id, period_from, period_to) VALUES (v_r.id, v_r.period_from, v_r.period_to);
END
$$;

-- F6.30 (under encaissements: payments with an open amount on 3421, 4411 or 4481 dated in the period)
CREATE FUNCTION tva.unmatched_payments(period_from date, period_to date) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object('line_id', l.id, 'ref', e.ref, 'date', e.entry_date, 'account_no', l.account_no,
                                                 'party', p.name, 'open_amount', x.open_amount) ORDER BY e.entry_date, l.id), '[]'::jsonb)
      FROM core.entry e JOIN core.journal j ON j.code = e.journal_code AND j.kind IN ('bank', 'cash')
      JOIN core.entry_line l ON l.entry_id = e.id AND left(l.account_no, 4) IN ('3421', '4411', '4481')
      JOIN core.party p ON p.id = l.party_id
      CROSS JOIN LATERAL (SELECT l.debit + l.credit - coalesce((
          SELECT sum(a.amount) FROM inv.allocation a WHERE a.kind = 'match' AND l.id IN (a.debit_line_id, a.credit_line_id)
             AND NOT EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = a.id)), 0) AS open_amount) x
     WHERE e.entry_date BETWEEN unmatched_payments.period_from AND unmatched_payments.period_to AND x.open_amount > 0
       AND tva.regime_on(e.entry_date) = 'encaissements'
       AND e.reverses_entry_id IS NULL AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id));

-- A return's settlement draft from its candidates (F6.32), or none for a nil return, stored at once (F6.59).
CREATE FUNCTION tva.build(return_id uuid) RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_aud   text := current_setting('sync.audited', true);
  v_r     tva.return;
  v_f     record;
  v_lines jsonb;
  v_d     uuid;
  v_nc    jsonb;
BEGIN
  -- F6.59, F6.39 GUARD (before the figures: a nil return is stored from them, so no TVA line or match may come in between)
  PERFORM pg_advisory_xact_lock(hashtext('tva'));
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = build.return_id;
  SELECT coalesce(jsonb_agg(jsonb_build_object('status', c.status, 'section', c.section, 'tax_code', c.tax_code, 'item_date', c.item_date,
                                               'base', c.base, 'tax', c.tax, 'entry_id', c.entry_id, 'payment_entry_id', c.payment_entry_id,
                                               'allocation_id', c.allocation_id) ORDER BY c.item_date, c.entry_id), '[]'::jsonb)
    INTO v_nc FROM tva.return_candidates(v_r.period_from, v_r.period_to) c WHERE c.status <> 'counted';
  SELECT x.* INTO v_f FROM tva.figures(v_r.period_from, v_r.period_to) x;
  v_lines := tva.settlement_lines(v_f);
  IF jsonb_array_length(v_lines) = 0 THEN
    UPDATE tva.return x SET draft_id = NULL WHERE x.id = v_r.id;
    PERFORM tva.store(v_r.id);
  ELSE
    PERFORM set_config('sync.audited', 'on', true);
    v_d := core.draft_create_lines('OD', v_r.period_to, 'TVA return ' || tva.fmt_period(v_r.period_from, v_r.period_to),
             'TVA-' || to_char(v_r.period_from, 'YYYY-MM') || CASE WHEN v_r.period_to > tva.month_end(v_r.period_from)
                                                                 THEN '-' || to_char(v_r.period_to, 'MM') ELSE '' END,
             NULL, v_lines, jsonb_build_object('return_id', v_r.id, 'kind', 'settlement'));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    UPDATE tva.return x SET draft_id = v_d WHERE x.id = v_r.id;
  END IF;
  RETURN jsonb_build_object('return_id', v_r.id, 'draft_id', v_d, 'figures', to_jsonb(v_f),
    'warnings', jsonb_build_object(
      'unmatched_payments', tva.unmatched_payments(v_r.period_from, v_r.period_to),
      'no_evidence', (SELECT count(*) FROM jsonb_array_elements(v_nc) x WHERE x ->> 'status' = 'no_evidence'),
      'expired', (SELECT count(*) FROM jsonb_array_elements(v_nc) x WHERE x ->> 'status' = 'expired'),
      -- F6.29 (listed here: a nil return is validated at once, and never stores them)
      'not_counted', v_nc));
END
$$;

-- A return is validated once its lock exists.
CREATE FUNCTION tva.is_validated(return_id uuid) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN EXISTS (SELECT 1 FROM tva.lock k WHERE k.return_id = is_validated.return_id);

-- ---------------------------------------------------------------- settings (finance manager)

-- F6.52, F6.1, F6.2, F6.3
CREATE FUNCTION tva.setting_add(valid_from date, regime text, periodicity text, option_declared_on date DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_last  core.fiscal_year;
  v_year  date;
  v_prev  core.fiscal_year;
  v_next  tva.setting;
BEGIN
  PERFORM core.me_as('finance_manager');
  PERFORM pg_advisory_xact_lock(hashtext('tva_setting'));
  -- F6.1
  IF setting_add.valid_from IS NULL OR setting_add.valid_from <> date_trunc('month', setting_add.valid_from)
     OR setting_add.valid_from <= core.today() THEN
    PERFORM tva.raise('SYNC-TVA-05', 'Setting changes apply from a future month start (periodicity: a year start)');
  END IF;
  IF EXISTS (SELECT 1 FROM tva.setting s WHERE s.valid_from = setting_add.valid_from) THEN
    PERFORM tva.raise('SYNC-REF-02', 'Already exists');
  END IF;
  IF setting_add.regime NOT IN ('encaissements', 'debits') OR setting_add.periodicity NOT IN ('monthly', 'quarterly') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'regime is encaissements or debits; periodicity monthly or quarterly';
  END IF;
  -- F6.2
  IF setting_add.regime = 'debits' AND (setting_add.option_declared_on IS NULL OR setting_add.option_declared_on > core.today()) THEN
    PERFORM tva.raise('SYNC-TVA-11', 'The débits option needs its declaration date, on or before today');
  END IF;
  -- F6.3 (fiscal year starts: the existing years', and the next one's, the day after the latest ends)
  SELECT y.* INTO v_last FROM core.fiscal_year y ORDER BY y.ends_on DESC LIMIT 1;
  SELECT s INTO v_year FROM (SELECT y.starts_on AS s FROM core.fiscal_year y UNION SELECT v_last.ends_on + 1) x
   WHERE x.s IS NOT NULL AND setting_add.valid_from = CASE WHEN extract(day FROM x.s) = 1 THEN x.s
                                                           ELSE (date_trunc('month', x.s) + interval '1 month')::date END;
  IF setting_add.periodicity <> coalesce((SELECT s.periodicity FROM tva.setting s WHERE s.valid_from < setting_add.valid_from
                                            ORDER BY s.valid_from DESC LIMIT 1), 'monthly') AND v_year IS NULL THEN
    PERFORM tva.raise('SYNC-TVA-05', 'Setting changes apply from a future month start (periodicity: a year start)');
  END IF;
  -- nor may it make the row after it a change off a year start
  SELECT x.* INTO v_next FROM tva.setting x WHERE x.valid_from > setting_add.valid_from ORDER BY x.valid_from LIMIT 1;
  IF v_next.periodicity IS DISTINCT FROM setting_add.periodicity AND v_next.valid_from IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM (SELECT y.starts_on AS s FROM core.fiscal_year y UNION SELECT v_last.ends_on + 1) x
                      WHERE x.s IS NOT NULL AND v_next.valid_from = CASE WHEN extract(day FROM x.s) = 1 THEN x.s
                                                                         ELSE (date_trunc('month', x.s) + interval '1 month')::date END) THEN
    PERFORM tva.raise('SYNC-TVA-05', 'Setting changes apply from a future month start (periodicity: a year start)');
  END IF;
  IF setting_add.periodicity = 'quarterly' THEN
    SELECT y.* INTO v_prev FROM core.fiscal_year y
     WHERE y.ends_on < setting_add.valid_from
       AND y.ends_on + 1 <= (SELECT max(z.starts_on) FROM (SELECT f.starts_on FROM core.fiscal_year f UNION SELECT v_last.ends_on + 1) z
                              WHERE z.starts_on <= setting_add.valid_from)
     ORDER BY y.ends_on DESC LIMIT 1;
    IF v_prev.id IS NOT NULL AND tva.taxable_sales(v_prev.starts_on, v_prev.ends_on) >= 1000000 THEN
      PERFORM tva.raise('SYNC-TVA-06', 'Sales reached 1 000 000 MAD last year: returns must be monthly');
    END IF;
  END IF;
  INSERT INTO tva.setting (valid_from, regime, periodicity, option_declared_on)
  VALUES (setting_add.valid_from, setting_add.regime, setting_add.periodicity,
          CASE WHEN setting_add.regime = 'debits' THEN setting_add.option_declared_on END);
  PERFORM core.audit('rule', 'tva_setting_add', 'tva_setting', setting_add.valid_from::text, NULL,
                     (SELECT to_jsonb(s) FROM tva.setting s WHERE s.valid_from = setting_add.valid_from), NULL);
END
$$;

-- F6.53, F6.4
CREATE FUNCTION tva.deadline_rule_add(valid_from date, months_after smallint, day_of_month smallint DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  IF EXISTS (SELECT 1 FROM tva.deadline_rule r WHERE r.valid_from = deadline_rule_add.valid_from) THEN
    PERFORM tva.raise('SYNC-REF-02', 'Already exists');
  END IF;
  INSERT INTO tva.deadline_rule (valid_from, months_after, day_of_month)
  VALUES (deadline_rule_add.valid_from, deadline_rule_add.months_after, deadline_rule_add.day_of_month);
  PERFORM core.audit('rule', 'tva_deadline_rule_add', 'tva_deadline_rule', deadline_rule_add.valid_from::text, NULL,
                     (SELECT to_jsonb(r) FROM tva.deadline_rule r WHERE r.valid_from = deadline_rule_add.valid_from), NULL);
END
$$;

-- F6.53, F6.5
CREATE FUNCTION tva.cash_limit_add(valid_from date, per_day numeric, per_month numeric, over_limit text DEFAULT 'whole') RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  IF EXISTS (SELECT 1 FROM tva.cash_limit r WHERE r.valid_from = cash_limit_add.valid_from) THEN
    PERFORM tva.raise('SYNC-REF-02', 'Already exists');
  END IF;
  INSERT INTO tva.cash_limit (valid_from, per_day, per_month, over_limit)
  VALUES (cash_limit_add.valid_from, cash_limit_add.per_day, cash_limit_add.per_month, cash_limit_add.over_limit);
  PERFORM core.audit('rule', 'tva_cash_limit_add', 'tva_cash_limit', cash_limit_add.valid_from::text, NULL,
                     (SELECT to_jsonb(r) FROM tva.cash_limit r WHERE r.valid_from = cash_limit_add.valid_from), NULL);
END
$$;

-- F6.53, F6.6
CREATE FUNCTION tva.nondeductible_prefix_add(account_prefix text, valid_from date, label text) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  IF EXISTS (SELECT 1 FROM tva.nondeductible_prefix r WHERE r.account_prefix = nondeductible_prefix_add.account_prefix) THEN
    PERFORM tva.raise('SYNC-REF-02', 'Already exists');
  END IF;
  INSERT INTO tva.nondeductible_prefix (account_prefix, valid_from, label)
  VALUES (nondeductible_prefix_add.account_prefix, nondeductible_prefix_add.valid_from, btrim(nondeductible_prefix_add.label));
  PERFORM core.audit('rule', 'tva_nondeductible_prefix_add', 'tva_nondeductible_prefix', nondeductible_prefix_add.account_prefix, NULL,
                     (SELECT to_jsonb(r) FROM tva.nondeductible_prefix r WHERE r.account_prefix = nondeductible_prefix_add.account_prefix), NULL);
END
$$;

-- ---------------------------------------------------------------- returns (accountant)

-- F6.54, F6.27, F6.28, F6.32, F6.59
CREATE FUNCTION tva.prepare(period_from date, period_to date) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p    record;
  v_r    tva.return;
  v_last tva.return;
  v_next record;
  v_st   core.draft_status;
  v_out  jsonb;
  v_me   uuid;
BEGIN
  v_me := core.me_as('accountant');
  -- F6.27
  SELECT x.* INTO v_p FROM tva.period_of(prepare.period_from) x;
  IF prepare.period_from IS NULL OR prepare.period_to IS NULL OR (v_p.period_from, v_p.period_to) <> (prepare.period_from, prepare.period_to)
     OR prepare.period_to >= core.today() THEN
    PERFORM tva.raise('SYNC-TVA-08', 'Prepare a whole month or quarter of the settings in force, once it is over');
  END IF;
  -- F6.28 (one prepare at a time)
  PERFORM pg_advisory_xact_lock(hashtext('tva_return'));
  SELECT x.* INTO v_r FROM tva.return x WHERE x.period_from = prepare.period_from AND x.period_to = prepare.period_to;
  IF v_r.id IS NOT NULL THEN
    SELECT d.status INTO v_st FROM core.draft_entry d WHERE d.id = v_r.draft_id;
    IF v_st IS DISTINCT FROM 'discarded' OR tva.is_validated(v_r.id) THEN
      PERFORM tva.raise('SYNC-TVA-04', format('A return for this period already exists (%s)', tva.fmt_period(v_r.period_from, v_r.period_to)));
    END IF;
    -- F6.28, F6.54 (R.4: the return stays its maker's)
    IF (SELECT d.created_by FROM core.draft_entry d WHERE d.id = v_r.draft_id) <> v_me THEN
      PERFORM tva.raise('SYNC-PERM-01', 'Not allowed for your role');
    END IF;
  ELSE
    SELECT x.* INTO v_last FROM tva.return x ORDER BY x.period_to DESC LIMIT 1;
    IF v_last.id IS NOT NULL THEN
      SELECT x.* INTO v_next FROM tva.period_of(v_last.period_to + 1) x;
      IF prepare.period_from <> v_last.period_to + 1 OR NOT tva.is_validated(v_last.id) THEN
        PERFORM tva.raise('SYNC-TVA-13', format('Returns go in period order: %s comes next',
          CASE WHEN tva.is_validated(v_last.id) THEN tva.fmt_period(v_next.period_from, v_next.period_to)
               ELSE 'validating ' || tva.fmt_period(v_last.period_from, v_last.period_to) END));
      END IF;
    END IF;
    INSERT INTO tva.return (period_from, period_to) VALUES (prepare.period_from, prepare.period_to) RETURNING * INTO v_r;
  END IF;
  v_out := tva.build(v_r.id);
  PERFORM core.audit('plugin', 'tva_prepare', 'tva_return', v_r.id::text, NULL, v_out - 'warnings', NULL);
  RETURN v_out::json;
END
$$;

-- F6.54, F6.34
CREATE FUNCTION tva.refresh(return_id uuid) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me  uuid;
  v_r   tva.return;
  v_d   core.draft_entry;
  v_out jsonb;
BEGIN
  v_me := core.me_as('accountant');
  PERFORM pg_advisory_xact_lock(hashtext('tva_return'));
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = refresh.return_id;
  IF v_r.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such return';
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = v_r.draft_id;
  IF v_d.id IS NULL OR v_d.status NOT IN ('draft', 'rejected') THEN
    PERFORM tva.raise('SYNC-ECR-10', 'Wrong state for this action (e.g. already validated)');
  END IF;
  IF v_d.created_by <> v_me THEN
    PERFORM tva.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  -- F6.39 GUARD (before the discard takes the audit chain, as a validation takes this lock before its own)
  PERFORM pg_advisory_xact_lock(hashtext('tva'));
  PERFORM core.draft_discard(v_d.id, 'TVA return refreshed');
  v_out := tva.build(v_r.id);
  PERFORM core.audit('plugin', 'tva_refresh', 'tva_return', v_r.id::text, jsonb_build_object('draft_id', v_d.id), v_out - 'warnings', NULL);
  RETURN v_out::json;
END
$$;

-- F6.57, F6.46
CREATE FUNCTION tva.record_filing(return_id uuid, filed_on date, receipt_ref text) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_r tva.return;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = record_filing.return_id;
  IF v_r.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such return';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('tva_return:' || v_r.id));
  IF NOT tva.is_validated(v_r.id) THEN
    PERFORM tva.raise('SYNC-TVA-09', 'Validate the return first');
  END IF;
  IF record_filing.filed_on IS NULL OR record_filing.filed_on > core.today() THEN
    PERFORM tva.raise('SYNC-TVA-10', 'Filing date can''t be in the future');
  END IF;
  IF coalesce(btrim(record_filing.receipt_ref), '') = '' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The receipt number is required';
  END IF;
  IF EXISTS (SELECT 1 FROM tva.filing f WHERE f.return_id = v_r.id) THEN
    PERFORM tva.raise('SYNC-TVA-12', 'This return already has its filing, or needs none');
  END IF;
  INSERT INTO tva.filing (return_id, filed_on, receipt_ref) VALUES (v_r.id, record_filing.filed_on, btrim(record_filing.receipt_ref));
  PERFORM core.audit('plugin', 'tva_filing', 'tva_return', v_r.id::text, NULL,
                     (SELECT to_jsonb(f) FROM tva.filing f WHERE f.return_id = v_r.id), NULL);
END
$$;

-- The figures of a validated return, from its settlement entry (a nil return: zeros).
CREATE FUNCTION tva.posted_figures(return_id uuid,
                                   OUT collected numeric, OUT deductible_goods numeric, OUT deductible_assets numeric,
                                   OUT credit_in numeric, OUT due numeric, OUT new_credit numeric)
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
BEGIN ATOMIC
  SELECT coalesce(sum(l.debit - l.credit) FILTER (WHERE tva.role_of(l.account_no) = 'collected'), 0),
         coalesce(sum(l.credit - l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'deductible_goods'), 0),
         coalesce(sum(l.credit - l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'deductible_assets'), 0),
         coalesce(sum(l.credit) FILTER (WHERE tva.role_of(l.account_no) = 'credit'), 0),
         coalesce(sum(l.credit - l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'due'), 0),
         coalesce(sum(l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'credit'), 0)
    FROM tva.return r LEFT JOIN core.entry e ON e.draft_id = r.draft_id LEFT JOIN core.entry_line l ON l.entry_id = e.id
   WHERE r.id = posted_figures.return_id;
END;

-- Posted payments of a return (F6.47, F6.48): total paid, and the date the TVA due was paid in full.
CREATE FUNCTION tva.paid(return_id uuid, due numeric, OUT paid numeric, OUT paid_on date)
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
BEGIN ATOMIC
  WITH p AS (
    SELECT e.entry_date, sum(l.debit - l.credit) OVER (ORDER BY e.entry_date, e.id) AS cum
      FROM core.entry e JOIN core.entry_line l ON l.entry_id = e.id AND tva.role_of(l.account_no) = 'due'
     WHERE e.meta -> 'tva' ->> 'return_id' = paid.return_id::text AND e.meta -> 'tva' ->> 'kind' = 'payment'
       AND e.reverses_entry_id IS NULL AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id))
  SELECT coalesce(max(p.cum), 0), min(p.entry_date) FILTER (WHERE paid.due > 0 AND p.cum >= paid.due) FROM p;
END;

-- A live or posted draft of a return of this kind (payment, nonded).
CREATE FUNCTION tva.has_draft(return_id uuid, kind text) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.draft_entry d
                  WHERE d.meta -> 'tva' ->> 'return_id' = has_draft.return_id::text AND d.meta -> 'tva' ->> 'kind' = has_draft.kind
                    AND d.status IN ('draft', 'submitted', 'rejected', 'posted'));

-- F6.55, F6.47
CREATE FUNCTION tva.payment_draft(return_id uuid, journal text) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_r   tva.return;
  v_f   record;
  v_d   uuid;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = payment_draft.return_id;
  IF v_r.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such return';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('tva_return:' || v_r.id));
  IF NOT EXISTS (SELECT 1 FROM tva.filing f WHERE f.return_id = v_r.id) THEN
    PERFORM tva.raise('SYNC-TVA-07', 'Record the filing first (date and receipt)');
  END IF;
  SELECT x.* INTO v_f FROM tva.posted_figures(v_r.id) x;
  IF v_f.due <= 0 OR tva.has_draft(v_r.id, 'payment') THEN
    PERFORM tva.raise('SYNC-TVA-12', 'This return already has its payment draft, or needs none');
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  v_d := core.draft_from_template('TVA_PAY', jsonb_strip_nulls(jsonb_build_object('date', core.today(), 'journal', payment_draft.journal,
           'amount', v_f.due, 'label', 'TVA payment ' || tva.fmt_period(v_r.period_from, v_r.period_to),
           'piece_ref', (SELECT f.receipt_ref FROM tva.filing f WHERE f.return_id = v_r.id))));
  PERFORM core.draft_set_meta(v_d, jsonb_build_object('return_id', v_r.id, 'kind', 'payment'));
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_d;
END
$$;

-- F6.56, F6.18
CREATE FUNCTION tva.nonded_draft(return_id uuid, account_no text) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  v_r      tva.return;
  v_goods  numeric;
  v_assets numeric;
  v_d      uuid;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = nonded_draft.return_id;
  IF v_r.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such return';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('tva_return:' || v_r.id));
  IF NOT tva.is_validated(v_r.id) THEN
    PERFORM tva.raise('SYNC-TVA-09', 'Validate the return first');
  END IF;
  SELECT coalesce(sum(i.refused_tax) FILTER (WHERE i.section = 'deductible_goods'), 0),
         coalesce(sum(i.refused_tax) FILTER (WHERE i.section = 'deductible_assets'), 0)
    INTO v_goods, v_assets FROM tva.return_item i WHERE i.return_id = v_r.id;
  IF (v_goods = 0 AND v_assets = 0) OR tva.has_draft(v_r.id, 'nonded') THEN
    PERFORM tva.raise('SYNC-TVA-12', 'This return already has its non-deductible TVA draft, or needs none');
  END IF;
  IF nonded_draft.account_no IS NULL OR nonded_draft.account_no NOT LIKE '6%' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The expense account is under 6';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  v_d := core.draft_create_lines('OD', core.today(), 'Non-deductible TVA ' || tva.fmt_period(v_r.period_from, v_r.period_to),
           'TVA-ND-' || to_char(v_r.period_from, 'YYYY-MM'), NULL,
           (SELECT jsonb_agg(x.l ORDER BY x.n) FROM (VALUES
              (1, jsonb_build_object('account_no', nonded_draft.account_no, 'debit', greatest(v_goods + v_assets, 0),
                                     'credit', greatest(-(v_goods + v_assets), 0)), v_goods + v_assets <> 0),
              -- a negative refused tax (an unmatch, F6.18) is given back on the other side
              (2, jsonb_build_object('account_no', '34552', 'debit', greatest(-v_goods, 0), 'credit', greatest(v_goods, 0)), v_goods <> 0),
              (3, jsonb_build_object('account_no', '34551', 'debit', greatest(-v_assets, 0), 'credit', greatest(v_assets, 0)), v_assets <> 0)) x(n, l, keep)
             WHERE x.keep),
           jsonb_build_object('return_id', v_r.id, 'kind', 'nonded'));
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_d;
END
$$;

-- ---------------------------------------------------------------- the wall, the reaction, the checks

-- F6.37, F6.38, F6.39 (stud 5)
CREATE FUNCTION tva.t_lock_wall() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_k tva.lock;
BEGIN
  IF NEW.tax_code IS NULL AND NOT tva.is_tva_account(NEW.account_no) THEN
    RETURN NEW;
  END IF;
  -- F6.39 GUARD
  PERFORM pg_advisory_xact_lock_shared(hashtext('tva'));
  v_k := tva.lock_on(NEW.account_no, NEW.tax_code, (SELECT e.entry_date FROM core.entry e WHERE e.id = NEW.entry_id));
  IF v_k.return_id IS NOT NULL THEN
    PERFORM tva.raise('SYNC-TVA-01', tva.locked_message(v_k));
  END IF;
  RETURN NEW;
END
$$;

-- C16.5, F6.36 (stud 4, the reaction m_30_tva)
CREATE FUNCTION tva.t_reaction() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
DECLARE
  m       jsonb := NEW.meta -> 'tva';
  v_r     tva.return;
  v_f     record;
  v_diff  boolean;
BEGIN
  IF m IS NULL OR jsonb_typeof(m) <> 'object' OR m ->> 'kind' IS DISTINCT FROM 'settlement' THEN
    RETURN NULL;
  END IF;
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = (m ->> 'return_id')::uuid AND x.draft_id = NEW.draft_id;
  IF v_r.id IS NULL OR tva.is_validated(v_r.id) THEN
    RAISE EXCEPTION 'meta.tva.return_id does not name the return of this settlement';
  END IF;
  -- F6.39 (already held since the check in mode approve)
  PERFORM pg_advisory_xact_lock(hashtext('tva'));
  SELECT x.* INTO v_f FROM tva.figures(v_r.period_from, v_r.period_to) x;
  SELECT EXISTS (
           (SELECT l.account_no, l.debit, l.credit FROM core.entry_line l WHERE l.entry_id = NEW.id
            EXCEPT ALL
            SELECT x ->> 'account_no', (x ->> 'debit')::numeric, (x ->> 'credit')::numeric FROM jsonb_array_elements(tva.settlement_lines(v_f)) x)
           UNION ALL
           (SELECT x ->> 'account_no', (x ->> 'debit')::numeric, (x ->> 'credit')::numeric FROM jsonb_array_elements(tva.settlement_lines(v_f)) x
            EXCEPT ALL
            SELECT l.account_no, l.debit, l.credit FROM core.entry_line l WHERE l.entry_id = NEW.id))
    INTO v_diff;
  -- F6.32, F6.33 (its journal, date and lines without codes, as prepared)
  IF v_diff OR NEW.journal_code <> 'OD' OR NEW.entry_date <> v_r.period_to
     OR EXISTS (SELECT 1 FROM core.entry_line l WHERE l.entry_id = NEW.id AND l.tax_code IS NOT NULL) THEN
    PERFORM tva.raise('SYNC-TVA-03', 'TVA figures changed since prepared; refresh the return');
  END IF;
  PERFORM tva.store(v_r.id);
  RETURN NULL;
END
$$;

-- F4.67 (listed in mode submit; raised with its own code in mode approve)
CREATE FUNCTION tva.emit(check_mode text, code text, msg text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql
  SET search_path = tva, pg_temp
AS $$
BEGIN
  IF check_mode = 'approve' THEN
    PERFORM tva.raise(code, msg);
  END IF;
  RETURN QUERY SELECT 'block'::text, msg || ' (' || code || ')';
END
$$;

-- F6.40 (stud 6)
CREATE FUNCTION tva.check_codes(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d   core.draft_entry;
  v_msg text;
BEGIN
  PERFORM core.me();
  IF check_codes.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_codes.draft_id;
  -- drafts made by tva, opening entries (classes 1 to 5 balances) and reversals (lines of a validated entry) excepted
  IF v_d.meta ? 'tva' OR v_d.journal_code = 'AN' OR v_d.reverses_entry_id IS NOT NULL THEN
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND l.tax_code IS NULL AND tva.is_tva_account(l.account_no)) THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-TVA-02', 'TVA line needs a TVA code') x;
  END IF;
  -- F6.24 (the deduction is decided when the lines are made: none taken, none given back)
  IF EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND tva.role_of(l.account_no) IN ('deductible_goods', 'deductible_assets'))
     AND EXISTS (SELECT 1 FROM core.draft_line l JOIN core.party p ON p.id = l.party_id WHERE l.draft_id = v_d.id AND p.ice IS NULL) THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-TVA-14', 'A supplier without ICE gives no TVA deduction') x;
  END IF;
  -- F6.14, C6.8 (a taxable code needs its rate on the entry date)
  SELECT format('No TVA rate %s on date %s', l.tax_code, core.fmt_date(v_d.entry_date)) INTO v_msg
    FROM core.draft_line l JOIN core.tva_code c ON c.code = l.tax_code
   WHERE l.draft_id = v_d.id AND c.treatment = 'taxable' AND tva.rate_on(l.tax_code, v_d.entry_date) IS NULL
   ORDER BY l.line_no LIMIT 1;
  IF v_msg IS NOT NULL THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-RULE-01', v_msg) x;
  END IF;
  -- F6.9, F6.12 (one side of TVA per entry: a sale and a purchase together would be neither)
  IF EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND l.tax_code IS NOT NULL AND NOT tva.is_collective(l.account_no))
     AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND left(l.account_no, 4) = '3421')
     AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND left(l.account_no, 4) IN ('4411', '4481')) THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-TVA-15',
      'One entry holds one side of TVA: split the sale and the purchase') x;
  END IF;
END
$$;

-- F6.41, F6.39 (stud 6)
CREATE FUNCTION tva.check_locked(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d core.draft_entry;
  v_k tva.lock;
BEGIN
  PERFORM core.me();
  IF check_locked.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_locked.draft_id;
  -- F6.39 GUARD: a settlement takes the lock exclusive before any of its lines is inserted; any other draft with a line
  -- the wall reads takes it shared before it is numbered, so a settlement and it never wait on each other's journal counter.
  IF check_locked.mode = 'approve' AND v_d.meta -> 'tva' ->> 'kind' = 'settlement' THEN
    PERFORM pg_advisory_xact_lock(hashtext('tva'));
  ELSIF check_locked.mode = 'approve'
        AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND (l.tax_code IS NOT NULL OR tva.is_tva_account(l.account_no))) THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('tva'));
  END IF;
  SELECT k.* INTO v_k FROM core.draft_line l CROSS JOIN LATERAL tva.lock_on(l.account_no, l.tax_code, v_d.entry_date) k
   WHERE l.draft_id = v_d.id AND k.return_id IS NOT NULL ORDER BY l.line_no LIMIT 1;
  IF v_k.return_id IS NOT NULL THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_locked.mode, 'SYNC-TVA-01', tva.locked_message(v_k)) x;
  END IF;
END
$$;

-- F6.50, F6.51 (stud 7): from the first return on, a month ending a TVA period needs that period's return validated.
CREATE FUNCTION tva.check_filed(period_id int) RETURNS SETOF text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p  core.period;
  v_tp record;
  v_r  tva.return;
BEGIN
  PERFORM core.me();
  -- F6.28 (a first return being prepared is seen: preparing holds this lock until it commits)
  PERFORM pg_advisory_xact_lock(hashtext('tva_return'));
  SELECT x.* INTO v_p FROM core.period x WHERE x.id = check_filed.period_id;
  IF v_p.id IS NULL OR v_p.ends_on <> tva.month_end(v_p.ends_on)
     OR NOT EXISTS (SELECT 1 FROM tva.return r WHERE r.period_from <= v_p.ends_on) THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_tp FROM tva.period_of(v_p.ends_on) x;
  IF v_tp.period_to <> v_p.ends_on THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_r FROM tva.return x WHERE x.period_from = v_tp.period_from AND x.period_to = v_tp.period_to;
  IF v_r.id IS NULL OR NOT tva.is_validated(v_r.id) THEN
    RETURN NEXT format('TVA return for %s is not validated', tva.fmt_period(v_tp.period_from, v_tp.period_to));
  END IF;
END
$$;

-- F6.42 (read by inv, C16.12)
CREATE FUNCTION tva.first_unlocked_day() RETURNS date
  LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
  RETURN (SELECT max(k.period_to) + 1 FROM tva.lock k, core.me() m);

-- F6.42, F4.4 (a day inside a validated return's period; read by inv, C16.12)
CREATE FUNCTION tva.is_filed(d date) RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
  RETURN EXISTS (SELECT 1 FROM tva.lock k, core.me() m WHERE is_filed.d BETWEEN k.period_from AND k.period_to);

-- ---------------------------------------------------------------- reads (books readers)

CREATE FUNCTION tva.check_reader() RETURNS void
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
BEGIN
  IF (SELECT m.role FROM core.me() m) NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    PERFORM tva.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
END
$$;

-- F6.43, F6.29: the items of a return: stored once validated, else its candidates (with their status).
CREATE FUNCTION tva.items(id uuid)
  RETURNS TABLE (return_id uuid, source text, entry_line_id bigint, allocation_id bigint, entry_id bigint, payment_entry_id bigint,
                 party_id uuid, section text, tax_code text, item_date date, base numeric, tax numeric, refused_tax numeric,
                 late boolean, status text)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_r tva.return;
BEGIN
  PERFORM tva.check_reader();
  SELECT x.* INTO v_r FROM tva.return x WHERE x.id = items.id;
  IF tva.is_validated(v_r.id) THEN
    RETURN QUERY
    SELECT i.return_id, i.source, i.entry_line_id, i.allocation_id,
           coalesce(l.entry_id, (SELECT s.entry_id FROM core.entry_line s WHERE s.id IN (a.debit_line_id, a.credit_line_id)
                                    AND tva.entry_kind(s.entry_id) IN ('sale', 'purchase') LIMIT 1)),
           coalesce((SELECT s.entry_id FROM core.entry_line s
                      WHERE s.id IN (a.debit_line_id, a.credit_line_id) AND tva.entry_kind(s.entry_id) IS DISTINCT FROM tva.entry_kind(
                        (SELECT x.entry_id FROM core.entry_line x WHERE x.id IN (a.debit_line_id, a.credit_line_id)
                            AND tva.entry_kind(x.entry_id) IN ('sale', 'purchase') LIMIT 1)) LIMIT 1),
                    (SELECT e.id FROM core.entry e JOIN core.journal j ON j.code = e.journal_code WHERE e.id = l.entry_id AND j.kind = 'cash')),
           coalesce(l.party_id, tva.cash_supplier(l.entry_id), (SELECT s.party_id FROM core.entry_line s WHERE s.id = a.debit_line_id)),
           i.section, i.tax_code, i.item_date, i.base, i.tax, i.refused_tax, i.late, 'counted'::text
      FROM tva.return_item i LEFT JOIN core.entry_line l ON l.id = i.entry_line_id LEFT JOIN inv.allocation a ON a.id = i.allocation_id
     WHERE i.return_id = v_r.id ORDER BY i.id;
  ELSIF v_r.id IS NOT NULL THEN
    RETURN QUERY
    SELECT v_r.id, c.source, c.entry_line_id, c.allocation_id, c.entry_id, c.payment_entry_id, c.party_id, c.section, c.tax_code,
           c.item_date, c.base, c.tax, c.refused_tax, c.late, c.status
      FROM tva.return_candidates(v_r.period_from, v_r.period_to) c;
  END IF;
END
$$;

-- F6.58, F6.48, F6.4: every return with its figures, status, deadline and `late`.
CREATE FUNCTION tva.returns()
  RETURNS TABLE (id uuid, period_from date, period_to date, draft_id uuid, collected numeric, deductible_goods numeric,
                 deductible_assets numeric, credit_in numeric, due numeric, new_credit numeric, status text, deadline date,
                 filed_on date, receipt_ref text, paid numeric, paid_on date, late boolean)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today date := core.today();
BEGIN
  PERFORM tva.check_reader();
  RETURN QUERY
  WITH b AS (
    SELECT r.*, tva.is_validated(r.id) AS ok, d.status AS draft_status, f.filed_on, f.receipt_ref, tva.deadline(r.period_to) AS deadline,
           CASE WHEN tva.is_validated(r.id) THEN (SELECT to_jsonb(x) FROM tva.posted_figures(r.id) x)
                ELSE (SELECT to_jsonb(x) FROM tva.figures(r.period_from, r.period_to) x) END AS fig
      FROM tva.return r LEFT JOIN core.draft_entry d ON d.id = r.draft_id LEFT JOIN tva.filing f ON f.return_id = r.id),
  c AS (
    SELECT b.*, (b.fig ->> 'due')::numeric AS due, p.paid, p.paid_on
      FROM b CROSS JOIN LATERAL tva.paid(b.id, (b.fig ->> 'due')::numeric) p)
  SELECT c.id, c.period_from, c.period_to, c.draft_id, (c.fig ->> 'collected')::numeric(14,2), (c.fig ->> 'deductible_goods')::numeric(14,2),
         (c.fig ->> 'deductible_assets')::numeric(14,2), (c.fig ->> 'credit_in')::numeric(14,2), c.due::numeric(14,2),
         (c.fig ->> 'new_credit')::numeric(14,2),
         CASE WHEN NOT c.ok THEN CASE WHEN c.draft_status = 'submitted' THEN 'submitted' ELSE 'preparing' END
              WHEN c.filed_on IS NULL THEN 'validated'
              WHEN c.due > 0 AND c.paid_on IS NOT NULL THEN 'paid'
              ELSE 'filed' END,
         c.deadline, c.filed_on, c.receipt_ref, c.paid, c.paid_on,
         -- F6.48
         coalesce(coalesce(c.filed_on, CASE WHEN v_today > c.deadline THEN v_today END) > c.deadline, false)
           OR (c.due > 0 AND coalesce(coalesce(c.paid_on, CASE WHEN v_today > c.deadline THEN v_today END) > c.deadline, false))
    FROM c ORDER BY c.period_from;
END
$$;

-- F6.49 (the next return due: the first one not filed, or with TVA due unpaid; else the period after the last return,
-- else last month's; its deadline and days left; `alert` from 7 days before, and when late)
CREATE FUNCTION tva.next_deadline()
  RETURNS TABLE (period_from date, period_to date, return_id uuid, deadline date, days_left int, alert boolean)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today date := core.today();
  v_r     record;
  v_p     record;
BEGIN
  PERFORM tva.check_reader();
  SELECT x.* INTO v_r FROM tva.returns() x WHERE x.filed_on IS NULL OR (x.due > 0 AND x.paid_on IS NULL) ORDER BY x.period_from LIMIT 1;
  IF v_r.id IS NOT NULL THEN
    SELECT v_r.period_from AS period_from, v_r.period_to AS period_to INTO v_p;
  ELSE
    SELECT x.* INTO v_p FROM tva.period_of(coalesce((SELECT max(r.period_to) + 1 FROM tva.return r),
                                                    (date_trunc('month', v_today) - interval '1 day')::date)) x;
  END IF;
  period_from := v_p.period_from;
  period_to := v_p.period_to;
  return_id := v_r.id;
  deadline := tva.deadline(period_to);
  days_left := deadline - v_today;
  alert := days_left <= 7;
  RETURN NEXT;
END
$$;

-- F6.44 (per counted deductible item of a return, what the relevé des déductions prints)
CREATE FUNCTION tva.releve_deductions(id uuid)
  RETURNS TABLE (return_id uuid, supplier text, if_number text, ice text, invoice_ref text, invoice_date date, description text,
                 ht numeric, tva numeric, rate numeric, payment_method text, payment_ref text, payment_date date)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM tva.check_reader();
  RETURN QUERY
  SELECT g.return_id, p.name, p.if_number, p.ice::text, coalesce(v.supplier_number, e.piece_ref), coalesce(v.invoice_date, e.entry_date),
         coalesce((SELECT string_agg(it.description, ', ' ORDER BY it.line_no) FROM inv.invoice_item it WHERE it.invoice_id = v.id), e.label),
         g.base, g.tax, tva.rate_on(g.tax_code, tva.doc_date(e.id)),
         coalesce(pm.method, CASE WHEN pj.kind = 'cash' THEN 'cash' END), pm.reference, coalesce(pe.entry_date, e.entry_date)
    FROM (SELECT i.return_id, i.entry_id, i.payment_entry_id, i.party_id, i.tax_code, sum(i.base) AS base, sum(i.tax - i.refused_tax) AS tax
            FROM tva.items(releve_deductions.id) i
           WHERE tva.is_deductible(i.section) AND i.status = 'counted'
           GROUP BY 1, 2, 3, 4, 5) g
    JOIN core.entry e ON e.id = g.entry_id
    LEFT JOIN inv.invoice v ON v.draft_id = e.draft_id
    LEFT JOIN core.party p ON p.id = coalesce(g.party_id, v.party_id)
    LEFT JOIN inv.payment pm ON pm.entry_id = g.payment_entry_id
    LEFT JOIN core.entry pe ON pe.id = coalesce(g.payment_entry_id, e.id)
    LEFT JOIN core.journal pj ON pj.code = pe.journal_code
   ORDER BY coalesce(pe.entry_date, e.entry_date), g.entry_id, g.tax_code;
END
$$;

-- F6.58, F6.43, F6.49, F6.44
CREATE VIEW tva.v_return AS SELECT * FROM tva.returns();
CREATE VIEW tva.v_item AS SELECT i.* FROM tva.return r CROSS JOIN LATERAL tva.items(r.id) i;
CREATE VIEW tva.v_return_section AS
  SELECT i.return_id, i.section, i.tax_code, sum(i.base) AS base, sum(i.tax) AS tax, sum(i.refused_tax) AS refused_tax
    FROM tva.v_item i WHERE i.status = 'counted' GROUP BY i.return_id, i.section, i.tax_code;
CREATE VIEW tva.v_next_deadline AS SELECT * FROM tva.next_deadline();
CREATE VIEW tva.v_releve_deductions AS SELECT d.* FROM tva.return r CROSS JOIN LATERAL tva.releve_deductions(r.id) d;

RESET ROLE;

-- ---------------------------------------------------------------- triggers, reaction, checks

-- Created by the migration role: sync_tva does not execute core.t_forbid_change.
-- G7.6
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['setting', 'deadline_rule', 'cash_limit', 'return_item', 'lock', 'filing'] LOOP
    EXECUTE format('CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON tva.%I FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change()', t);
    EXECUTE format('CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON tva.%I FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change()', t);
  END LOOP;
END
$$;

-- C16.7, F6.37
CREATE TRIGGER tva_lock_wall BEFORE INSERT ON core.entry_line FOR EACH ROW EXECUTE FUNCTION tva.t_lock_wall();

-- C16.5, C16.6 GUARD
CREATE CONSTRAINT TRIGGER m_30_tva AFTER INSERT ON core.entry
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION tva.t_reaction();

-- C16.8, C16.9
INSERT INTO core.draft_check (code, plugin, fn) VALUES
  ('tva_codes', 'tva', 'tva.check_codes(uuid, text)'),
  ('tva_locked', 'tva', 'tva.check_locked(uuid, text)');
INSERT INTO core.close_check (code, plugin, fn, label) VALUES
  ('tva_filed', 'tva', 'tva.check_filed(int)', 'TVA return validated');

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA tva FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
  tva.setting_add(date, text, text, date), tva.deadline_rule_add(date, smallint, smallint),
  tva.cash_limit_add(date, numeric, numeric, text), tva.nondeductible_prefix_add(text, date, text)
  TO finance_manager;
GRANT EXECUTE ON FUNCTION
  tva.prepare(date, date), tva.refresh(uuid), tva.payment_draft(uuid, text), tva.nonded_draft(uuid, text),
  tva.record_filing(uuid, date, text)
  TO accountant;
GRANT EXECUTE ON FUNCTION tva.items(uuid), tva.returns(), tva.next_deadline(), tva.releve_deductions(uuid)
  TO accountant, finance_manager, auditor;
-- C16.12
GRANT EXECUTE ON FUNCTION tva.first_unlocked_day(), tva.is_filed(date) TO sync_inv;
-- C16.15
GRANT EXECUTE ON FUNCTION tva.check_codes(uuid, text), tva.check_locked(uuid, text), tva.check_filed(int) TO sync_engine;
GRANT SELECT ON tva.v_return, tva.v_item, tva.v_return_section, tva.v_next_deadline, tva.v_releve_deductions
  TO accountant, finance_manager, auditor;

-- migrate:down
