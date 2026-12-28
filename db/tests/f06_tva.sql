-- TVA returns (features/tva.md). Two at the same moment: f06_races.sql.

-- A company ready for sales and a professional customer; Atlas (with ICE) and Hassan (without) come from setup.
UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca',
                        demo_today = '2025-07-10';
INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES ('customer', 'Souk', true, '000000000000388', '2 Bd Zerktouni', 'Rabat');
UPDATE core.party SET if_number = '7654321' WHERE name = 'Atlas';

-- ---------------------------------------------------------------- helpers of this file

CREATE FUNCTION t.today(d date) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.company SET demo_today = d;
END;

CREATE FUNCTION t.sitem(price numeric, code text DEFAULT 'T20', account text DEFAULT '7111') RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  RETURN jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', price, 'tva_code', code, 'account_no', account);

CREATE FUNCTION t.pitem(price numeric, code text DEFAULT 'T20', account text DEFAULT '6111') RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  RETURN jsonb_build_object('description', 'Supplies', 'quantity', 1, 'unit_price', price, 'tva_code', code, 'account_no', account);

CREATE FUNCTION t.draft_of(i uuid) RETURNS uuid
  LANGUAGE sql STABLE
  RETURN (SELECT draft_id FROM inv.invoice WHERE id = i);

-- Submits a draft as Aya, validates it as Ilyas; returns the entry id.
CREATE FUNCTION t.post_draft(d uuid) RETURNS bigint
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d))::bigint;
END
$$;

-- A posted sale to Souk dated `on_date`.
CREATE FUNCTION t.sale(items jsonb, on_date date DEFAULT '2025-06-10') RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
              'kind', 'sale', 'party_id', t.party('Souk'), 'invoice_date', on_date, 'items', items)))::uuid;
BEGIN
  PERFORM t.post_draft(t.draft_of(i));
  RETURN i;
END
$$;

-- A posted purchase from a supplier dated `on_date`.
CREATE FUNCTION t.buy(supplier text, number text, items jsonb, on_date date DEFAULT '2025-06-05') RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
              'kind', 'purchase', 'party_id', t.party(supplier), 'supplier_number', number, 'invoice_date', on_date, 'items', items)))::uuid;
BEGIN
  PERFORM t.post_draft(t.draft_of(i));
  RETURN i;
END
$$;

-- A posted payment of one invoice (its open amount unless `amount`), by transfer unless `method`.
CREATE FUNCTION t.pay(i uuid, on_date date, amount numeric DEFAULT NULL, method text DEFAULT 'transfer') RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  p uuid := (SELECT party_id FROM inv.invoice WHERE id = i);
BEGIN
  RETURN t.post_draft(t.must('aya', format('SELECT inv.payment_draft(%L, %L, %L, %L, NULL, NULL, %L, %L)', p,
    jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('invoice_id', i, 'amount', amount))), method,
    CASE WHEN method = 'cash' THEN NULL ELSE 'VIR-' || on_date || '-' || left(i::text, 4) END, on_date,
    CASE WHEN method = 'cash' THEN 'CAI' END))::uuid);
END
$$;

-- A hand draft of lines [account, debit, credit, tax code, party] in a journal.
CREATE FUNCTION t.hand_draft(journal text, on_date date, lines jsonb) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''By hand'', ''H-1'') RETURNING id', journal, on_date));
BEGIN
  PERFORM t.must('aya', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code, party_id) SELECT %L, n, l ->> 0, (l ->> 1)::numeric, (l ->> 2)::numeric, l ->> 3, (l ->> 4)::uuid FROM jsonb_array_elements(%L) WITH ORDINALITY x(l, n)',
    d, (SELECT jsonb_agg(CASE WHEN l ->> 4 IS NULL THEN l ELSE jsonb_set(l, '{4}', to_jsonb(t.party(l ->> 4))) END ORDER BY n)
          FROM jsonb_array_elements(lines) WITH ORDINALITY x(l, n))));
  RETURN d;
END
$$;

-- The same, posted.
CREATE FUNCTION t.hand(journal text, on_date date, lines jsonb) RETURNS bigint
  LANGUAGE sql
  RETURN t.post_draft(t.hand_draft(journal, on_date, lines));

CREATE FUNCTION t.line_of(e bigint, account text) RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = account ORDER BY line_no LIMIT 1);

CREATE FUNCTION t.party_line(i uuid) RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT party_line_id FROM inv.v_invoice WHERE id = i);

-- A setting, added by Ilyas while today is 10 days before it starts (F6.1 wants a future month).
CREATE FUNCTION t.setting(valid_from date, regime text, periodicity text DEFAULT 'monthly') RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  v date := (SELECT demo_today FROM core.company);
BEGIN
  PERFORM t.today(valid_from - 10);
  PERFORM t.must('ilyas', format('SELECT tva.setting_add(%L, %L, %L, %L)', valid_from, regime, periodicity, valid_from - 10));
  PERFORM t.today(v);
END
$$;

CREATE FUNCTION t.prep_run(period_from date, period_to date) RETURNS t.result
  LANGUAGE sql
  RETURN t.run('aya', format('SELECT tva.prepare(%L, %L)', period_from, period_to));

CREATE FUNCTION t.prep(period_from date, period_to date) RETURNS uuid
  LANGUAGE sql
  RETURN (t.must('aya', format('SELECT tva.prepare(%L, %L)', period_from, period_to))::json ->> 'return_id')::uuid;

CREATE FUNCTION t.settle(r uuid) RETURNS uuid
  LANGUAGE sql STABLE
  RETURN (SELECT draft_id FROM tva.return WHERE id = r);

-- Validates a return: its settlement draft submitted and validated (a nil return is validated already).
CREATE FUNCTION t.validate(r uuid) RETURNS uuid
  LANGUAGE plpgsql
AS $$
BEGIN
  IF t.settle(r) IS NOT NULL AND NOT EXISTS (SELECT 1 FROM tva.lock WHERE return_id = r) THEN
    PERFORM t.post_draft(t.settle(r));
  END IF;
  RETURN r;
END
$$;

-- Prepares and validates the month of `d`; returns the return.
CREATE FUNCTION t.vmonth(d date) RETURNS uuid
  LANGUAGE sql
  RETURN t.validate(t.prep(date_trunc('month', d)::date, (date_trunc('month', d) + interval '1 month - 1 day')::date));

-- One column of tva.v_return, read as Aya.
CREATE FUNCTION t.r(r uuid, col text) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT %s FROM tva.v_return WHERE id = %L', col, r));

-- The items of a return as text: `deductible_goods T20 1000.00/200.00 refused 200.00 late no_evidence`.
CREATE FUNCTION t.its(r uuid, sections text DEFAULT '%') RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format($q$SELECT string_agg(concat_ws(' ', section, tax_code, base || '/' || tax,
                                     CASE WHEN refused_tax <> 0 THEN 'refused ' || refused_tax END,
                                     CASE WHEN late THEN 'late' END, CASE WHEN status <> 'counted' THEN status END),
                                     ' | ' ORDER BY item_date, section, tax_code, tax, base)
                                    FROM tva.v_item WHERE return_id = %L AND section LIKE %L$q$, r, sections));

-- Per (section, code) of a return: `collected T20 1000.00/200.00 | …`.
CREATE FUNCTION t.sections(r uuid) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format($q$SELECT string_agg(section || ' ' || tax_code || ' ' || base || '/' || tax, ' | ' ORDER BY section, tax_code)
                                    FROM tva.v_return_section WHERE return_id = %L$q$, r));

-- The lines of a draft, as text: `4455 D 200.00 | 4456 C 200.00`.
CREATE FUNCTION t.lines(d uuid) RETURNS text
  LANGUAGE sql STABLE
  RETURN (SELECT string_agg(concat_ws(' ', account_no, tax_code, CASE WHEN debit > 0 THEN 'D' ELSE 'C' END, debit + credit), ' | ' ORDER BY line_no)
            FROM core.draft_line WHERE draft_id = d);

-- ---------------------------------------------------------------- tests

CREATE FUNCTION test."F6-1 debits: tax lines make the collected figure, by code"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
BEGIN
  PERFORM t.setting('2025-06-01', 'debits');
  PERFORM t.sale(jsonb_build_array(t.sitem(1000), t.sitem(500, 'T10')));
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.r(r, 'collected'), '250.00', 'collected though unpaid');
  RETURN NEXT is(t.sections(r), 'collected T10 500.00/50.00 | collected T20 1000.00/200.00', 'by code');
END $$;

CREATE FUNCTION test."F6-2 encaissements: a June invoice paid in July is in July, pro rata"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.today('2025-08-10');
  PERFORM t.pay(i, '2025-07-03', 600);
  jun := t.vmonth('2025-06-01');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.r(jun, 'collected'), '0.00', 'nothing in June');
  RETURN NEXT is(t.its(jul), 'collected T20 500.00/100.00', 'July: 600 × 200 / 1 200');
END $$;

CREATE FUNCTION test."F6-3 a deduction falls in the month of payment, in both regimes"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid;
  b uuid;
  may uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.today('2025-05-20');
  a := t.buy('Atlas', 'A-1', jsonb_build_array(t.pitem(1000)), '2025-05-10');
  PERFORM t.setting('2025-06-01', 'debits');
  PERFORM t.today('2025-08-10');
  b := t.buy('Atlas', 'A-2', jsonb_build_array(t.pitem(500)), '2025-06-05');
  PERFORM t.pay(a, '2025-06-15');
  PERFORM t.pay(b, '2025-07-05');
  may := t.vmonth('2025-05-01');
  jun := t.vmonth('2025-06-01');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.r(may, 'deductible_goods'), '0.00', 'May: bought, not paid');
  RETURN NEXT is(t.its(jun), 'deductible_goods T20 1000.00/200.00', 'June: paid under encaissements');
  RETURN NEXT is(t.its(jul), 'deductible_goods T20 500.00/100.00', 'July: paid under débits');
END $$;

CREATE FUNCTION test."F6-4 a supplier without ICE gives no deduction, decided when the lines are made"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  h uuid := t.buy('Hassan', 'H-1', jsonb_build_array(t.pitem(1000)));
  a uuid := t.buy('Atlas', 'A-4', jsonb_build_array(t.pitem(500)));
  d uuid;
  r t.result;
  jun uuid;
BEGIN
  PERFORM t.pay(h, '2025-06-15');
  -- by hand with a 34552 line: refused
  d := t.hand_draft('ACH', '2025-06-06', '[["6111", 500, 0, "T20"], ["34552", 100, 0, "T20"], ["4411", 0, 600, null, "Hassan"]]');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code || ' ' || (r.message LIKE '%(SYNC-TVA-14)%'), 'SYNC-ECR-15 true', 'a hand deduction for him is refused');
  -- Atlas loses its ICE after its invoice: its lines decided
  UPDATE core.party SET ice = NULL, is_professional = false WHERE name = 'Atlas';
  PERFORM t.pay(a, '2025-06-16');
  jun := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(jun), 'deductible_goods T20 500.00/100.00', 'only the Atlas invoice, deducted');
END $$;

CREATE FUNCTION test."F6-5 cash of 7 000,00 in a day, whole: all its TVA lost and listed, TVA_NONDED proposed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'C-1', jsonb_build_array(t.pitem(5833.33)), '2025-06-02');
  s uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  r uuid;
  d uuid;
BEGIN
  PERFORM t.pay(i, '2025-06-10', NULL, 'cash');
  PERFORM t.pay(s, '2025-06-20');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r, 'deductible%'), 'deductible_goods T20 5833.33/1166.67 refused 1166.67', 'listed, refused whole');
  RETURN NEXT is(t.r(r, 'deductible_goods'), '0.00', 'not deducted');
  RETURN NEXT is((t.run('aya', format('SELECT tva.nonded_draft(%L, %L)', r, '6111'))).code, 'SYNC-TVA-09', 'proposed once validated');
  PERFORM t.validate(r);
  d := t.must('aya', format('SELECT tva.nonded_draft(%L, %L)', r, '6111'))::uuid;
  RETURN NEXT is(t.lines(d), '6111 D 1166.67 | 34552 C 1166.67', 'the refused tax goes to the expense');
  RETURN NEXT is((SELECT entry_date FROM core.draft_entry WHERE id = d), '2025-07-10'::date, 'dated today');
  RETURN NEXT is(t.post_draft(d) IS NOT NULL, true, 'and it validates');
  RETURN NEXT is((t.run('aya', format('SELECT tva.nonded_draft(%L, %L)', r, '6111'))).code, 'SYNC-TVA-12', 'once');
END $$;

CREATE FUNCTION test."F6-6 a carried credit reduces the TVA due; a negative net is a new credit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p uuid;
  s uuid;
  may uuid;
  jun uuid;
BEGIN
  PERFORM t.today('2025-05-25');
  p := t.buy('Atlas', 'K-1', jsonb_build_array(t.pitem(1500)), '2025-05-05');
  PERFORM t.pay(p, '2025-05-20');
  PERFORM t.today('2025-07-10');
  s := t.sale(jsonb_build_array(t.sitem(2500)));
  PERFORM t.pay(s, '2025-06-20');
  may := t.vmonth('2025-05-01');
  RETURN NEXT is(t.r(may, 'due || '' '' || new_credit'), '0.00 300.00', 'May: new credit 300,00');
  jun := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.r(jun, 'collected || '' '' || credit_in || '' '' || due'), '500.00 300.00 200.00', 'June: 500 − 300 carried = 200 due');
  RETURN NEXT is(t.lines(t.settle(jun)), '4455 D 500.00 | 3456 C 300.00 | 4456 C 200.00', 'settlement');
END $$;

CREATE FUNCTION test."F6-7 after validation a TVA line dated in the period is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.hand('CAI', '2025-05-20', '[["5161", 1200, 0], ["7111", 0, 1000, "T20"], ["4455", 0, 200, "T20"]]');
BEGIN
  PERFORM t.vmonth('2025-05-01');
  RETURN NEXT is((t.run('postgres', format(
    'INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit, tax_code) VALUES (%s, 9, ''4455'', 0, 1, ''T20'')', e))).code,
    'SYNC-TVA-01', 'the wall refuses a line dated in May');
  RETURN NEXT is((t.run('postgres', format(
    'INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit) VALUES (%s, 9, ''4456'', 0, 1)', e))).code,
    'SYNC-ECR-00', 'not on 4456: only the seal refuses it');
END $$;

CREATE FUNCTION test."F6-8 an item in a validated return is never offered again"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)), '2025-05-10');
  may uuid;
  jun uuid;
BEGIN
  PERFORM t.pay(i, '2025-05-20');
  may := t.vmonth('2025-05-01');
  jun := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(may), 'collected T20 1000.00/200.00', 'in May');
  RETURN NEXT is(t.its(jun), NULL, 'not in June');
END $$;

CREATE FUNCTION test."F6-9 a June payment matched in July after June is validated is late in July"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)), '2025-06-05');
  p bigint := t.hand('BQ', '2025-06-20', '[["5141", 1200, 0], ["3421", 0, 1200, null, "Souk"]]');
  jul uuid;
BEGIN
  PERFORM t.vmonth('2025-06-01');
  PERFORM t.today('2025-08-05');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.party_line(i), t.line_of(p, '3421')));
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(jul), 'collected T20 1000.00/200.00 late', 'late in July');
END $$;

CREATE FUNCTION test."F6-10 figures changed between prepare and validation: refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  b uuid := t.sale(jsonb_build_array(t.sitem(500)));
  r uuid;
BEGIN
  PERFORM t.pay(a, '2025-06-20');
  r := t.prep('2025-06-01', '2025-06-30');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', t.settle(r)));
  PERFORM t.pay(b, '2025-06-25');
  RETURN NEXT is((t.run('ilyas', t.approve(t.settle(r)))).code, 'SYNC-TVA-03', 'refused');
  RETURN NEXT is((SELECT count(*) FROM tva.lock), 0::bigint, 'nothing locked');
END $$;

CREATE FUNCTION test."F6-11 an advance, its invoice and the balance: 2 000,00 then 3 000,00, nothing twice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  adv bigint;
  i   uuid;
  may uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.today('2025-05-20');
  adv := t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 12000, ''T20'', ''transfer'', ''VIR-ADV'', NULL, NULL, ''2025-05-10'')',
           t.party('Souk')))::uuid);
  PERFORM t.today('2025-08-10');
  i := t.sale(jsonb_build_array(t.sitem(25000)));
  PERFORM t.post_draft(t.must('aya', format('SELECT inv.advance_apply(%L, %s, 12000, ''2025-06-12'')', i, t.line_of(adv, '4421')))::uuid);
  PERFORM t.pay(i, '2025-07-05');
  may := t.vmonth('2025-05-01');
  jun := t.vmonth('2025-06-01');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(may), 'collected T20 10000.00/2000.00', 'May: the advance');
  RETURN NEXT is(t.its(jun), NULL, 'June: applying it is no item');
  RETURN NEXT is(t.its(jul), 'collected T20 15000.00/3000.00', 'July: the balance');
END $$;

CREATE FUNCTION test."F6-12 the deadline is the last day of the next month; late if not filed by it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid := t.vmonth('2025-06-01');
BEGIN
  RETURN NEXT is(t.r(r, 'deadline || '' '' || late'), '2025-07-31 false', 'on time on 10/07');
  PERFORM t.today('2025-08-01');
  RETURN NEXT is(t.r(r, 'late'), 'true', 'late on 01/08');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, %L, %L)', r, '2025-07-31', 'SIMPL-1'));
  RETURN NEXT is(t.r(r, 'status || '' '' || late'), 'filed false', 'filed on 31/07: not late');
END $$;

CREATE FUNCTION test."F6-13 the month close waits for the return to be validated, not filed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
BEGIN
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(1000))), '2025-06-20');
  PERFORM t.vmonth('2025-05-01');
  PERFORM t.close_upto('2025-05-31');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.must('ilyas', format('SELECT b FROM core.period_blockers(%s) b', t.month('2025-06-30'))), '{"TVA return for 06/2025 is not validated"}', 'blocked');
  PERFORM t.validate(r);
  RETURN NEXT is((t.run('ilyas', t.close('2025-06-30'))).code, NULL, 'closes once validated, not filed');
END $$;

CREATE FUNCTION test."F6-14 the settlement balances and its 4456 line is the TVA due"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s uuid := t.sale(jsonb_build_array(t.sitem(1000), t.sitem(300, 'T10')));
  p uuid := t.buy('Atlas', 'S-1', jsonb_build_array(t.pitem(400)));
  r uuid;
  e bigint;
BEGIN
  PERFORM t.pay(s, '2025-06-20');
  PERFORM t.pay(p, '2025-06-21');
  r := t.vmonth('2025-06-01');
  e := (SELECT id FROM core.entry WHERE draft_id = t.settle(r));
  RETURN NEXT is((SELECT sum(debit) = sum(credit) FROM core.entry_line WHERE entry_id = e), true, 'balances');
  RETURN NEXT is((SELECT credit FROM core.entry_line WHERE entry_id = e AND account_no = '4456'), 150.00, '230 − 80 = 150');
  RETURN NEXT is(t.r(r, 'due || '' '' || status'), '150.00 validated', 'the return');
END $$;

CREATE FUNCTION test."F6-15 a deduction declared more than 12 months after its payment month is expired"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
  p bigint;
  r uuid;
  m date;
BEGIN
  PERFORM t.today('2025-05-31');
  i := t.buy('Atlas', 'E-1', jsonb_build_array(t.pitem(1000)), '2025-05-02');
  -- paid on 15/05/2025 by an entry with no payment record: not counted until its evidence
  p := t.hand('BQ', '2025-05-15', '[["4411", 1200, 0, null, "Atlas"], ["5141", 0, 1200]]');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.line_of(p, '4411'), t.party_line(i)));
  -- F6.61: the returns of 2025 are validated before it closes
  PERFORM t.today('2026-01-01');
  FOR m IN SELECT generate_series('2025-05-01'::date, '2025-12-01', '1 month') LOOP
    PERFORM t.vmonth(m);
  END LOOP;
  PERFORM t.opening_draft();
  PERFORM t.today('2026-06-10');
  FOR m IN SELECT generate_series('2026-01-01'::date, '2026-04-01', '1 month') LOOP
    PERFORM t.vmonth(m);
  END LOOP;
  PERFORM t.must('aya', format('SELECT inv.payment_evidence_add(%s, ''transfer'', ''VIR-E'')', p));
  r := t.prep('2026-05-01', '2026-05-31');
  RETURN NEXT is(t.its(r), 'deductible_goods T20 1000.00/200.00 late', 'counted in the May 2026 return');
  RETURN NEXT is((SELECT string_agg(status, ',') FROM tva.return_candidates('2026-06-01', '2026-06-30') WHERE tax_code = 'T20'), 'expired',
                 'expired in June 2026');
END $$;

CREATE FUNCTION test."F6-16 after a regime change no invoice's TVA is counted twice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid;
  b uuid;
  may uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.today('2025-05-25');
  a := t.sale(jsonb_build_array(t.sitem(1000)), '2025-05-20');
  PERFORM t.setting('2025-06-01', 'debits');
  PERFORM t.today('2025-08-10');
  b := t.sale(jsonb_build_array(t.sitem(500)), '2025-06-02');
  PERFORM t.pay(a, '2025-06-10');
  PERFORM t.pay(b, '2025-07-15');
  may := t.vmonth('2025-05-01');
  jun := t.vmonth('2025-06-01');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.r(may, 'collected'), '0.00', 'May: the May invoice is unpaid (encaissements)');
  RETURN NEXT is(t.r(jun, 'collected'), '300.00', 'June: the May invoice paid (200) and the June one posted (100)');
  RETURN NEXT is(t.its(jul), NULL, 'July: paying the June invoice adds nothing');
END $$;

CREATE FUNCTION test."F6-17 quarterly with last year's taxable sales at 1 000 000 MAD: refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid := t.sale(jsonb_build_array(t.sitem(1000000)));
  cn uuid;
BEGIN
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2026-01-01', 'encaissements', 'quarterly')$q$)).code, 'SYNC-TVA-06', 'refused at 1 000 000,00 HT');
  cn := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 1000}]}'))::uuid;
  PERFORM t.post_draft(t.draft_of(cn));
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2026-01-01', 'encaissements', 'quarterly')$q$)).code, NULL, 'net of a credit note: 999 000,00');
END $$;

CREATE FUNCTION test."F6-18 an item on an account excluded by 106-I gives no deduction"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'R-1', jsonb_build_array(t.pitem(1000, 'T20', '6143')));
  r uuid;
BEGIN
  PERFORM t.pay(i, '2025-06-15');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), NULL, 'no item');
  RETURN NEXT is(t.r(r, 'deductible_goods'), '0.00', 'nothing deducted');
END $$;

CREATE FUNCTION test."F6-19 the current month cannot be prepared before it ends"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.prep_run('2025-07-01', '2025-07-31')).code, 'SYNC-TVA-08', 'July on 10/07');
  PERFORM t.today('2025-07-31');
  RETURN NEXT is((t.prep_run('2025-07-01', '2025-07-31')).code, 'SYNC-TVA-08', 'nor on its last day');
END $$;

CREATE FUNCTION test."F6-20 an unmatched customer payment in the period is a warning"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p bigint := t.hand('BQ', '2025-06-20', '[["5141", 300, 0], ["3421", 0, 300, null, "Souk"]]');
  w json;
BEGIN
  w := t.must('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)::json -> 'warnings' -> 'unmatched_payments';
  RETURN NEXT is(json_array_length(w), 1, 'one');
  RETURN NEXT is((w -> 0 ->> 'line_id')::bigint, t.line_of(p, '3421'), 'the payment line');
END $$;

CREATE FUNCTION test."F6-21 the relevé des déductions has one row per deductible item"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.buy('Atlas', 'F-21', jsonb_build_array(t.pitem(1000)));
  b uuid := t.buy('Atlas', 'F-22', jsonb_build_array(t.pitem(200, 'T10')));
  r uuid;
BEGIN
  PERFORM t.pay(a, '2025-06-15');
  PERFORM t.pay(b, '2025-06-16');
  r := t.vmonth('2025-06-01');
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(concat_ws(' ', supplier, if_number, ice, invoice_ref, invoice_date, description, ht, tva, rate,
                                              payment_method, payment_date), ' | ' ORDER BY invoice_ref) FROM tva.v_releve_deductions WHERE return_id = %L$q$, r)),
    'Atlas 7654321 000000000000097 F-21 2025-06-05 Supplies 1000.00 200.00 0.2000 transfer 2025-06-15 | Atlas 7654321 000000000000097 F-22 2025-06-05 Supplies 200.00 20.00 0.1000 transfer 2025-06-16',
    'two rows');
END $$;

CREATE FUNCTION test."F6-22 export, exempt-with-deduction and suspension sales have their own sections"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000, 'EXPORT'), t.sitem(300, 'EXO_D'), t.sitem(200, 'SUSP'), t.sitem(100, 'HC')));
  r uuid;
BEGIN
  PERFORM t.pay(i, '2025-06-20');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.sections(r), 'exempt_with_deduction EXO_D 300.00/0.00 | export EXPORT 1000.00/0.00 | suspension SUSP 200.00/0.00',
                 'three sections; out of scope makes none');
END $$;

CREATE FUNCTION test."F6-23 a payment with no record is no_evidence until its evidence, then counts"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'N-1', jsonb_build_array(t.pitem(1000)));
  p bigint := t.hand('BQ', '2025-06-10', '[["4411", 1200, 0, null, "Atlas"], ["5141", 0, 1200]]');
  jun json;
  jul uuid;
BEGIN
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.line_of(p, '4411'), t.party_line(i)));
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', section, base || '/' || tax, status), ' | ') FROM tva.return_candidates('2025-06-01', '2025-06-30')),
                 'deductible_goods 1000.00/200.00 no_evidence', 'listed');
  jun := t.must('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)::json;
  RETURN NEXT is((jun -> 'warnings' ->> 'no_evidence') || ' ' || (jun -> 'figures' ->> 'deductible_goods'), '1 0', 'a warning, not counted');
  RETURN NEXT is((SELECT count(*) FROM tva.return_item), 0::bigint, 'not stored');
  PERFORM t.today('2025-08-10');
  PERFORM t.must('aya', format('SELECT inv.payment_evidence_add(%s, ''transfer'', ''VIR-N'')', p));
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(jul), 'deductible_goods T20 1000.00/200.00 late', 'counts in July');
END $$;

CREATE FUNCTION test."F6-24 a match undone after its return is validated is a negative item next"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  e bigint := t.pay(i, '2025-06-20');
  jul uuid;
BEGIN
  PERFORM t.vmonth('2025-06-01');
  PERFORM t.today('2025-07-20');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE credit_line_id = t.line_of(e, '3421')), 'Wrong customer'));
  PERFORM t.today('2025-08-10');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(jul), 'collected T20 -1000.00/-200.00', 'minus the match');
  RETURN NEXT is(t.r(jul, 'collected || '' '' || new_credit'), '-200.00 200.00', 'a new credit');
END $$;

CREATE FUNCTION test."F6-25 debits: a June invoice posted in July, June closed, is in July"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.setting('2025-06-01', 'debits');
  PERFORM t.close_upto('2025-06-30');
  PERFORM t.today('2025-08-10');
  i := t.sale(jsonb_build_array(t.sitem(1000)), '2025-06-25');
  RETURN NEXT is((SELECT posting_date FROM inv.invoice WHERE id = i), '2025-07-01'::date, 'posted on 01/07');
  jun := t.vmonth('2025-06-01');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.r(jun, 'collected'), '0.00', 'not in June');
  RETURN NEXT is(t.r(jul, 'collected'), '200.00', 'in July');
END $$;

CREATE FUNCTION test."F6-26 the 7 000,00 cash case with over_limit excess: tax × 2 000 / 7 000 lost"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'C-2', jsonb_build_array(t.pitem(5833.33)), '2025-06-02');
  r uuid;
BEGIN
  PERFORM t.must('ilyas', $q$SELECT tva.cash_limit_add('2025-06-01', 5000, 50000, 'excess')$q$);
  PERFORM t.pay(i, '2025-06-10', NULL, 'cash');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'deductible_goods T20 5833.33/1166.67 refused 333.33', '1 166,67 × 2 000 / 7 000');
  RETURN NEXT is(t.r(r, 'deductible_goods'), '833.34', 'the rest is deducted');
END $$;

CREATE FUNCTION test."F6-27 settings: a past or mid-month start, a periodicity change off a year start, débits undeclared"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2025-07-01', 'encaissements', 'monthly')$q$)).code, 'SYNC-TVA-05', 'past');
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2025-08-15', 'encaissements', 'monthly')$q$)).code, 'SYNC-TVA-05', 'mid-month');
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2025-09-01', 'encaissements', 'quarterly')$q$)).code, 'SYNC-TVA-05', 'quarterly off a year start');
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2025-09-01', 'debits', 'monthly')$q$)).code, 'SYNC-TVA-11', 'débits without its declaration date');
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2025-09-01', 'debits', 'monthly', '2025-07-11')$q$)).code, 'SYNC-TVA-11', 'declared in the future');
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2025-09-01', 'debits', 'monthly', '2025-07-01')$q$)).code, NULL, 'débits from a month start');
  RETURN NEXT is((t.run('aya', $q$SELECT tva.setting_add('2025-10-01', 'encaissements', 'monthly')$q$)).code, '42501', 'finance manager only');
  -- A fiscal year from 15/03: the periodicity changes from 01/04, the first month start after it.
  PERFORM t.no_year();
  PERFORM t.must('ilyas', $q$SELECT core.fiscal_year_open('2025', '2025-03-15', '2026-03-14')$q$);
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2026-03-01', 'encaissements', 'quarterly')$q$)).code, 'SYNC-TVA-05', 'not 01/03');
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2026-04-01', 'encaissements', 'quarterly')$q$)).code, NULL, 'but 01/04');
END $$;

CREATE FUNCTION test."F6-28 one return per period, in period order; a discarded settlement frees its period"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r  uuid;
  d1 uuid;
  d2 uuid;
BEGIN
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(1000))), '2025-06-20');
  PERFORM t.vmonth('2025-04-01');
  RETURN NEXT is((t.prep_run('2025-06-01', '2025-06-30')).code, 'SYNC-TVA-13', 'May comes first');
  r := t.prep('2025-05-01', '2025-05-31');
  RETURN NEXT is((t.prep_run('2025-05-01', '2025-05-31')).code, 'SYNC-TVA-04', 'May twice');
  PERFORM t.today('2025-08-10');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is((t.prep_run('2025-06-01', '2025-06-30')).code, 'SYNC-TVA-04', 'June twice');
  RETURN NEXT is((t.prep_run('2025-07-01', '2025-07-31')).code, 'SYNC-TVA-13', 'July before June is validated');
  RETURN NEXT is((t.prep_run('2025-06-10', '2025-06-20')).code, 'SYNC-TVA-08', 'not a month');
  d1 := t.settle(r);
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L, %L)', d1, 'Start again'));
  RETURN NEXT is(((t.must('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$))::json ->> 'return_id')::uuid, r, 'the same return');
  d2 := t.settle(r);
  RETURN NEXT ok(d2 IS NOT NULL AND d2 <> d1, 'with a new draft');
  RETURN NEXT is((SELECT count(*) FROM tva.return), 3::bigint, 'April, May, June');
END $$;

CREATE FUNCTION test."F6-30 filing before validation, in the future or twice, and payment before filing: refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  r uuid;
BEGIN
  PERFORM t.pay(i, '2025-06-20');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is((t.run('aya', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''S-1'')', r))).code, 'SYNC-TVA-09', 'not validated');
  PERFORM t.validate(r);
  RETURN NEXT is((t.run('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))).code, 'SYNC-TVA-07', 'payment before filing');
  RETURN NEXT is((t.run('aya', format('SELECT tva.record_filing(%L, ''2025-07-11'', ''S-1'')', r))).code, 'SYNC-TVA-10', 'tomorrow');
  RETURN NEXT is((t.run('aya', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''S-1'')', r))).code, NULL, 'yesterday');
  RETURN NEXT is((t.run('aya', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''S-2'')', r))).code, 'SYNC-TVA-12', 'twice');
  RETURN NEXT is((t.run('ilyas', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''S-3'')', r))).code, '42501', 'accountant only');
END $$;

CREATE FUNCTION test."F6-31 a cash sale with no customer line is an item on its date, in both regimes"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  may uuid;
  jun uuid;
BEGIN
  PERFORM t.today('2025-05-25');
  PERFORM t.hand('CAI', '2025-05-20', '[["5161", 1200, 0], ["7111", 0, 1000, "T20"], ["4455", 0, 200, "T20"]]');
  PERFORM t.setting('2025-06-01', 'debits');
  PERFORM t.today('2025-07-10');
  PERFORM t.hand('CAI', '2025-06-20', '[["5161", 600, 0], ["7111", 0, 500, "T20"], ["4455", 0, 100, "T20"]]');
  may := t.vmonth('2025-05-01');
  jun := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.sections(may), 'collected T20 1000.00/200.00', 'May, encaissements');
  RETURN NEXT is(t.sections(jun), 'collected T20 500.00/100.00', 'June, débits');
END $$;

CREATE FUNCTION test."F6-32 a bank payment above the cash limit keeps its deduction"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'T-1', jsonb_build_array(t.pitem(5833.33)));
  r uuid;
BEGIN
  PERFORM t.pay(i, '2025-06-10');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'deductible_goods T20 5833.33/1166.67', 'no refused tax');
END $$;

CREATE FUNCTION test."F6-33 cash limits add up per supplier, per day and per month, in payment order"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.buy('Atlas', 'D-1', jsonb_build_array(t.pitem(2500)));
  b uuid := t.buy('Atlas', 'D-2', jsonb_build_array(t.pitem(2500)));
  c uuid := t.buy('Atlas', 'M-1', jsonb_build_array(t.pitem(38333.33)));
  d uuid := t.buy('Atlas', 'M-2', jsonb_build_array(t.pitem(4166.67)));
  r uuid;
BEGIN
  -- 3 000,00 then 3 000,00 on 10/06: the second crosses 5 000,00 and loses its whole TVA
  PERFORM t.pay(a, '2025-06-10', NULL, 'cash');
  PERFORM t.pay(b, '2025-06-10', NULL, 'cash');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'deductible_goods T20 2500.00/500.00 | deductible_goods T20 2500.00/500.00 refused 500.00', 'the second one loses');
  PERFORM t.today('2025-08-10');
  PERFORM t.validate(r);
  -- In July, under a 60 000,00 day: 46 000,00 then 5 000,00 cross the 50 000,00 month
  PERFORM t.must('ilyas', $q$SELECT tva.cash_limit_add('2025-07-01', 60000, 50000, 'whole')$q$);
  PERFORM t.pay(c, '2025-07-03', NULL, 'cash');
  PERFORM t.pay(d, '2025-07-20', NULL, 'cash');
  r := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(r), 'deductible_goods T20 38333.33/7666.67 | deductible_goods T20 4166.67/833.33 refused 833.33', 'the month crossed');
END $$;

CREATE FUNCTION test."F6-34 TVA draft checks: a TVA line without code, a TVA line in a locked period"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
  d uuid;
BEGIN
  d := t.hand_draft('CAI', '2025-06-20', '[["5161", 1200, 0], ["7111", 0, 1000, "T20"], ["4455", 0, 200]]');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code || ' ' || (r.message LIKE '%(SYNC-TVA-02)'), 'SYNC-ECR-15 true', 'no TVA code: listed at submit');
  -- submitted before May is locked, validated after
  d := t.hand_draft('CAI', '2025-05-20', '[["5161", 600, 0], ["7111", 0, 500, "T20"], ["4455", 0, 100, "T20"]]');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  INSERT INTO tva.lock (return_id, period_from, period_to) SELECT gen_random_uuid(), '2025-05-01', '2025-05-31';
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, 'SYNC-TVA-01', 'validation: its own code');
  PERFORM t.must('aya', format('SELECT core.draft_withdraw(%L)', d));
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code || ' ' || (r.message LIKE '%05/2025 is filed%(SYNC-TVA-01)'), 'SYNC-ECR-15 true', 'submit: listed');
END $$;

CREATE FUNCTION test."F6-35 first_unlocked_day is the day after the last locked period"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.must('aya', 'SELECT tva.first_unlocked_day()', 'sync_inv'), NULL, 'nothing locked');
  PERFORM t.vmonth('2025-05-01');
  PERFORM t.vmonth('2025-06-01');
  RETURN NEXT is(t.must('aya', 'SELECT tva.first_unlocked_day()', 'sync_inv'), '2025-07-01', 'after June');
  RETURN NEXT is((t.run('aya', 'SELECT tva.first_unlocked_day()')).code, '42501', 'inv only');
END $$;

CREATE FUNCTION test."F6-36 a credit note matched to its invoice makes no item; a refund counts negative"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid := t.sale(jsonb_build_array(t.sitem(1000), t.sitem(1000, 'T10')));
  j  uuid := t.sale(jsonb_build_array(t.sitem(200)));
  cn uuid;
  rf bigint;
  r  uuid;
BEGIN
  -- the T10 line credited in full: the invoice's 1 100,00 T10 matched off; the 1 200,00 paid is all T20
  cn := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"invoice_date": "2025-06-12", "items": [{"line_no": 2}]}'))::uuid;
  PERFORM t.post_draft(t.draft_of(cn));
  PERFORM t.pay(i, '2025-06-20');
  -- a paid sale, then a credit note on it refunded by bank
  PERFORM t.pay(j, '2025-06-11');
  cn := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', j, '{"invoice_date": "2025-06-24", "items": [{"line_no": 1, "unit_price": 50}]}'))::uuid;
  PERFORM t.post_draft(t.draft_of(cn));
  rf := t.hand('BQ', '2025-06-25', '[["3421", 60, 0, null, "Souk"], ["5141", 0, 60]]');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 60)', t.line_of(rf, '3421'), t.party_line(cn)));
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'collected T20 200.00/40.00 | collected T20 1000.00/200.00 | collected T20 -50.00/-10.00', 'the payments and the refund');
END $$;

CREATE FUNCTION test."F6-38 a return with TVA due is late until paid; paid on time it is not; a credit is never late for payment"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s uuid := t.sale(jsonb_build_array(t.sitem(2500)));
  p uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.pay(s, '2025-06-20');
  jun := t.vmonth('2025-06-01');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-07-10'', ''S-6'')', jun));
  PERFORM t.today('2025-08-01');
  RETURN NEXT is(t.r(jun, 'status || '' '' || late'), 'filed true', 'filed, unpaid on 01/08: late');
  PERFORM t.today('2025-07-30');
  RETURN NEXT is(t.r(jun, 'late'), 'false', 'not yet on 30/07');
  PERFORM t.post_draft(t.must('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', jun))::uuid);
  PERFORM t.today('2025-08-20');
  RETURN NEXT is(t.r(jun, 'status || '' '' || late || '' '' || paid_on'), 'paid false 2025-07-30', 'paid on 30/07: never late');
  p := t.buy('Atlas', 'L-1', jsonb_build_array(t.pitem(1000)), '2025-07-02');
  PERFORM t.pay(p, '2025-07-05');
  jul := t.vmonth('2025-07-01');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-08-20'', ''S-7'')', jul));
  PERFORM t.today('2025-09-30');
  RETURN NEXT is(t.r(jul, 'new_credit || '' '' || status || '' '' || late'), '200.00 filed false', 'a credit filed on time');
END $$;

CREATE FUNCTION test."F6-39 débits: an advance, its invoice, then the advance applied: 2 000 + 5 000 − 2 000"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  adv bigint;
  i   uuid;
  may uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.setting('2025-05-01', 'debits');
  PERFORM t.today('2025-05-20');
  adv := t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 12000, ''T20'', ''transfer'', ''VIR-ADV'', NULL, NULL, ''2025-05-10'')',
           t.party('Souk')))::uuid);
  PERFORM t.today('2025-08-10');
  i := t.sale(jsonb_build_array(t.sitem(25000)));
  PERFORM t.post_draft(t.must('aya', format('SELECT inv.advance_apply(%L, %s, 12000, ''2025-07-02'')', i, t.line_of(adv, '4421')))::uuid);
  PERFORM t.pay(i, '2025-07-05');
  may := t.vmonth('2025-05-01');
  jun := t.vmonth('2025-06-01');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.r(may, 'collected'), '2000.00', 'May: the advance');
  RETURN NEXT is(t.r(jun, 'collected'), '5000.00', 'June: the invoice');
  RETURN NEXT is(t.its(jul), 'collected T20 -10000.00/-2000.00', 'July: the advance applied');
END $$;

CREATE FUNCTION test."F6-40 refresh rebuilds the settlement only while it is editable, by its maker"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  b uuid := t.sale(jsonb_build_array(t.sitem(500)));
  r uuid;
  d uuid;
  n bigint;
BEGIN
  PERFORM t.pay(a, '2025-06-20');
  r := t.prep('2025-06-01', '2025-06-30');
  d := t.settle(r);
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.pay(b, '2025-06-25');
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', format('SELECT tva.refresh(%L)', r))).code, 'SYNC-ECR-10', 'submitted: withdraw it first');
  RETURN NEXT results_eq(format('SELECT category, action, object_type, object_id, user_email, reason FROM core.audit_log WHERE id > %s', n),
    format($q$VALUES ('refusal', 'tva_refresh', 'tva_return', %L, 'aya@sync.test', 'SYNC-ECR-10 Wrong state for this action (e.g. already validated)')$q$, r),
    'one refusal row');
  PERFORM t.must('aya', format('SELECT core.draft_withdraw(%L)', d));
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('youssef', format('SELECT tva.refresh(%L)', r))).code, 'SYNC-PERM-01', 'by its maker');
  RETURN NEXT results_eq(format('SELECT action, object_id, user_email, reason FROM core.audit_log WHERE id > %s', n),
    format($q$VALUES ('tva_refresh', %L, 'youssef@sync.test', 'SYNC-PERM-01 Not allowed for your role')$q$, r), 'one refusal row');
  PERFORM t.must('aya', format('SELECT tva.refresh(%L)', r));
  RETURN NEXT is((SELECT status FROM core.draft_entry WHERE id = d), 'discarded'::core.draft_status, 'the old draft discarded');
  RETURN NEXT is(t.lines(t.settle(r)), '4455 D 300.00 | 4456 C 300.00', 'the new one');
  PERFORM t.validate(r);
  RETURN NEXT is(EXISTS (SELECT 1 FROM tva.lock WHERE return_id = r), true, 'validates');
END $$;

CREATE FUNCTION test."F6-41 payment and non-deductible drafts are not taken for a settlement"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s uuid := t.sale(jsonb_build_array(t.sitem(5000)));
  p uuid := t.buy('Atlas', 'P-1', jsonb_build_array(t.pitem(5833.33)));
  r uuid;
  d uuid;
BEGIN
  PERFORM t.pay(s, '2025-06-20');
  PERFORM t.pay(p, '2025-06-21', NULL, 'cash');
  r := t.vmonth('2025-06-01');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''S-9'')', r));
  d := t.must('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))::uuid;
  RETURN NEXT is(t.lines(d), '4456 D 1000.00 | 5141 C 1000.00', 'the TVA due');
  RETURN NEXT is((SELECT meta -> 'tva' FROM core.draft_entry WHERE id = d), jsonb_build_object('return_id', r, 'kind', 'payment'), 'meta.tva');
  RETURN NEXT is(t.post_draft(d) IS NOT NULL, true, 'validates');
  RETURN NEXT is((t.run('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))).code, 'SYNC-TVA-12', 'once');
  RETURN NEXT is(t.post_draft(t.must('aya', format('SELECT tva.nonded_draft(%L, ''6111'')', r))::uuid) IS NOT NULL, true, 'non-deductible validates');
  RETURN NEXT is((SELECT count(*) FROM tva.lock), 1::bigint, 'one lock');
END $$;

CREATE FUNCTION test."F6-42 an invoice's tax is declared exactly once whatever the rounding"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  adv bigint;
  i   uuid;
  r   uuid;
BEGIN
  -- 100,00 TTC at T20: tax 16,67. Advance 33,33 → 5,55; the balance 66,67 → 11,12, not 11,11.
  adv := t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 33.33, ''T20'', ''transfer'', ''VIR-A'', NULL, NULL, ''2025-06-02'')',
           t.party('Souk')))::uuid);
  i := t.sale(jsonb_build_array(t.sitem(83.33)));
  PERFORM t.post_draft(t.must('aya', format('SELECT inv.advance_apply(%L, %s, 33.33, ''2025-06-12'')', i, t.line_of(adv, '4421')))::uuid);
  PERFORM t.pay(i, '2025-06-20');
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'collected T20 27.78/5.55 | collected T20 55.55/11.12', 'advance, then balance');
  RETURN NEXT is(t.r(r, 'collected'), '16.67', 'the invoice''s tax');
END $$;

CREATE FUNCTION test."F6-43 the deadline follows the deadline rule in force at the period end"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid := t.vmonth('2025-06-01');
BEGIN
  PERFORM t.must('ilyas', $q$SELECT tva.deadline_rule_add('2025-06-01', 1::smallint, 20::smallint)$q$);
  RETURN NEXT is(t.r(r, 'deadline'), '2025-07-20', '20/07');
  PERFORM t.today('2025-07-21');
  RETURN NEXT is(t.r(r, 'late'), 'true', 'late on 21/07');
  RETURN NEXT is((t.run('aya', $q$SELECT tva.deadline_rule_add('2025-08-01', 1::smallint, NULL)$q$)).code, '42501', 'finance manager only');
END $$;

CREATE FUNCTION test."F6-44 quarterly: the quarter of the settings, cut at the switch; the close waits at its end"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
BEGIN
  -- A fiscal year from 01/05: quarterly from 01/05, first quarter 01/05–30/06.
  PERFORM t.no_year();
  PERFORM t.today('2025-04-20');
  PERFORM t.must('ilyas', $q$SELECT core.fiscal_year_open('2025', '2025-05-01', '2026-04-30')$q$);
  PERFORM t.must('ilyas', $q$SELECT tva.setting_add('2025-05-01', 'encaissements', 'quarterly')$q$);
  PERFORM t.today('2025-07-10');
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(1000)), '2025-05-10'), '2025-05-20');
  RETURN NEXT is((t.prep_run('2025-05-01', '2025-05-31')).code, 'SYNC-TVA-08', 'May alone is not a period');
  RETURN NEXT is((t.prep_run('2025-04-01', '2025-06-30')).code, 'SYNC-TVA-08', 'nor the calendar quarter');
  RETURN NEXT is(t.must('ilyas', format('SELECT array_length(b, 1) FROM core.period_blockers(%s) b', t.month('2025-05-31'))), NULL,
                 'no return yet: nothing to wait for');
  r := t.prep('2025-05-01', '2025-06-30');
  RETURN NEXT is(t.must('ilyas', format('SELECT array_length(b, 1) FROM core.period_blockers(%s) b', t.month('2025-05-31'))), NULL,
                 'May, mid-quarter: nothing to wait for');
  RETURN NEXT is(t.must('ilyas', format('SELECT b[1] FROM core.period_blockers(%s) b', t.month('2025-06-30'))),
                 'TVA return for 01/05/2025–30/06/2025 is not validated', 'June ends the quarter');
  PERFORM t.today('2025-10-10');
  PERFORM t.validate(r);
  RETURN NEXT is((t.prep_run('2025-07-01', '2025-09-30')).code, NULL, 'then the calendar quarter');
END $$;

CREATE FUNCTION test."F6-45 a nil return is validated when prepared, with no settlement"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
  j json;
BEGIN
  PERFORM t.hand('CAI', '2025-06-03', '[["5161", 1000, 0], ["7111", 0, 1000, "EXO"]]');
  j := t.must('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)::json;
  r := (j ->> 'return_id')::uuid;
  RETURN NEXT is(j ->> 'draft_id', NULL, 'no draft');
  RETURN NEXT is(t.r(r, 'status || '' '' || due || '' '' || new_credit'), 'validated 0.00 0.00', 'validated');
  RETURN NEXT is(t.its(r), 'exempt_without_deduction EXO 1000.00/0.00', 'its items stored');
  RETURN NEXT is(t.must('aya', 'SELECT tva.first_unlocked_day()', 'sync_inv'), '2025-07-01', 'and locked');
END $$;

CREATE FUNCTION test."F6-46 the regime follows the invoice date when posting moves past a regime change"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i   uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.setting('2025-06-01', 'debits');
  PERFORM t.close_upto('2025-05-31');
  PERFORM t.today('2025-08-10');
  i := t.sale(jsonb_build_array(t.sitem(1000)), '2025-05-31');
  RETURN NEXT is((SELECT posting_date FROM inv.invoice WHERE id = i), '2025-06-01'::date, 'posted in June');
  PERFORM t.pay(i, '2025-07-05');
  PERFORM t.vmonth('2025-05-01');
  jun := t.vmonth('2025-06-01');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.r(jun, 'collected'), '0.00', 'not in June under débits');
  RETURN NEXT is(t.its(jul), 'collected T20 1000.00/200.00', 'in July, paid, under encaissements');
END $$;

CREATE FUNCTION test."F6-47 sub-accounts of a TVA account have its role and are settled each on their own"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
  s bigint;
  p bigint;
  r uuid;
  res t.result;
BEGIN
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('SALE')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('SALE_CREDIT')$q$);
  INSERT INTO core.account (number, label, parent, needs_party) VALUES ('44551', 'TVA facturée 20 %', '4455', false),
                                                                      ('44552', 'TVA facturée 10 %', '4455', false);
  res := t.run('aya', format('SELECT core.draft_submit(%L)', t.hand_draft('OD', '2025-06-15', '[["44551", 100, 0], ["7111", 0, 100]]')));
  RETURN NEXT is(res.code || ' ' || (res.message LIKE '%(SYNC-TVA-02)%'), 'SYNC-ECR-15 true', 'a code is needed on 44551');
  PERFORM t.today('2025-05-31');
  -- a cash sale on 44551, a hand sale on 44552 paid, an advance (no TVA account of its own)
  e := t.hand('CAI', '2025-05-10', '[["5161", 1200, 0], ["7111", 0, 1000, "T20"], ["44551", 0, 200, "T20"]]');
  s := t.hand('VTE', '2025-05-12', '[["3421", 600, 0, null, "Souk"], ["7111", 0, 500, "T20"], ["44552", 0, 100, "T20"]]');
  p := t.hand('BQ', '2025-05-15', '[["5141", 600, 0], ["3421", 0, 600, null, "Souk"]]');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 600)', t.line_of(s, '3421'), t.line_of(p, '3421')));
  PERFORM t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 1200, ''T20'', ''transfer'', ''VIR-47'', NULL, NULL, ''2025-05-18'')',
            t.party('Souk')))::uuid);
  PERFORM t.today('2025-07-10');
  r := t.prep('2025-05-01', '2025-05-31');
  RETURN NEXT is(t.lines(t.settle(r)), '44551 D 400.00 | 44552 D 100.00 | 4456 C 500.00', 'each on its own; the advance on the first');
  PERFORM t.validate(r);
  RETURN NEXT is((t.run('postgres', format(
    'INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit) VALUES (%s, 9, ''44551'', 0, 1)', e))).code,
    'SYNC-TVA-01', 'walled');
END $$;

CREATE FUNCTION test."F6-48 an asset purchase paid is a deduction on assets"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a bigint;
  p bigint;
  r uuid;
BEGIN
  a := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(''PUR_ASSET'', %L)', jsonb_build_object('date', '2025-06-10', 'piece_ref', 'IMMO-1',
         'party_id', t.party('Atlas'), 'items', jsonb_build_array(jsonb_build_object('ht', 10000, 'tva_code', 'T20', 'accounts', '{"asset": "2332"}'::jsonb)))))::uuid);
  p := t.hand('BQ', '2025-06-20', '[["4481", 12000, 0, null, "Atlas"], ["5141", 0, 12000]]');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 12000)', t.line_of(p, '4481'), t.line_of(a, '4481')));
  PERFORM t.must('aya', format('SELECT inv.payment_evidence_add(%s, ''transfer'', ''VIR-AS'')', p));
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'deductible_assets T20 10000.00/2000.00', 'on assets');
  RETURN NEXT is(t.lines(t.settle(r)), '34551 C 2000.00 | 3456 D 2000.00', 'settled on 34551');
END $$;

CREATE FUNCTION test."F6-49 a compensation settles an invoice like a payment"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  o bigint := t.hand('OD', '2025-06-25', '[["4411", 1200, 0, null, "Souk"], ["3421", 0, 1200, null, "Souk"]]');
  r uuid;
BEGIN
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.party_line(i), t.line_of(o, '3421')));
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'collected T20 1000.00/200.00', 'collected at its date');
END $$;

CREATE FUNCTION test."F6-50 cash limits count every cash entry to the supplier, with or without its record"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'K-50', jsonb_build_array(t.pitem(3333.33)));
  r uuid;
BEGIN
  -- 4 000,00 cash by hand, no record yet, then 4 000,00 through an invoice payment the same day: the second loses
  PERFORM t.hand('CAI', '2025-06-10', '[["4411", 4000, 0, null, "Atlas"], ["5161", 0, 4000]]');
  PERFORM t.pay(i, '2025-06-10', NULL, 'cash');
  -- a cash purchase of 6 000,00 TTC from Atlas on 20/06: above the day limit by itself
  PERFORM t.post_draft(t.must('aya', format('SELECT core.draft_from_template(''PUR_CASH'', %L)', jsonb_build_object('date', '2025-06-20', 'piece_ref', 'TK-1',
            'party_id', t.party('Atlas'), 'items', jsonb_build_array(jsonb_build_object('ht', 5000, 'tva_code', 'T20', 'accounts', '{"expense": "6111"}'::jsonb)))))::uuid);
  r := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(r), 'deductible_goods T20 3333.33/666.67 refused 666.67 | deductible_goods T20 5000.00/0.00 | deductible_goods T20 0.00/1000.00 refused 1000.00',
                 'both lose their TVA');
  RETURN NEXT is(t.must('aya', format($q$SELECT supplier || ' ' || ht || ' ' || tva || ' ' || payment_method FROM tva.v_releve_deductions
                                          WHERE return_id = %L AND invoice_ref = 'TK-1'$q$, r)), 'Atlas 5000.00 0.00 cash', 'the cash purchase names its supplier');
END $$;

CREATE FUNCTION test."F6-51 a payment undone and its invoice credited in full: minus the declared tax"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  e bigint := t.pay(i, '2025-06-20');
  c uuid;
  jun uuid;
  jul uuid;
BEGIN
  jun := t.vmonth('2025-06-01');
  RETURN NEXT is(t.r(jun, 'collected'), '200.00', 'June: the payment');
  PERFORM t.today('2025-07-20');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE credit_line_id = t.line_of(e, '3421')), 'To refund'));
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"invoice_date": "2025-07-20"}'))::uuid;
  PERFORM t.post_draft(t.draft_of(c));
  PERFORM t.today('2025-08-10');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(jul), 'collected T20 -1000.00/-200.00', 'July: the payment undone');
  RETURN NEXT is(t.r(jul, 'collected'), '-200.00', 'the sale, cancelled, owes nothing');
END $$;

CREATE FUNCTION test."F6-52 a credit note of an exempt item is not a payment"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p uuid := t.buy('Atlas', 'F-52', jsonb_build_array(t.pitem(100), t.pitem(100, 'EXO')));
  c uuid;
  jun uuid;
BEGIN
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', p, '{"supplier_number": "AV-52", "invoice_date": "2025-06-15", "items": [{"line_no": 2}]}'))::uuid;
  PERFORM t.post_draft(t.draft_of(c));
  jun := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(jun), NULL, 'nothing paid: nothing deducted');
  PERFORM t.validate(jun);
  PERFORM t.today('2025-08-10');
  PERFORM t.pay(p, '2025-07-05');
  RETURN NEXT is(t.its(t.prep('2025-07-01', '2025-07-31')), 'deductible_goods T20 100.00/20.00', 'paid: the tax in full');
END $$;

CREATE FUNCTION test."F6-53 cash refused, then the payment undone: nothing deducted either way"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.buy('Atlas', 'F-53A', jsonb_build_array(t.pitem(5000)));
  b uuid := t.buy('Atlas', 'F-53B', jsonb_build_array(t.pitem(5000)));
  ea bigint;
  eb bigint;
  jun uuid;
BEGIN
  PERFORM t.today('2025-06-25');
  ea := t.pay(a, '2025-06-20', NULL, 'cash');
  eb := t.pay(b, '2025-06-21', NULL, 'cash');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE debit_line_id = t.line_of(ea, '4411')), 'Wrong invoice'));
  PERFORM t.today('2025-07-10');
  jun := t.vmonth('2025-06-01');
  RETURN NEXT is(t.its(jun), 'deductible_goods T20 5000.00/1000.00 refused 1000.00', 'June: undone in June, A is not there; B above the day limit');
  PERFORM t.today('2025-07-20');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE debit_line_id = t.line_of(eb, '4411')), 'Wrong invoice'));
  PERFORM t.today('2025-08-10');
  RETURN NEXT is(t.its(t.prep('2025-07-01', '2025-07-31')), 'deductible_goods T20 -5000.00/-1000.00 refused -1000.00',
                 'July: B undone gives back the refused tax too, so 0 deducted');
END $$;

CREATE FUNCTION test."F6-54 debits: an application takes the tax of the advance it is matched to now"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a20 bigint;
  a10 bigint;
  i   uuid;
  ap  bigint;
  jun uuid;
BEGIN
  PERFORM t.setting('2025-06-01', 'debits');
  a20 := t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 120, ''T20'', ''transfer'', ''VIR-A20'', NULL, NULL, ''2025-06-05'')', t.party('Souk')))::uuid);
  a10 := t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 120, ''T10'', ''transfer'', ''VIR-A10'', NULL, NULL, ''2025-06-05'')', t.party('Souk')))::uuid);
  i := t.sale(jsonb_build_array(t.sitem(1000)));
  ap := t.post_draft(t.must('aya', format('SELECT inv.advance_apply(%L, %s, 120, ''2025-06-12'')', i, t.line_of(a20, '4421')))::uuid);
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE credit_line_id = t.line_of(a20, '4421')), 'Wrong advance'));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 120)', t.line_of(ap, '4421'), t.line_of(a10, '4421')));
  jun := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(tax_code || ' ' || base || '/' || tax, ', ') FROM tva.v_item WHERE return_id = %L AND tax < 0$q$, jun)),
                 'T10 -109.09/-10.91', 'the T10 advance applied');
END $$;

CREATE FUNCTION test."F6-55 a match undone before it is declared makes no item"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale(jsonb_build_array(t.sitem(100)));
  b uuid := t.sale(jsonb_build_array(t.sitem(100)), '2025-06-12');
  e bigint := t.pay(a, '2025-06-20');
  jun uuid;
BEGIN
  PERFORM t.today('2025-07-05');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE credit_line_id = t.line_of(e, '3421')), 'Wrong invoice'));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 120)', t.party_line(b), t.line_of(e, '3421')));
  PERFORM t.today('2025-07-10');
  jun := t.prep('2025-06-01', '2025-06-30');
  RETURN NEXT is(t.its(jun), 'collected T20 100.00/20.00', 'June: one payment, one tax');
  PERFORM t.validate(jun);
  PERFORM t.today('2025-08-10');
  RETURN NEXT is(t.its(t.prep('2025-07-01', '2025-07-31')), NULL, 'July: nothing to correct');
END $$;

CREATE FUNCTION test."F6-57 a setting never makes a later row a change off a year start; any deadline offset"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.must('ilyas', $q$SELECT tva.setting_add('2026-02-01', 'encaissements', 'monthly')$q$);
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.setting_add('2026-01-01', 'encaissements', 'quarterly')$q$)).code, 'SYNC-TVA-05',
                 'a quarterly January would make February a change off a year start');
  RETURN NEXT is((t.run('ilyas', $q$SELECT tva.deadline_rule_add('2025-08-01', 13::smallint, NULL)$q$)).code, NULL, 'a deadline 13 months after');
END $$;

CREATE FUNCTION test."F6-58 quarterly lapses for a year whose year before reached 1 000 000 MAD"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.must('ilyas', $q$SELECT tva.setting_add('2026-01-01', 'encaissements', 'quarterly')$q$);
  PERFORM t.sale(jsonb_build_array(t.sitem(1000000)));
  PERFORM t.opening_draft();
  PERFORM t.today('2026-04-10');
  RETURN NEXT is((t.prep_run('2026-01-01', '2026-03-31')).code, 'SYNC-TVA-08', '2025 reached 1 000 000: no quarter in 2026');
  RETURN NEXT is((t.prep_run('2026-01-01', '2026-01-31')).code, NULL, 'months instead');
END $$;

CREATE FUNCTION test."F6-59 an excluded expense on a mixed invoice adds nothing to the deduction"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'MIX-6', jsonb_build_array(t.pitem(1000), t.pitem(1000, 'T20', '6143')));
BEGIN
  PERFORM t.pay(i, '2025-06-20');
  RETURN NEXT is(t.its(t.prep('2025-06-01', '2025-06-30')), 'deductible_goods T20 1000.00/200.00', 'the 6143 line is no base');
END $$;

CREATE FUNCTION test."F6-60 draft checks: one side per entry, a dated rate, no deduction from a supplier without ICE either way"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
BEGIN
  d := t.hand_draft('OD', '2025-06-10', '[["3421", 1200, 0, null, "Souk"], ["7111", 0, 1000, "T20"], ["4455", 0, 200, "T20"],
                                         ["6111", 500, 0, "T20"], ["34552", 100, 0, "T20"], ["4411", 0, 600, null, "Atlas"]]');
  RETURN NEXT ok((t.run('aya', format('SELECT core.draft_submit(%L)', d))).message LIKE '%(SYNC-TVA-15)%', 'a sale and a purchase in one entry');
  INSERT INTO core.tva_code (code, label, treatment) VALUES ('TX', 'New taxable code', 'taxable');
  d := t.hand_draft('BQ', '2025-06-05', '[["5141", 1200, 0], ["4421", 0, 1200, "TX", "Souk"]]');
  RETURN NEXT ok((t.run('aya', format('SELECT core.draft_submit(%L)', d))).message LIKE '%No TVA rate TX on date 05/06/2025 (SYNC-RULE-01)%', 'a code with no rate');
  d := t.hand_draft('ACH', '2025-06-06', '[["4411", 600, 0, null, "Hassan"], ["6111", 0, 500, "T20"], ["34552", 0, 100, "T20"]]');
  RETURN NEXT ok((t.run('aya', format('SELECT core.draft_submit(%L)', d))).message LIKE '%(SYNC-TVA-14)%', 'a deduction given back by a supplier without ICE');
END $$;

CREATE FUNCTION test."F6-61 a credit note matched in parts takes its tax off once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  c uuid;
BEGIN
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"invoice_date": "2025-06-12", "items": [{"line_no": 1, "unit_price": 83.33}]}'))::uuid;
  PERFORM t.post_draft(t.draft_of(c));
  PERFORM t.today('2025-06-17');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE credit_line_id = t.party_line(c)), 'Split credit'));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 50)', t.party_line(i), t.party_line(c)));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 50)', t.party_line(i), t.party_line(c)));
  PERFORM t.today('2025-07-10');
  PERFORM t.pay(i, '2025-06-20');
  RETURN NEXT is(t.its(t.prep('2025-06-01', '2025-06-30')), 'collected T20 916.67/183.33', 'as one match of 100,00');
END $$;

CREATE FUNCTION test."F6-62 a credit note that completes a settlement declares what is left"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000), t.sitem(1000, 'T10')));
  c uuid;
  jun uuid;
  jul uuid;
BEGIN
  PERFORM t.pay(i, '2025-06-20', 1200);
  jun := t.vmonth('2025-06-01');
  RETURN NEXT is(t.r(jun, 'collected'), '156.52', 'June: 1 200,00 of 2 300,00 paid');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"invoice_date": "2025-07-05", "items": [{"line_no": 2}]}'))::uuid;
  PERFORM t.post_draft(t.draft_of(c));
  PERFORM t.today('2025-08-10');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(jul), 'collected T10 -521.74/-52.17 | collected T20 478.26/95.65', 'July: the T10 tax back, the rest of the T20');
  RETURN NEXT is(t.r(jul, 'collected'), '43.48', '200,00 declared in all');
END $$;

CREATE FUNCTION test."F6-63 an advance applied last completes the invoice's tax to the cent"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  adv bigint := t.post_draft(t.must('aya', format($q$SELECT inv.advance_draft(%L, 33.33, 'T20', 'transfer', 'A33', NULL, NULL, '2025-06-02')$q$,
                                                    t.party('Souk')))::uuid);
  i   uuid := t.sale(jsonb_build_array(t.sitem(83.33)));
BEGIN
  PERFORM t.pay(i, '2025-06-11', 66.67);
  PERFORM t.post_draft(t.must('aya', format($q$SELECT inv.advance_apply(%L, %s, 33.33, '2025-06-12')$q$, i, t.line_of(adv, '4421')))::uuid);
  RETURN NEXT is(t.r(t.prep('2025-06-01', '2025-06-30'), 'collected'), '16.67', 'the invoice''s 16,67');
END $$;

CREATE FUNCTION test."F6-64 an application no longer matched to an advance settles nothing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  adv bigint := t.post_draft(t.must('aya', format($q$SELECT inv.advance_draft(%L, 120, 'T20', 'transfer', 'A20', NULL, NULL, '2025-06-05')$q$,
                                                    t.party('Souk')))::uuid);
  i   uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  ap  bigint;
BEGIN
  ap := t.post_draft(t.must('aya', format($q$SELECT inv.advance_apply(%L, %s, 120, '2025-06-12')$q$, i, t.line_of(adv, '4421')))::uuid);
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE debit_line_id = t.line_of(ap, '4421')), 'Undo advance'));
  RETURN NEXT is(t.r(t.prep('2025-06-01', '2025-06-30'), 'collected'), '20.00', 'the advance only, no second receipt');
END $$;

CREATE FUNCTION test."F6-65 debits: an application split between advances, then undone after its return"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a20 bigint;
  a10 bigint;
  i   uuid;
  ap  bigint;
  jun uuid;
BEGIN
  PERFORM t.setting('2025-06-01', 'debits');
  a20 := t.post_draft(t.must('aya', format($q$SELECT inv.advance_draft(%L, 120, 'T20', 'transfer', 'A20', NULL, NULL, '2025-06-05')$q$, t.party('Souk')))::uuid);
  a10 := t.post_draft(t.must('aya', format($q$SELECT inv.advance_draft(%L, 120, 'T10', 'transfer', 'A10', NULL, NULL, '2025-06-06')$q$, t.party('Souk')))::uuid);
  i := t.sale(jsonb_build_array(t.sitem(1000)));
  ap := t.post_draft(t.must('aya', format($q$SELECT inv.advance_apply(%L, %s, 120, '2025-06-12')$q$, i, t.line_of(a20, '4421')))::uuid);
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE credit_line_id = t.line_of(a20, '4421')), 'Split'));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 60)', t.line_of(ap, '4421'), t.line_of(a20, '4421')));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 60)', t.line_of(ap, '4421'), t.line_of(a10, '4421')));
  jun := t.vmonth('2025-06-01');
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(tax_code || ' ' || base || '/' || tax, ', ' ORDER BY tax_code) FROM tva.v_item
                                           WHERE return_id = %L AND tax < 0$q$, jun)),
                 'T10 -54.54/-5.46, T20 -50.00/-10.00', 'each advance for its 60,00');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', a.id, 'Undo'))
     FROM inv.v_allocation_active a WHERE a.debit_line_id = t.line_of(ap, '4421');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE credit_line_id = t.line_of(ap, '3421')), 'Undo'));
  PERFORM t.today('2025-08-10');
  RETURN NEXT is(t.its(t.prep('2025-07-01', '2025-07-31')), 'collected T10 54.54/5.46 | collected T20 50.00/10.00', 'undone: given back');
END $$;

CREATE FUNCTION test."F6-66 a bank payment with a fee is a payment, and its fee a deduction"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'BANK-13', jsonb_build_array(t.pitem(1000)));
  p bigint := t.hand('BQ', '2025-06-15', '[["4411", 1200, 0, null, "Atlas"], ["6147", 100, 0, "T20"], ["34552", 20, 0, "T20"], ["5141", 0, 1320]]');
BEGIN
  PERFORM t.must('aya', format($q$SELECT inv.payment_evidence_add(%s, 'transfer', 'V-13')$q$, p));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.line_of(p, '4411'), t.party_line(i)));
  RETURN NEXT is(t.r(t.prep('2025-06-01', '2025-06-30'), 'deductible_goods'), '220.00', 'the invoice''s 200,00 and the fee''s 20,00');
END $$;

CREATE FUNCTION test."F6-67 cash paid from a sub-account of the cash account counts toward the limits"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('51611', 'Till 1')$q$);
  PERFORM t.hand('CAI', '2025-06-20', '[["6111", 5000, 0, "T20"], ["34552", 1000, 0, "T20"], ["51611", 0, 6000, null, "Atlas"]]');
  RETURN NEXT is(t.r(t.prep('2025-06-01', '2025-06-30'), 'deductible_goods'), '0.00', '6 000,00 above the day limit: refused');
END $$;

CREATE FUNCTION test."F6-68 one cash entry to two suppliers counts each its own"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'C17', jsonb_build_array(t.pitem(2500)));
  p bigint := t.hand('CAI', '2025-06-10', '[["4411", 3000, 0, null, "Atlas"], ["4411", 3000, 0, null, "Hassan"], ["5161", 0, 6000]]');
BEGIN
  PERFORM t.must('aya', format($q$SELECT inv.payment_evidence_add(%s, 'cash')$q$, p));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 3000)', t.line_of(p, '4411'), t.party_line(i)));
  RETURN NEXT is(t.its(t.prep('2025-06-01', '2025-06-30')), 'deductible_goods T20 2500.00/500.00', '3 000,00 to Atlas: under the limit');
END $$;

CREATE FUNCTION test."F6-69 an unmatch gives back the refused tax its match stored"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'C18', jsonb_build_array(t.pitem(5000)));
  e bigint := t.pay(i, '2025-06-18', NULL, 'cash');
BEGIN
  RETURN NEXT is(t.its(t.vmonth('2025-06-01')), 'deductible_goods T20 5000.00/1000.00 refused 1000.00', 'June: refused');
  PERFORM t.must('ilyas', $q$SELECT tva.cash_limit_add('2025-06-01', 10000, 50000, 'whole')$q$);
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE debit_line_id = t.line_of(e, '4411')), 'Wrong invoice'));
  PERFORM t.today('2025-08-10');
  RETURN NEXT is(t.its(t.prep('2025-07-01', '2025-07-31')), 'deductible_goods T20 -5000.00/-1000.00 refused -1000.00', 'July: the same, back, whatever the limits now');
END $$;

CREATE FUNCTION test."F6-70 preparing lists the items it does not count"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'N19', jsonb_build_array(t.pitem(1000)));
  p bigint := t.hand('BQ', '2025-06-10', '[["4411", 1200, 0, null, "Atlas"], ["5141", 0, 1200]]');
  w json;
BEGIN
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.line_of(p, '4411'), t.party_line(i)));
  w := t.must('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)::json -> 'warnings' -> 'not_counted';
  RETURN NEXT is((w -> 0 ->> 'status') || ' ' || (w -> 0 ->> 'tax'), 'no_evidence 200.00', 'the payment without its record, listed though the return is nil');
END $$;

CREATE FUNCTION test."F6-71 a deduction expires 12 months after its payment month, base and tax"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p bigint := t.hand('BQ', '2025-01-15', '[["4411", 1200, 0, null, "Atlas"], ["5141", 0, 1200]]');
  i uuid := t.buy('Atlas', 'E20', jsonb_build_array(t.pitem(1000)), '2025-05-05');
  e bigint := t.hand('CAI', '2025-05-15', '[["6111", 1000, 0, "T20"], ["34552", 200, 0, "T20"], ["5161", 0, 1200, null, "Atlas"]]');
BEGIN
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.line_of(p, '4411'), t.party_line(i)));
  PERFORM t.must('aya', format($q$SELECT inv.payment_evidence_add(%s, 'transfer', 'V-20')$q$, p));
  RETURN NEXT is((SELECT status FROM tva.return_candidates('2026-02-01', '2026-02-28') WHERE allocation_id IS NOT NULL), 'expired',
                 'paid in January 2025, matched in May: expired after January 2026');
  RETURN NEXT is((SELECT string_agg(status, ',') FROM tva.return_candidates('2026-06-01', '2026-06-30') WHERE entry_id = e), 'expired,expired',
                 'the base line expires with its tax');
END $$;

CREATE FUNCTION test."F6-72 only the maker of a discarded settlement prepares it again"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
BEGIN
  PERFORM t.hand('CAI', '2025-06-12', '[["5161", 1200, 0], ["7111", 0, 1000, "T20"], ["4455", 0, 200, "T20"]]');
  r := t.prep('2025-06-01', '2025-06-30');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L, %L)', t.settle(r), 'Rebuild'));
  RETURN NEXT is((t.run('youssef', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)).code, 'SYNC-PERM-01', 'another accountant');
  RETURN NEXT is((t.run('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)).code, NULL, 'its maker');
END $$;

CREATE FUNCTION test."F6-73 an unmatched payment is a warning under the regime of its date"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.no_year();
  PERFORM t.today('2025-04-20');
  PERFORM t.must('ilyas', $q$SELECT core.fiscal_year_open('2025', '2025-05-01', '2026-04-30')$q$);
  PERFORM t.setting('2025-05-01', 'encaissements', 'quarterly');
  PERFORM t.setting('2025-06-01', 'debits', 'quarterly');
  PERFORM t.today('2025-07-10');
  PERFORM t.hand('BQ', '2025-05-20', '[["5141", 300, 0], ["3421", 0, 300, null, "Souk"]]');
  RETURN NEXT is(json_array_length(t.must('aya', $q$SELECT tva.prepare('2025-05-01', '2025-06-30')$q$)::json -> 'warnings' -> 'unmatched_payments'), 1,
                 'received in May under encaissements');
END $$;

CREATE FUNCTION test."F6-74 a settlement moved off its period end is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
BEGIN
  PERFORM t.hand('CAI', '2025-06-12', '[["5161", 1200, 0], ["7111", 0, 1000, "T20"], ["4455", 0, 200, "T20"]]');
  r := t.prep('2025-06-01', '2025-06-30');
  PERFORM t.must('aya', format($q$UPDATE core.draft_entry SET entry_date = '2025-07-01' WHERE id = %L$q$, t.settle(r)));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', t.settle(r)));
  RETURN NEXT is((t.run('ilyas', t.approve(t.settle(r)))).code, 'SYNC-TVA-03', 'dated 01/07');
END $$;

CREATE FUNCTION test."F6-75 the TVA lock readers need a signed-in caller"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('sync_inv', 'SELECT tva.first_unlocked_day()')).code, 'SYNC-AUTH-03', 'first_unlocked_day');
  RETURN NEXT is((t.run('sync_inv', $q$SELECT tva.is_filed('2025-06-20')$q$)).code, 'SYNC-AUTH-03', 'is_filed');
END $$;

CREATE FUNCTION test."F6-76 the relevé prints a credit note at its invoice's rate"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'P44', jsonb_build_array(t.pitem(1000)), '2025-05-10');
  c uuid;
  e bigint;
  r uuid;
BEGIN
  PERFORM t.pay(i, '2025-05-20');
  PERFORM t.must('ilyas', $q$SELECT core.tva_rate_add('T20', 0.15, '2025-06-01', 'Rate change')$q$);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"supplier_number": "AV44", "invoice_date": "2025-06-05", "items": [{"line_no": 1, "unit_price": 100}]}'))::uuid;
  PERFORM t.post_draft(t.draft_of(c));
  e := t.hand('BQ', '2025-06-12', '[["5141", 120, 0], ["4411", 0, 120, null, "Atlas"]]');
  PERFORM t.must('aya', format($q$SELECT inv.payment_evidence_add(%s, 'transfer', 'RF-44')$q$, e));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 120)', t.party_line(c), t.line_of(e, '4411')));
  r := t.vmonth('2025-05-01');
  r := t.vmonth('2025-06-01');
  RETURN NEXT is(t.must('aya', format($q$SELECT ht || ' ' || tva || ' ' || (rate = 0.2) FROM tva.v_releve_deductions WHERE return_id = %L AND invoice_ref = 'AV44'$q$, r)),
                 '-100.00 -20.00 true', 'at the 20 % of 10/05');
END $$;

CREATE FUNCTION test."F6-77 the next deadline names a return not yet filed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.vmonth('2025-06-01');
  PERFORM t.today('2025-07-24');
  RETURN NEXT is((t.run('aya', $q$SELECT period_from || ' ' || days_left || ' ' || alert FROM tva.v_next_deadline$q$)).value, '2025-06-01 7 true',
                 'June, 7 days left');
END $$;

CREATE FUNCTION test."F6-78 a negative refused tax gives a non-deductible draft the other way"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'C18', jsonb_build_array(t.pitem(5000)));
  e bigint := t.pay(i, '2025-06-18', NULL, 'cash');
  jun uuid;
  r t.result;
BEGIN
  jun := t.vmonth('2025-06-01');
  PERFORM t.post_draft(t.must('aya', format('SELECT tva.nonded_draft(%L, %L)', jun, '6111'))::uuid);
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE debit_line_id = t.line_of(e, '4411')), 'Wrong invoice'));
  PERFORM t.today('2025-08-10');
  r := t.run('aya', format('SELECT tva.nonded_draft(%L, %L)', t.vmonth('2025-07-01'), '6111'));
  RETURN NEXT is(r.code, NULL, 'made');
  RETURN NEXT is(t.lines(btrim(r.value, '"')::uuid), '6111 C 1000.00 | 34552 D 1000.00', 'the June expense undone');
END $$;

CREATE FUNCTION test."F6-79 refused tax of both signs gives a balanced non-deductible draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'C18', jsonb_build_array(t.pitem(5000)));
  e bigint := t.pay(i, '2025-06-18', NULL, 'cash');
  a bigint;
  p bigint;
  r t.result;
BEGIN
  PERFORM t.vmonth('2025-06-01');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE debit_line_id = t.line_of(e, '4411')), 'Wrong invoice'));
  a := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'PUR_ASSET', jsonb_build_object('date', '2025-07-01', 'piece_ref', 'A56',
         'party_id', t.party('Atlas'), 'items', jsonb_build_array(jsonb_build_object('ht', 10000, 'tva_code', 'T20', 'accounts', jsonb_build_object('asset', '2340'))))))::uuid);
  p := t.hand('CAI', '2025-07-05', '[["4481", 12000, 0, null, "Atlas"], ["5161", 0, 12000]]');
  PERFORM t.must('aya', format($q$SELECT inv.payment_evidence_add(%s, 'cash')$q$, p));
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 12000)', t.line_of(p, '4481'), t.line_of(a, '4481')));
  PERFORM t.today('2025-08-10');
  r := t.run('aya', format('SELECT tva.nonded_draft(%L, %L)', t.vmonth('2025-07-01'), '6111'));
  RETURN NEXT is(t.lines(btrim(r.value, '"')::uuid), '6111 D 1000.00 | 34552 D 1000.00 | 34551 C 2000.00', 'each account its side');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', btrim(r.value, '"')))).code, NULL, 'balanced: it submits');
END $$;

CREATE FUNCTION test."F6-84 opening entries pass the lock; a month of a closed year is not prepared"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  an uuid;
  d  uuid;
  e  bigint;
  n  bigint;
BEGIN
  -- an unpaid sale under encaissements: its TVA stays on the collected account at year end
  PERFORM t.today('2025-12-20');
  PERFORM t.sale(jsonb_build_array(t.sitem(100)), '2025-12-10');
  an := t.opening_draft();
  RETURN NEXT ok(EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = an AND tva.is_tva_account(l.account_no)), 'the AN carries a TVA balance');
  PERFORM t.today('2026-02-05');
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', $q$SELECT tva.prepare('2025-12-01', '2025-12-31')$q$)).code, 'SYNC-ECR-07', 'December 2025: its year is closed');
  RETURN NEXT results_eq(format('SELECT category, action, object_id FROM core.audit_log WHERE id > %s', n),
    $q$VALUES ('refusal', 'tva_prepare', '2025-12-01/2025-12-31')$q$, 'one refusal row');
  RETURN NEXT is((SELECT count(*) FROM tva.return), 0::bigint, 'no return');
  RETURN NEXT is((t.must('aya', $q$SELECT tva.prepare('2026-01-01', '2026-01-31')$q$))::json ->> 'draft_id', NULL, 'January 2026: a nil return');
  RETURN NEXT ok(EXISTS (SELECT 1 FROM tva.lock k WHERE '2026-01-01'::date BETWEEN k.period_from AND k.period_to), 'its lock covers the AN date');
  RETURN NEXT ok(NOT EXISTS (SELECT 1 FROM core.draft_line WHERE draft_id = an AND tax_code IS NOT NULL), 'the AN has no tax code');
  RETURN NEXT is(t.must('ilyas', format($q$SELECT count(*) FROM core.draft_problems(%L) WHERE severity = 'block'$q$, an)), '0',
                 'no blocker on it');
  RETURN NEXT is((t.run('ilyas', t.approve(an))).code, NULL, 'the opening entries still validate');
  e := (SELECT id FROM core.entry WHERE draft_id = an);
  RETURN NEXT is((t.run('postgres', format(
    'INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit, tax_code) VALUES (%s, 99, ''4455'', 0, 1, ''T20'')', e))).code,
    'SYNC-TVA-01', 'a coded line on the AN entry is still walled');
  RETURN NEXT is((t.run('postgres', format(
    'INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit) VALUES (%s, 99, ''4455'', 0, 1)', e))).code,
    'SYNC-ECR-00', 'an uncoded one passes the wall, only the seal refuses it');
  -- an AN draft with a coded line is not exempt (built here by hand; the builder never codes a line)
  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, created_by)
  VALUES ('AN', '2026-01-01', 'Coded AN', 'AN-X', (SELECT id FROM core.app_user WHERE role = 'system')) RETURNING id INTO d;
  INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code)
  VALUES (d, 1, '5161', 1, 0, NULL), (d, 2, '4455', 0, 1, 'T20');
  RETURN NEXT is(t.must('ilyas', format($q$SELECT count(*) FROM core.draft_problems(%L) WHERE message LIKE '%%SYNC-TVA-01%%'$q$, d)), '1',
                 'a coded AN draft gets the tva_locked blocker');
  d := t.must('aya', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('CAI', '2026-01-20', 'Sale', 'T-2') RETURNING id$q$);
  PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code)
    VALUES (%1$L, 1, '5161', 120, 0, NULL), (%1$L, 2, '7111', 0, 100, 'T20'), (%1$L, 3, '4455', 0, 20, 'T20')$q$, d));
  RETURN NEXT is((SELECT r.code || ' ' || (r.message LIKE '%SYNC-TVA-01%') FROM t.run('aya', format('SELECT core.draft_submit(%L)', d)) r),
                 'SYNC-ECR-15 true', 'while a coded line in that month is walled (SYNC-TVA-01)');
END $$;

CREATE FUNCTION test."F6-85 a refused preparation leaves one refusal row and nothing else"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n      bigint;
  counts text := $q$SELECT format('%s %s %s', (SELECT count(*) FROM tva.return), (SELECT count(*) FROM tva.lock),
                                   (SELECT count(*) FROM core.draft_entry))$q$;
  before text;
  r      uuid;
  d      uuid;
  an     uuid;
  res    t.result;
BEGIN
  EXECUTE counts INTO before;
  -- a period in no fiscal year, before any return (so the period order doesn't answer first)
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', $q$SELECT tva.prepare('2024-12-01', '2024-12-31')$q$)).code, 'SYNC-ECR-07', 'December 2024: in no fiscal year');
  RETURN NEXT results_eq(format('SELECT category, action, object_type, object_id, user_email, reason FROM core.audit_log WHERE id > %s', n),
    $q$VALUES ('refusal', 'tva_prepare', 'tva_return', '2024-12-01/2024-12-31', 'aya@sync.test', 'SYNC-ECR-07 No open fiscal year for this date')$q$,
    'one refusal row');
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', $q$SELECT tva.prepare('2025-07-01', '2025-07-31')$q$)).code, 'SYNC-TVA-08', 'July has not ended');
  RETURN NEXT results_eq(format('SELECT action, object_id FROM core.audit_log WHERE id > %s', n),
    $q$VALUES ('tva_prepare', '2025-07-01/2025-07-31')$q$, 'one refusal row');
  RETURN NEXT is(t.must('postgres', counts), before, 'no return, lock or draft');

  -- A refusal after the work began: the settlement draft refused as it is created, once the return row exists.
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(1000))), '2025-06-20');
  EXECUTE counts INTO before;
  PERFORM set_config('t.fail', 'business', true);
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)).code, 'SYNC-ECR-14', 'June refused while it is built');
  RETURN NEXT is(t.must('postgres', counts), before, 'its return and draft undone');
  RETURN NEXT results_eq(format('SELECT action FROM core.audit_log WHERE id > %s', n), $q$VALUES ('tva_prepare')$q$, 'one refusal row only');
  PERFORM set_config('t.fail', 'technical', true);
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)).code, '22012', 'a technical error is raised');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE id > n), 0::bigint, 'with no refusal row');
  PERFORM set_config('t.fail', '', true);
  r := (t.must('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$))::json ->> 'return_id';
  d := t.settle(r);
  PERFORM set_config('t.fail', 'business', true);
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', format('SELECT tva.refresh(%L)', r))).code, 'SYNC-ECR-14', 'a refresh refused while it rebuilds');
  RETURN NEXT is((SELECT format('%s %s', t.settle(r) = d, status) FROM core.draft_entry WHERE id = d), 't draft', 'its old draft kept as it was');
  RETURN NEXT results_eq(format('SELECT action FROM core.audit_log WHERE id > %s', n), $q$VALUES ('tva_refresh')$q$, 'no discard row, one refusal row');
  PERFORM set_config('t.fail', '', true);

  -- the AN draft of a year with a TVA balance
  PERFORM t.today('2025-12-20');
  PERFORM t.sale(jsonb_build_array(t.sitem(100)), '2025-12-10');
  an := t.opening_draft();
  RETURN NEXT isnt(an, NULL, 'an AN draft with a TVA balance');

  -- the AN wrapper of tva_locked
  res := t.run('sync_engine', format($q$SELECT * FROM tva.check_locked_an(%L, 'approve')$q$, an));
  RETURN NEXT is(res.code, 'SYNC-AUTH-03', 'called without a user: refused');
  RETURN NEXT is((SELECT count(*) FROM core.draft_check WHERE code = 'tva_locked' AND plugin = 'tva'
                    AND fn = 'tva.check_locked_an(uuid,text)'::regprocedure), 1::bigint, 'and it is the registered check');
END $$;

-- F6-85: a settlement draft refused as it is created, when the test sets t.fail.
CREATE FUNCTION public.fail_settlement() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  IF NEW.meta #>> '{tva,kind}' = 'settlement' THEN
    IF current_setting('t.fail', true) = 'business' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'At most 500 lines per entry', HINT = 'SYNC-ECR-14';
    ELSIF current_setting('t.fail', true) = 'technical' THEN
      RAISE EXCEPTION USING ERRCODE = 'division_by_zero', MESSAGE = 'division by zero';
    END IF;
  END IF;
  RETURN NEW;
END
$$;
GRANT EXECUTE ON FUNCTION public.fail_settlement() TO PUBLIC;
CREATE TRIGGER z_fail BEFORE INSERT ON core.draft_entry FOR EACH ROW EXECUTE FUNCTION public.fail_settlement();

CREATE FUNCTION test."C9-8 an entry with TVA lines in a validated return reverses today, into the current return"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e   bigint := t.hand('CAI', '2025-05-20', '[["5161", 1200, 0], ["7111", 0, 1000, "T20"], ["4455", 0, 200, "T20"]]');
  d   uuid;
  r   t.result;
  rev bigint;
  jul uuid;
  may uuid;
BEGIN
  may := t.vmonth('2025-05-01');
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', d))).code, NULL, 'submitted');
  r := t.run('ilyas', t.approve(d));
  RETURN NEXT is(r.code, NULL, 'validated though May is locked');
  rev := r.value::bigint;
  RETURN NEXT is((SELECT entry_date FROM core.entry WHERE id = rev), '2025-07-10'::date, 'dated today');
  PERFORM t.vmonth('2025-06-01');
  PERFORM t.today('2025-08-10');
  jul := t.prep('2025-07-01', '2025-07-31');
  RETURN NEXT is(t.its(jul), 'collected T20 0/-200.00 | collected T20 -1000.00/0', 'its lines are items of July, against May''s');
  RETURN NEXT is(t.sections(jul), 'collected T20 -1000.00/-200.00', 'July''s collected TVA goes down by 200');
  RETURN NEXT is(t.its(may), 'collected T20 1000.00/0.00 | collected T20 0.00/200.00', 'May unchanged');
END $$;

CREATE FUNCTION test."F6-86 the settlement of a validated return is never reversed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  r uuid;
  e bigint;
  d uuid;
BEGIN
  PERFORM t.pay(i, '2025-06-20');
  r := t.vmonth('2025-06-10');
  e := (SELECT x.id FROM core.entry x WHERE x.draft_id = t.settle(r));
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_reverse(%s)', e))).code, 'SYNC-TVA-16', 'its reversal is refused');
  RETURN NEXT is(current_setting('response.status', true), '409', 'with HTTP 409');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log a WHERE a.category = 'refusal' AND a.reason LIKE 'SYNC-TVA-16 %'), 1::bigint,
                 'one refusal row');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry d WHERE d.reverses_entry_id = e), 0::bigint, 'no reversal draft');
  RETURN NEXT is(t.r(r, 'status'), 'validated', 'the return stays validated');
  -- A reversal draft made before the check existed (an upgrade) is refused at validation.
  DELETE FROM core.draft_check WHERE code = 'tva_reverse';
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  INSERT INTO core.draft_check (code, plugin, fn) VALUES ('tva_reverse', 'tva', 'tva.check_reverse(uuid, text)');
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, 'SYNC-TVA-16', 'its validation is refused');
  RETURN NEXT is((SELECT count(*) FROM core.entry x WHERE x.reverses_entry_id = e), 0::bigint, 'no reversing entry');
  RETURN NEXT is((SELECT count(*) FROM tva.lock k WHERE k.return_id = r), 1::bigint, 'the lock stays');
END $$;

CREATE FUNCTION test."F6-87 a reversed TVA payment leaves the return unpaid, and a new one can be drafted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid := t.sale(jsonb_build_array(t.sitem(1000)));
  r  uuid;
  p  bigint;
  d  t.result;
BEGIN
  PERFORM t.pay(i, '2025-06-20');
  r := t.vmonth('2025-06-10');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-07-05'', ''R-06'')', r));
  p := t.post_draft(t.must('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))::uuid);
  RETURN NEXT is(t.r(r, 'status'), 'paid', 'paid');
  PERFORM t.reversed(p);
  RETURN NEXT is(t.r(r, 'status') || ' ' || t.r(r, 'paid')::numeric, 'filed 0', 'the bounced payment reversed: filed, unpaid');
  d := t.run('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r));
  RETURN NEXT is(d.code, NULL, 'a new payment draft is accepted');
  IF d.code IS NOT NULL THEN
    RETURN;
  END IF;
  RETURN NEXT is(t.lines(btrim(d.value, '"')::uuid), '4456 D 200.00 | 5141 C 200.00', 'of the TVA due');
  PERFORM t.post_draft(btrim(d.value, '"')::uuid);
  RETURN NEXT is(t.r(r, 'status'), 'paid', 'paid again');
  RETURN NEXT is((t.run('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))).code, 'SYNC-TVA-12', 'and no third one');
END $$;

CREATE FUNCTION test."F6-88 a reversed non-deductible entry can be drafted again, once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid := t.buy('Atlas', 'C-1', jsonb_build_array(t.pitem(5833.33)), '2025-06-02');
  r  uuid;
  e  bigint;
  rv uuid;
  d  t.result;
BEGIN
  PERFORM t.pay(i, '2025-06-10', NULL, 'cash');
  r := t.validate(t.prep('2025-06-01', '2025-06-30'));
  e := t.post_draft(t.must('aya', format('SELECT tva.nonded_draft(%L, %L)', r, '6111'))::uuid);
  rv := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  RETURN NEXT is((t.run('aya', format('SELECT tva.nonded_draft(%L, %L)', r, '6111'))).code, 'SYNC-TVA-12',
                 'while its reversal waits, no second one');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', rv));
  PERFORM t.must('ilyas', t.approve(rv));
  d := t.run('aya', format('SELECT tva.nonded_draft(%L, %L)', r, '6111'));
  RETURN NEXT is(d.code, NULL, 'once reversed, a new one is accepted');
  IF d.code IS NOT NULL THEN
    RETURN;
  END IF;
  RETURN NEXT is(t.lines(btrim(d.value, '"')::uuid), '6111 D 1166.67 | 34552 C 1166.67', 'of the refused tax');
  RETURN NEXT is((t.run('aya', format('SELECT tva.nonded_draft(%L, %L)', r, '6111'))).code, 'SYNC-TVA-12', 'and no third one');
END $$;

CREATE FUNCTION test."F6-89 a cash entry with deductible TVA pays one supplier"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  buy  text := '[["6111", 2500, 0, "T20"], ["34552", 500, 0, "T20"], ["5161", 0, 3000, null, "%s"]]';
  two  text := '[["6111", 2500, 0, "T20"], ["34552", 500, 0, "T20"], ["6111", 2500, 0, "T20"], ["34552", 500, 0, "T20"], '
               '["5161", 0, 3000, null, "%s"], ["5161", 0, 3000, null, "%s"]]';
  res  t.result;
BEGIN
  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('supplier', 'Medina', true, '000000000000194');
  PERFORM t.hand('CAI', '2025-06-10', '[["4411", 4000, 0, null, "Atlas"], ["5161", 0, 4000]]');
  res := t.run('aya', format('SELECT core.draft_submit(%L)', t.hand_draft('CAI', '2025-06-10', format(two, 'Atlas', 'Medina')::jsonb)));
  RETURN NEXT is(res.code || ' ' || (res.message LIKE '%(SYNC-TVA-17)%'), 'SYNC-ECR-15 true', 'two suppliers, Atlas first: refused');
  res := t.run('aya', format('SELECT core.draft_submit(%L)', t.hand_draft('CAI', '2025-06-10', format(two, 'Medina', 'Atlas')::jsonb)));
  RETURN NEXT is(res.code || ' ' || (res.message LIKE '%(SYNC-TVA-17)%'), 'SYNC-ECR-15 true', 'Medina first: refused too');
  -- one entry per supplier: the same refusal whatever their order
  PERFORM t.hand('CAI', '2025-06-10', format(buy, 'Atlas')::jsonb);
  PERFORM t.hand('CAI', '2025-06-10', format(buy, 'Medina')::jsonb);
  PERFORM t.hand('CAI', '2025-06-12', '[["4411", 4000, 0, null, "Atlas"], ["5161", 0, 4000]]');
  PERFORM t.hand('CAI', '2025-06-12', format(buy, 'Medina')::jsonb);
  PERFORM t.hand('CAI', '2025-06-12', format(buy, 'Atlas')::jsonb);
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(item_date || ' ' || refused, ', ' ORDER BY item_date)
                                          FROM (SELECT item_date, sum(refused_tax) AS refused FROM tva.v_item WHERE return_id = %L
                                                 GROUP BY item_date) x$q$, t.prep('2025-06-01', '2025-06-30'))),
                 '2025-06-10 500.00, 2025-06-12 500.00', 'Atlas loses its 500,00 on each day, Medina keeps its own');
END $$;

CREATE FUNCTION test."F6-90 the payment of a return pays its whole TVA due, from the bank or the cash"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
  d uuid;
  x record;
  s t.result;
  b text := 'A TVA payment moves the whole TVA due, 1 000,00, out of a bank or cash account (SYNC-TVA-18)';
BEGIN
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(5000))), '2025-06-20');
  r := t.vmonth('2025-06-01');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''S-9'')', r));
  d := t.must('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))::uuid;
  RETURN NEXT is(t.lines(d), '4456 D 1000.00 | 5141 C 1000.00', 'as made');
  FOR x IN SELECT * FROM (VALUES
      ('charged to an expense', NULL, '[{"account_no": "6125", "debit": 1000}, {"account_no": "5141", "credit": 1000}]'),
      ('of another amount', NULL, '[{"account_no": "4456", "debit": 1}, {"account_no": "5141", "credit": 1}]'),
      ('of more than is due', NULL, '[{"account_no": "4456", "debit": 1001}, {"account_no": "5141", "credit": 1001}]'),
      ('taken back on another line', NULL, '[{"account_no": "4456", "debit": 1000}, {"account_no": "5141", "credit": 1000}, {"account_no": "5141", "debit": 999}, {"account_no": "4456", "credit": 999}]'),
      ('put back on the TVA due from an expense', NULL, '[{"account_no": "4456", "debit": 1000}, {"account_no": "5141", "credit": 1000}, {"account_no": "6125", "debit": 999}, {"account_no": "4456", "credit": 999}]'),
      ('with nothing leaving the bank', NULL, '[{"account_no": "4456", "debit": 1000}, {"account_no": "7111", "credit": 1000}]'),
      ('in the cash journal, from the bank', 'CAI', '[{"account_no": "4456", "debit": 1000}, {"account_no": "5141", "credit": 1000}]'),
      ('in a journal with no money', 'OD', '[{"account_no": "4456", "debit": 1000}, {"account_no": "5141", "credit": 1000}]')) v(what, journal, lines) LOOP
    RETURN NEXT is((t.reopen(d, jsonb_build_object('lines', x.lines::jsonb, 'journal', coalesce(x.journal, 'BQ')))).message, 'Blocked by: ' || b, x.what || ': not saved');
    -- the same by direct writes (C7.4), in a call that is undone
    BEGIN
      PERFORM t.must('aya', format('UPDATE core.draft_entry SET journal_code = %L WHERE id = %L', coalesce(x.journal, 'BQ'), d));
      PERFORM t.must('aya', format('DELETE FROM core.draft_line WHERE draft_id = %L', d));
      PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit)
        SELECT %L, n, l ->> 'account_no', coalesce((l ->> 'debit')::numeric, 0), coalesce((l ->> 'credit')::numeric, 0) FROM jsonb_array_elements(%L) WITH ORDINALITY g(l, n)$q$, d, x.lines));
      s := t.run('aya', format('SELECT core.draft_submit(%L)', d));
      RAISE EXCEPTION USING ERRCODE = 'TT000';
    EXCEPTION WHEN SQLSTATE 'TT000' THEN NULL;
    END;
    -- (the detail lists every blocker, C7.19)
    RETURN NEXT is(s.code IS NOT NULL AND strpos(s.detail, b) > 0, true, x.what || ', by hand: not submitted');
  END LOOP;
  -- the bank's fee joins it
  RETURN NEXT is((t.reopen(d, '{"label": "TVA of June", "lines": [{"account_no": "4456", "debit": 1000}, {"account_no": "6147", "debit": 10}, {"account_no": "5141", "credit": 1010}]}')).code, NULL,
                 'with the bank''s fee: saved');
  -- one submitted before the check was there is stopped at the validation
  DELETE FROM core.draft_check WHERE code = 'tva_drafts';
  PERFORM t.must('aya', format($q$UPDATE core.draft_line SET account_no = '6125' WHERE draft_id = %L AND account_no = '4456'$q$, d));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  INSERT INTO core.draft_check (code, plugin, fn) VALUES ('tva_drafts', 'tva', 'tva.check_drafts(uuid, text)');
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, 'SYNC-TVA-18', 'submitted all the same: not validated');
  PERFORM t.must('aya', format('SELECT core.draft_withdraw(%L)', d));
  PERFORM t.must('aya', format($q$UPDATE core.draft_line SET account_no = '4456' WHERE draft_id = %L AND account_no = '6125'$q$, d));
  RETURN NEXT ok(t.post_draft(d) IS NOT NULL, 'mended, it validates');
  -- its reversal carries its lines the other way round
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', (SELECT id FROM core.entry WHERE draft_id = d)))::uuid;
  RETURN NEXT ok(t.post_draft(d) IS NOT NULL, 'and is reversed');
END $$;

CREATE FUNCTION test."F6-91 the non-deductible draft moves the whole refused tax to expenses"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'C-1', jsonb_build_array(t.pitem(5833.33)), '2025-06-02');
  r uuid;
  d uuid;
  x record;
  b text := 'The non-deductible TVA, 1 166,67, goes whole from the deductible TVA to expense accounts, without TVA codes (SYNC-TVA-19)';
BEGIN
  PERFORM t.pay(i, '2025-06-10', NULL, 'cash');
  r := t.vmonth('2025-06-01');
  d := t.must('aya', format('SELECT tva.nonded_draft(%L, ''6111'')', r))::uuid;
  RETURN NEXT is(t.lines(d), '6111 D 1166.67 | 34552 C 1166.67', 'as made');
  FOR x IN SELECT * FROM (VALUES
      ('of another amount', '[{"account_no": "6111", "debit": 1}, {"account_no": "34552", "credit": 1}]'),
      ('off the tax of the assets', '[{"account_no": "6111", "debit": 1166.67}, {"account_no": "34551", "credit": 1166.67}]'),
      ('and some of the assets'' tax', '[{"account_no": "6111", "debit": 1176.67}, {"account_no": "34552", "credit": 1166.67}, {"account_no": "34551", "credit": 10}]'),
      ('off no tax account', '[{"account_no": "6111", "debit": 1166.67}, {"account_no": "7111", "credit": 1166.67}]'),
      ('on an account that is no expense', '[{"account_no": "4456", "debit": 1166.67}, {"account_no": "34552", "credit": 1166.67}]'),
      ('with TVA codes, which the next return would count again', '[{"account_no": "6111", "debit": 1166.67, "tax_code": "T20"}, {"account_no": "34552", "credit": 1166.67, "tax_code": "T20"}]'),
      ('gone', '[]')) v(what, lines) LOOP
    RETURN NEXT is((t.reopen(d, jsonb_build_object('lines', x.lines::jsonb))).message, 'Blocked by: ' || b, x.what || ': not saved');
  END LOOP;
  PERFORM t.must('aya', format($q$UPDATE core.draft_line SET account_no = '4456' WHERE draft_id = %L AND account_no = '6111'$q$, d));
  RETURN NEXT ok((t.run('aya', format('SELECT core.draft_submit(%L)', d))).message
                   LIKE '%' || b || '%', 'by hand: not submitted');
  RETURN NEXT is((t.reopen(d, '{"lines": [{"account_no": "6111", "debit": 1000}, {"account_no": "6125", "debit": 166.67}, {"account_no": "34552", "credit": 1166.67}]}')).code, NULL,
                 'shared between two expenses: saved');
  RETURN NEXT ok(t.post_draft(d) IS NOT NULL, 'and validates');
END $$;

-- What the entry of a draft brings to the returns up to `period_to`.
CREATE FUNCTION t.items_of(d uuid, period_to date) RETURNS text
  LANGUAGE sql STABLE
  RETURN (SELECT string_agg(concat_ws(' ', c.section, c.tax_code, c.base, c.tax), ' | ' ORDER BY c.section, c.base DESC)
            FROM tva.candidates(period_to) c JOIN core.entry e ON e.id = c.entry_id WHERE e.draft_id = d);

CREATE FUNCTION test."F6-92 the TVA of a fee beside a TVA payment has its code, and is deducted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
  d uuid;
  lines text := '{"lines": [{"account_no": "4456", "debit": 1000}, {"account_no": "6147", "debit": 10%1$s}, {"account_no": "34552", "debit": 1%1$s}, {"account_no": "5141", "credit": 1011}]}';
BEGIN
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(5000))), '2025-06-20');
  r := t.vmonth('2025-06-01');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''S-9'')', r));
  d := t.must('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))::uuid;
  RETURN NEXT is((t.reopen(d, format(lines, '')::jsonb)).message, 'Blocked by: TVA line needs a TVA code (SYNC-TVA-02)', 'without its code: not saved');
  RETURN NEXT is((t.reopen(d, format(lines, ', "tax_code": "T10"')::jsonb)).code, NULL, 'with it: saved');
  RETURN NEXT ok(t.post_draft(d) IS NOT NULL, 'and validated');
  RETURN NEXT is(t.items_of(d, '2025-07-31'), 'deductible_goods T10 10.00 0 | deductible_goods T10 0 1.00', 'the next return deducts it');
END $$;

CREATE FUNCTION test."F6-93 the TVA of a fee beside an advance is deducted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.must('aya', format('SELECT core.draft_from_template(''CUST_ADVANCE'', %L)', jsonb_build_object(
              'party_id', t.party('Souk'), 'amount', 120, 'tva_code', 'T20', 'date', '2025-06-05', 'piece_ref', 'ADV-1')))::uuid;
BEGIN
  RETURN NEXT is((t.reopen(d, jsonb_build_object('lines', jsonb_build_array(
    jsonb_build_object('account_no', '5141', 'debit', 109), jsonb_build_object('account_no', '6147', 'debit', 10, 'tax_code', 'T10'),
    jsonb_build_object('account_no', '34552', 'debit', 1, 'tax_code', 'T10'),
    jsonb_build_object('account_no', '4421', 'credit', 120, 'tax_code', 'T20', 'party_id', t.party('Souk')))))).code, NULL, 'saved');
  RETURN NEXT ok(t.post_draft(d) IS NOT NULL, 'and validated');
  RETURN NEXT is(t.items_of(d, '2025-06-30'), 'collected T20 100.00 20.00 | deductible_goods T10 10.00 0 | deductible_goods T10 0 1.00',
                 'the advance''s TVA is collected, the fee''s deducted, each once');
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', (SELECT id FROM core.entry WHERE draft_id = d)))::uuid;
  PERFORM t.post_draft(d);
  RETURN NEXT is(t.items_of(d, '2025-07-31'), 'collected T20 -100.00 -20.00 | deductible_goods T10 0 -1.00 | deductible_goods T10 -10.00 0', 'reversed, both go back');
END $$;

CREATE FUNCTION test."F6-94 the screen: before a return is prepared, and through its steps"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'S-1', jsonb_build_array(t.pitem(1000)));
  s uuid := t.sale(jsonb_build_array(t.sitem(3000)));
  p bigint := t.hand('BQ', '2025-06-25', '[["4411", 1200, 0, null, "Atlas"], ["5141", 0, 1200]]');
  x jsonb;
  r uuid;
  e bigint;
  q constant text := 'SELECT tva.screen()';
BEGIN
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 1200)', t.line_of(p, '4411'), t.party_line(i)));
  PERFORM t.pay(s, '2025-06-20');
  x := t.must('omar', q)::jsonb;
  RETURN NEXT is(concat_ws(' ', x ->> 'period_from', x ->> 'status', coalesce(x ->> 'id', 'none'), x ->> 'collected', x ->> 'deductible_goods', x ->> 'due', x ->> 'deadline', x ->> 'days_left'),
                 '2025-06-01 to_prepare none 600.00 0.00 600.00 2025-07-31 21', 'June as it stands');
  RETURN NEXT is(concat_ws(' ', x #>> '{items,0,status}', x #>> '{items,0,payment_entry_id}', jsonb_array_length(x -> 'items')), 'no_evidence ' || p || ' 2', 'what has no proof comes first');
  PERFORM t.must('aya', format('SELECT inv.payment_evidence_add(%s, ''transfer'', ''VIR-N'')', p));
  RETURN NEXT is(t.must('aya', q)::jsonb ->> 'due', '400.00', 'its proof given, it counts');
  r := t.prep('2025-06-01', '2025-06-30');
  x := t.must('aya', q)::jsonb;
  RETURN NEXT is(concat_ws(' ', x ->> 'id', x ->> 'due', x ->> 'status', x #>> '{settlement,status}', x #>> '{settlement,mine}', x ->> 'validated'), r || ' 400.00 preparing draft true false', 'the return prepared gives the same');
  RETURN NEXT is(t.must('ilyas', q)::jsonb #>> '{settlement,mine}', 'false', 'another''s draft');
  PERFORM t.validate(r);
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-07-09'', ''R-1'')', r));
  e := t.post_draft(t.must('aya', format('SELECT tva.payment_draft(%L, ''BQ'')', r))::uuid);
  x := t.must('aya', 'SELECT tva.screen(''2025-06-01'')')::jsonb;
  RETURN NEXT is(concat_ws(' ', x ->> 'status', x ->> 'receipt', x ->> 'paid', x #>> '{payment,entry_id}', x ->> 'validated'), 'paid R-1 400.00 ' || e || ' true', 'filed and paid');
  PERFORM t.post_draft(t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid);
  x := t.must('aya', 'SELECT tva.screen(''2025-06-01'')')::jsonb;
  RETURN NEXT is(concat_ws(' ', x ->> 'status', coalesce(x ->> 'payment', 'none')), 'filed none', 'its payment reversed: to pay again');
  RETURN NEXT is((SELECT string_agg((y ->> 'period_from') || ' ' || (y ->> 'status'), ', ') FROM jsonb_array_elements(x -> 'periods') y), '2025-07-01 running, 2025-06-01 filed', 'and July, not over');
  RETURN NEXT is(t.must('aya', 'SELECT tva.screen(''2025-07-01'')')::jsonb ->> 'status', 'running', 'which can be looked at');
  RETURN NEXT is((t.run('aya', 'SELECT tva.screen(''2025-03-01'')')).code || ' ' || (t.run('admin', q)).code, 'P0002 42501', 'no return of March; none for the administrator');
END $$;

CREATE FUNCTION test."F6-95 who takes each step of a return, and who took it on which day of the books"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid;
  x jsonb;
  q constant text := 'SELECT tva.signers(''2025-06-01'')';
  a constant text := (SELECT u.full_name FROM core.app_user u WHERE u.id = t.uid('aya'));
  i constant text := (SELECT u.full_name FROM core.app_user u WHERE u.id = t.uid('ilyas'));
BEGIN
  -- one active user of each role, so each is named
  UPDATE core.app_user SET active = false WHERE role IN ('accountant', 'finance_manager') AND id NOT IN (t.uid('aya'), t.uid('ilyas'));
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(3000))), '2025-06-20');
  x := t.must('omar', 'SELECT tva.signers()')::jsonb;
  RETURN NEXT is(x, jsonb_build_object('accountant', a, 'finance_manager', i, 'prepared', NULL, 'stamped', NULL, 'filed', NULL), 'before it is prepared, only whose turn it will be');
  PERFORM core.demo_set_today('2025-07-11');
  r := t.prep('2025-06-01', '2025-06-30');
  PERFORM core.demo_set_today('2025-07-12');
  PERFORM t.validate(r);
  PERFORM core.demo_set_today('2025-07-13');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, ''2025-07-12'', ''R-1'')', r));
  -- a later day changes nothing of what was done before it
  PERFORM core.demo_set_today('2025-07-20');
  x := t.must('ilyas', q)::jsonb;
  RETURN NEXT is(x -> 'prepared', jsonb_build_object('by', a, 'on', '2025-07-11'), 'prepared');
  RETURN NEXT is(x -> 'stamped', jsonb_build_object('by', i, 'on', '2025-07-12'), 'validated');
  RETURN NEXT is(x -> 'filed', jsonb_build_object('by', a, 'on', '2025-07-13'), 'its filing recorded');
  UPDATE core.app_user SET active = true WHERE role = 'accountant';
  RETURN NEXT is(t.must('aya', q)::jsonb ->> 'accountant', NULL, 'two accountants: nobody is named for a step to come');
  RETURN NEXT is((t.run('admin', q)).code, '42501', 'not the administrator''s');
END $$;

CREATE FUNCTION test."F6-96 the figures of a return being prepared are worked out once a read"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  f constant regprocedure := 'tva.figures(date, date)';
  n bigint;
BEGIN
  PERFORM t.pay(t.sale(jsonb_build_array(t.sitem(3000))), '2025-06-20');
  PERFORM t.prep('2025-06-01', '2025-06-30');
  PERFORM set_config('track_functions', 'all', true);
  n := coalesce(pg_stat_get_xact_function_calls(f), 0);
  RETURN NEXT is(t.must('aya', 'SELECT string_agg(due::text, '' '') FROM tva.returns()'), '600.00', 'its TVA due');
  RETURN NEXT is(pg_stat_get_xact_function_calls(f) - n, 1::bigint, 'read once');
END $$;

CREATE FUNCTION test."F6-97 a cash purchase over the limit, reversed, gives back the TVA it deducted and no more"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p1 uuid := t.must('aya', format('SELECT core.draft_from_template(''PUR_CASH'', %L)', jsonb_build_object('date', '2025-06-20', 'piece_ref', 'TK-1',
               'party_id', t.party('Atlas'), 'items', jsonb_build_array(jsonb_build_object('ht', 5000, 'tva_code', 'T20', 'accounts', '{"expense": "6111"}'::jsonb)))))::uuid;
  p2 uuid := t.must('aya', format('SELECT core.draft_from_template(''PUR_CASH'', %L)', jsonb_build_object('date', '2025-06-21', 'piece_ref', 'TK-2',
               'party_id', t.party('Atlas'), 'items', jsonb_build_array(jsonb_build_object('ht', 100, 'tva_code', 'T20', 'accounts', '{"expense": "6111"}'::jsonb)))))::uuid;
  e1 bigint := t.post_draft(p1);
  e2 bigint := t.post_draft(p2);
  r  uuid;
BEGIN
  -- the first reversed before its return, and the second, under the limit
  PERFORM t.post_draft(t.must('aya', format('SELECT core.entry_reverse(%s)', e1))::uuid);
  PERFORM t.post_draft(t.must('aya', format('SELECT core.entry_reverse(%s)', e2))::uuid);
  RETURN NEXT is((SELECT string_agg(c.tax || ' refused ' || c.refused_tax, ' | ' ORDER BY c.entry_id) FROM tva.candidates('2025-07-31') c WHERE c.tax <> 0),
                 '1000.00 refused 1000.00 | 20.00 refused 0 | -1000.00 refused -1000.00 | -20.00 refused 0', 'its refused tax comes back with it');
END $$;

CREATE FUNCTION test."F6-98 reversed after its return, it gives back what that return refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(''PUR_CASH'', %L)', jsonb_build_object('date', '2025-06-20', 'piece_ref', 'TK-1',
               'party_id', t.party('Atlas'), 'items', jsonb_build_array(jsonb_build_object('ht', 5000, 'tva_code', 'T20', 'accounts', '{"expense": "6111"}'::jsonb)))))::uuid);
BEGIN
  PERFORM t.validate(t.prep('2025-06-01', '2025-06-30'));
  RETURN NEXT is((SELECT sum(refused_tax) FROM tva.return_item), 1000.00, 'the return refuses it');
  -- the limits change since: what was stored counts
  INSERT INTO tva.cash_limit (valid_from, per_day, per_month, over_limit) VALUES ('2025-06-15', 9000, 90000, 'whole');
  PERFORM t.post_draft(t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid);
  RETURN NEXT is((SELECT string_agg(c.tax || ' refused ' || c.refused_tax, ' | ') FROM tva.candidates('2025-07-31') c WHERE c.tax <> 0), '-1000.00 refused -1000.00', 'and gives it back');
END $$;
