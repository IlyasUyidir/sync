-- Invoices, payments, matching (features/invoices.md). Two at the same moment: f04_races.sql.

-- A company ready for sales; a professional customer and an individual one.
UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES
  ('customer', 'Souk', true, '000000000000388', '2 Bd Zerktouni', 'Rabat'),
  ('customer', 'Amine', false, NULL, '3 Rue Fes', 'Fes');

-- ---------------------------------------------------------------- helpers of this file

CREATE FUNCTION t.sitem(price numeric, code text DEFAULT 'T20', qty numeric DEFAULT 1, account text DEFAULT '7111') RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  RETURN jsonb_build_object('description', 'Goods', 'quantity', qty, 'unit_price', price, 'tva_code', code, 'account_no', account);

CREATE FUNCTION t.pitem(price numeric, code text DEFAULT 'T20', account text DEFAULT '6111') RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  RETURN jsonb_build_object('description', 'Supplies', 'quantity', 1, 'unit_price', price, 'tva_code', code, 'account_no', account);

CREATE FUNCTION t.sale_json(customer text, items jsonb, more jsonb DEFAULT '{}') RETURNS jsonb
  LANGUAGE sql STABLE
  RETURN jsonb_build_object('kind', 'sale', 'party_id', t.party(customer), 'invoice_date', '2025-06-10', 'items', items) || more;

CREATE FUNCTION t.sale(customer text, items jsonb, more jsonb DEFAULT '{}') RETURNS uuid
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT inv.invoice_create(%L)', t.sale_json(customer, items, more)))::uuid;

CREATE FUNCTION t.buy(supplier text, number text, items jsonb, more jsonb DEFAULT '{}') RETURNS uuid
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', 'purchase', 'party_id', t.party(supplier), 'supplier_number', number, 'invoice_date', '2025-06-10', 'items', items) || more))::uuid;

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

CREATE FUNCTION t.post(i uuid) RETURNS bigint
  LANGUAGE sql
  RETURN t.post_draft(t.draft_of(i));

-- One column of inv.v_invoice, read as Aya.
CREATE FUNCTION t.v(i uuid, col text) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT %s FROM inv.v_invoice WHERE id = %L', col, i));

-- A payment draft of the party for the invoices given (each for its open amount unless `amounts`).
CREATE FUNCTION t.pay_draft(party text, invoices uuid[], method text DEFAULT 'transfer', ref text DEFAULT 'VIR-1',
                            on_date date DEFAULT '2025-06-20', amount numeric DEFAULT NULL, journal text DEFAULT NULL,
                            amounts numeric[] DEFAULT NULL) RETURNS t.result
  LANGUAGE sql
  RETURN t.run('aya', format('SELECT inv.payment_draft(%L, %L, %L, %L, NULL, NULL, %L, %L, %L)', t.party(party),
    (SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('invoice_id', x.i, 'amount', amounts[x.n])) ORDER BY x.n)
       FROM unnest(invoices) WITH ORDINALITY x(i, n)),
    method, ref, on_date, journal, amount));

CREATE FUNCTION t.pay(party text, invoices uuid[], amount numeric DEFAULT NULL, on_date date DEFAULT '2025-06-20',
                      amounts numeric[] DEFAULT NULL) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  r t.result := t.pay_draft(party, invoices, 'transfer', 'VIR-' || on_date, on_date, amount, NULL, amounts);
BEGIN
  IF r.code IS NOT NULL THEN
    RAISE EXCEPTION 'payment refused: % %', r.code, r.message;
  END IF;
  RETURN t.post_draft(btrim(r.value, '"')::uuid);
END
$$;

-- The lines of a draft, as text: `3421 D 1200.00 | 7111 T20 C 1000.00 | 4455 T20 C 200.00`.
CREATE FUNCTION t.lines(d uuid) RETURNS text
  LANGUAGE sql STABLE
  RETURN (SELECT string_agg(concat_ws(' ', account_no, tax_code, CASE WHEN debit > 0 THEN 'D' ELSE 'C' END, debit + credit), ' | ' ORDER BY line_no)
            FROM core.draft_line WHERE draft_id = d);

-- The line of an entry on an account.
CREATE FUNCTION t.line_of(e bigint, account text) RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = account ORDER BY line_no LIMIT 1);

-- A draft made by hand, posted: lines [account, debit, credit, tax code, party name].
CREATE FUNCTION t.hand(journal text, on_date date, lines jsonb) RETURNS bigint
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
  RETURN t.post_draft(d);
END
$$;

-- ---------------------------------------------------------------- tests

CREATE FUNCTION test."F4-1 a sale gives one base line per account and code, one tax line per code"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(100), t.sitem(50), t.sitem(200, 'T10'), t.sitem(30, 'T20', 1, '7124')));
BEGIN
  RETURN NEXT is(t.lines(t.draft_of(i)),
    '3421 D 436.00 | 7111 T10 C 200.00 | 7111 T20 C 150.00 | 7124 T20 C 30.00 | 4455 T10 C 20.00 | 4455 T20 C 36.00', 'lines');
  RETURN NEXT is((SELECT party_id FROM core.draft_line WHERE draft_id = t.draft_of(i) AND account_no = '3421'), t.party('Souk'), 'the TTC line carries the customer');
  RETURN NEXT is((SELECT meta FROM core.draft_entry WHERE id = t.draft_of(i)), jsonb_build_object('inv', jsonb_build_object('invoice_id', i)), 'meta.inv');
  RETURN NEXT is(t.v(i, 'ht || ''/'' || tva || ''/'' || ttc'), '380.00/56.00/436.00', 'HT, TVA, TTC');
END $$;

CREATE FUNCTION test."F4-2 numbers are given at validation, with no gap"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(200)));
  c uuid := t.sale('Souk', jsonb_build_array(t.sitem(300)));
  d uuid;
BEGIN
  RETURN NEXT is(t.v(a, 'number'), NULL, 'no number before validation');
  PERFORM t.post(a);
  d := t.draft_of(b);
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, %L)', d, (SELECT version FROM core.draft_entry WHERE id = d), 'Wrong customer address'));
  PERFORM t.post(c);
  PERFORM t.post(b);
  RETURN NEXT results_eq(format($q$SELECT invoice_id, ref FROM inv.invoice_number ORDER BY number$q$),
    format($q$VALUES (%L::uuid, 'FAC-2025-0001'), (%L, 'FAC-2025-0002'), (%L, 'FAC-2025-0003')$q$, a, c, b), 'in validation order, no gap');
END $$;

CREATE FUNCTION test."F4-3 an invoice cannot change once submitted, nor once posted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  d uuid := t.draft_of(i);
  j uuid := t.sale('Souk', jsonb_build_array(t.sitem(50)));
  v int;
BEGIN
  RETURN NEXT is((t.run('youssef', format('SELECT inv.invoice_update(%L, %s, %L)', j, (SELECT version FROM core.draft_entry WHERE id = t.draft_of(j)),
                   t.sale_json('Souk', jsonb_build_array(t.sitem(40)))))).code, 'SYNC-PERM-01', 'another accountant cannot change it');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  v := (SELECT version FROM core.draft_entry WHERE id = d);
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_update(%L, %s, %L)', i, v, t.sale_json('Souk', jsonb_build_array(t.sitem(90)))))).code,
                 'SYNC-INV-01', 'submitted: the function refuses');
  RETURN NEXT is((t.run('aya', format('UPDATE inv.invoice_item SET unit_price = 90 WHERE invoice_id = %L', i))).code, '42501', 'a user writes no row');
  RETURN NEXT is((t.run('aya', format('UPDATE inv.invoice_item SET unit_price = 90 WHERE invoice_id = %L', i), 'sync_inv')).code,
                 'SYNC-INV-01', 'nor the plugin role: items');
  PERFORM t.must('ilyas', t.approve(d));
  RETURN NEXT is((t.run('aya', format('UPDATE inv.invoice SET due_date = due_date + 1 WHERE id = %L', i), 'sync_inv')).code,
                 'SYNC-INV-01', 'posted: the header');
  RETURN NEXT is((t.run('aya', format('DELETE FROM inv.invoice_item WHERE invoice_id = %L', i), 'sync_inv')).code,
                 'SYNC-INV-01', 'posted: an item');
  RETURN NEXT is((t.run('aya', format('UPDATE inv.invoice_number SET ref = %L WHERE invoice_id = %L', 'FAC-X', i), 'sync_inv')).code,
                 '42501', 'posted: the number');
  RETURN NEXT is((t.run('aya', format('UPDATE inv.invoice_item SET invoice_id = %L, line_no = 2 WHERE invoice_id = %L', j, i), 'sync_inv')).code,
                 'SYNC-INV-01', 'posted: an item moved to an editable invoice');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_update(%L, %s, %L)', i, v, t.sale_json('Souk', jsonb_build_array(t.sitem(90)))))).code,
                 'SYNC-INV-01', 'posted: the function');
END $$;

CREATE FUNCTION test."F4-4 a planned allocation is matched at validation"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  e bigint;
BEGIN
  PERFORM t.post(i);
  e := t.pay('Souk', ARRAY[i]);
  RETURN NEXT is((SELECT count(*) FROM inv.allocation a JOIN core.entry_line l ON l.id = a.credit_line_id WHERE l.entry_id = e), 1::bigint, 'one match');
  RETURN NEXT is((SELECT amount FROM inv.allocation a JOIN core.entry_line l ON l.id = a.credit_line_id WHERE l.entry_id = e), 1200.00, 'for the TTC');
  RETURN NEXT is((SELECT method || ' ' || reference FROM inv.payment WHERE entry_id = e), 'transfer VIR-2025-06-20', 'its evidence');
  RETURN NEXT is(t.v(i, 'status'), 'paid', 'paid');
END $$;

CREATE FUNCTION test."F4-5 a partial payment leaves the invoice partly paid"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
BEGIN
  PERFORM t.post(i);
  PERFORM t.pay('Souk', ARRAY[i], 500, '2025-06-20', ARRAY[500]);
  RETURN NEXT is(t.v(i, 'status || '' '' || open_amount'), 'partly_paid 700.00', 'partly paid, 700,00 open');
END $$;

CREATE FUNCTION test."F4-6 an overpayment stays unapplied"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
BEGIN
  PERFORM t.post(i);
  RETURN NEXT is((t.pay_draft('Souk', ARRAY[i], amount => 1100)).code, 'SYNC-INV-19', 'not below the allocations');
  PERFORM t.pay('Souk', ARRAY[i], 1500);
  RETURN NEXT is(t.v(i, 'status'), 'paid', 'the invoice is paid');
  RETURN NEXT is(t.must('aya', $q$SELECT unapplied || ' ' || total FROM inv.aged_balance('2025-06-29', 'customers') WHERE party_name = 'Souk'$q$),
                 '-300.00 -300.00', 'the rest is unapplied');
END $$;

CREATE FUNCTION test."F4-7 each party's aged total equals its balance"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n int;
  e uuid;
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)), '{"invoice_date": "2025-02-10"}');
  b uuid := t.sale('Amine', jsonb_build_array(t.sitem(400)));
  p uuid := t.buy('Atlas', 'F-71', jsonb_build_array(t.pitem(500)), '{"invoice_date": "2025-03-01"}');
BEGIN
  PERFORM t.post(a); PERFORM t.post(b); PERFORM t.post(p);
  PERFORM t.pay('Souk', ARRAY[a], 300, '2025-06-20', ARRAY[300]);
  PERFORM t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 240, %L, %L, %L, NULL, NULL, %L)', t.party('Souk'), 'T20', 'transfer', 'VIR-ADV', '2025-06-21'))::uuid);
  PERFORM t.post_draft(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'PUR_ASSET',
    jsonb_build_object('date', '2025-06-12', 'party_id', t.party('Atlas'), 'piece_ref', 'F-72',
                       'items', jsonb_build_array(jsonb_build_object('ht', 1000, 'tva_code', 'T20', 'accounts', jsonb_build_object('asset', '2340'))))))::uuid);
  RETURN NEXT is(t.must('aya', $q$SELECT string_agg(a.party_name || ' ' || a.total || '=' || b.bal, ', ' ORDER BY a.party_name)
      FROM inv.aged_balance('2025-06-29', 'customers') a
      CROSS JOIN LATERAL (SELECT coalesce(sum(x.balance), 0) AS bal FROM core.party_balance(a.party_id, '2025-06-29') x
                           WHERE left(x.account_no, 4) IN ('3421', '4421')) b$q$),
    'Amine 480.00=480.00, Souk 660.00=660.00', 'customers: 3421 and 4421');
  RETURN NEXT is(t.must('aya', $q$SELECT string_agg(a.party_name || ' ' || a.total || '=' || b.bal, ', ' ORDER BY a.party_name)
      FROM inv.aged_balance('2025-06-29', 'suppliers') a
      CROSS JOIN LATERAL (SELECT -coalesce(sum(x.balance), 0) AS bal FROM core.party_balance(a.party_id, '2025-06-29') x
                           WHERE left(x.account_no, 4) IN ('4411', '4481')) b$q$),
    'Atlas 1800.00=1800.00', 'suppliers: 4411 and 4481');
  RETURN NEXT is(t.must('aya', $q$SELECT d61_90 || ' ' || unapplied FROM inv.aged_balance('2025-06-29', 'customers') WHERE party_name = 'Souk'$q$),
                 '900.00 -240.00', 'Souk: 900,00 due since 11/04, the advance unapplied');
  -- due 30, 31, 60, 90, 120 and 121 days before 29/06: one bucket each, the edges inside
  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('customer', 'Edges', true, '000000000000485');
  FOR n IN 0..5 LOOP
    e := t.sale('Edges', jsonb_build_array(t.sitem(100 * (n + 1), 'EXO')), jsonb_build_object(
      'invoice_date', '2025-06-29'::date - (ARRAY[30, 31, 60, 90, 120, 121])[n + 1], 'due_date', '2025-06-29'::date - (ARRAY[30, 31, 60, 90, 120, 121])[n + 1]));
    PERFORM t.post(e);
  END LOOP;
  RETURN NEXT is(t.must('aya', $q$SELECT concat_ws(' ', not_due, d1_30, d31_60, d61_90, d91_120, over_120) FROM inv.aged_balance('2025-06-29', 'customers') WHERE party_name = 'Edges'$q$),
                 '0 100.00 500.00 400.00 500.00 600.00', '30 → 1–30, 31 and 60 → 31–60, 90 → 61–90, 120 → 91–120, 121 → over 120');
END $$;

CREATE FUNCTION test."F4-8 a sale or a sale credit note is never reversed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  e bigint := t.post(i);
  c uuid;
  ce bigint;
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_reverse(%s)', e))).code, 'SYNC-INV-04', 'the sale');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 100}]}'))::uuid;
  ce := t.post(c);
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_reverse(%s)', ce))).code, 'SYNC-INV-04', 'its credit note');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry WHERE reverses_entry_id IN (e, ce)), 0::bigint, 'no reversal draft');
END $$;

CREATE FUNCTION test."F4-9 a credit note above what remains is refused, naming it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  c uuid;
  r t.result;
BEGIN
  PERFORM t.post(i);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 500}]}'))::uuid;
  PERFORM t.post(c);
  r := t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{}'));
  RETURN NEXT is(r.code, 'SYNC-INV-03', 'refused');
  RETURN NEXT is(r.message, 'Credit note exceeds what remains to credit (600,00)', 'with what remains');
END $$;

CREATE FUNCTION test."F4-10 a supplier without ICE gives no deduction"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Hassan', 'H-1', jsonb_build_array(t.pitem(1000)), '{"deductible": true}');
  h uuid := t.buy('Hassan', 'H-2', jsonb_build_array(t.pitem(100)));
  n uuid := t.buy('Atlas', 'F-101', jsonb_build_array(t.pitem(100)), '{"deductible": false}');
  o uuid := t.buy('Atlas', 'F-102', jsonb_build_array(t.pitem(100)), '{"tax_override": {"T20": 20.01}}');
  c uuid;
BEGIN
  RETURN NEXT is(t.lines(t.draft_of(i)), '6111 T20 D 1200.00 | 4411 C 1200.00', 'TTC on the expense, no 34552 line');
  RETURN NEXT is(t.lines(t.draft_of(n)), '6111 T20 D 120.00 | 4411 C 120.00', 'not deductible by its flag: TTC on the expense');
  RETURN NEXT is(t.lines(t.draft_of(o)), '6111 T20 D 100.00 | 34552 T20 D 20.01 | 4411 C 120.01', 'the printed TVA');
  -- the deduction is decided when the lines are made: a credit note follows its purchase, whatever the supplier became
  PERFORM t.post(h);
  UPDATE core.party SET is_professional = true, ice = '000000000000194' WHERE name = 'Hassan';
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', h, '{"supplier_number": "AV-H-2"}'))::uuid;
  RETURN NEXT is(t.lines(t.draft_of(c)), '4411 D 120.00 | 6111 T20 C 120.00', 'the credit note of a purchase without deduction gives back no TVA');
END $$;

CREATE FUNCTION test."F4-11 a supplier number is booked once per supplier"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.buy('Atlas', 'F-100', jsonb_build_array(t.pitem(100)));
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'purchase', 'party_id', t.party('Atlas'),
    'supplier_number', ' f-100 ', 'invoice_date', '2025-06-11', 'items', jsonb_build_array(t.pitem(50)))))).code, 'SYNC-INV-02', 'refused');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'purchase', 'party_id', t.party('Hassan'),
    'supplier_number', 'F-100', 'invoice_date', '2025-06-11', 'items', jsonb_build_array(t.pitem(50)))))).code, NULL, 'another supplier may use it');
END $$;

CREATE FUNCTION test."F4-12 overdue follows the due date and today"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)), '{"invoice_date": "2025-05-01", "due_date": "2025-05-31"}');
BEGIN
  PERFORM t.post(i);
  RETURN NEXT is(t.v(i, 'status || '' '' || days_late'), 'overdue 29', 'overdue on 29/06');
  PERFORM t.pay('Souk', ARRAY[i], 100, '2025-06-20', ARRAY[100]);
  RETURN NEXT is(t.v(i, 'status'), 'overdue', 'overdue outranks partly paid');
  UPDATE core.company SET demo_today = '2025-05-30';
  RETURN NEXT is(t.v(i, 'status || coalesce(days_late::text, ''-'')'), 'partly_paid-', 'not yet on 30/05');
END $$;

CREATE FUNCTION test."F4-13 a sale validates only with the company ready"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  j uuid := t.sale('Souk', jsonb_build_array(t.sitem(500)));
  r t.result;
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', t.draft_of(i)));
  UPDATE core.company SET ice = NULL;
  r := t.run('ilyas', t.approve(t.draft_of(i)));
  RETURN NEXT is(r.code, 'SYNC-INV-06', 'validation refused');
  RETURN NEXT is(r.message, 'Company profile is missing ICE', 'naming the field');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(j)));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-15 Blocked by: Company profile is missing ICE (SYNC-INV-06)', 'submit lists it with its code');
END $$;

CREATE FUNCTION test."F4-14 unmatching adds a row and edits none"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  m inv.allocation;
  u bigint;
BEGIN
  PERFORM t.post(i);
  PERFORM t.pay('Souk', ARRAY[i]);
  SELECT * INTO m FROM inv.allocation;
  RETURN NEXT is((t.run('aya', format('SELECT inv.unmatch(%s, %L)', m.id, ' '))).code, 'SYNC-PER-04', 'a reason is required');
  u := t.must('aya', format('SELECT inv.unmatch(%s, %L)', m.id, 'Paid the wrong invoice'))::bigint;
  RETURN NEXT is((SELECT a FROM inv.allocation a WHERE a.id = m.id), m, 'the match row is unchanged');
  RETURN NEXT is((SELECT kind || ' ' || amount || ' ' || on_date FROM inv.allocation WHERE id = u), 'unmatch 1200.00 2025-06-29', 'an unmatch row, dated today');
  RETURN NEXT is(t.v(i, 'status || '' '' || open_amount'), 'open 1200.00', 'the invoice is open again');
  RETURN NEXT is((t.run('aya', format('SELECT inv.unmatch(%s, %L)', m.id, 'Once more'))).code, 'SYNC-INV-18', 'not twice');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE category = 'plugin' AND action = 'unmatch'), 1::bigint, 'audited');
END $$;

CREATE FUNCTION test."F4-15 a sale dated before the last numbered one gets a warning"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-06-12"}');
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-06-10"}');
  r t.result;
BEGIN
  PERFORM t.post(a);
  r := t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(b)));
  RETURN NEXT is(r.code, NULL, 'submitted');
  RETURN NEXT ok(r.value LIKE '%inv_date_order%12/06/2025%', 'with the warning');
  -- numbered 12/06 then 10/06: the last numbered is dated 10/06, so 11/06 gets no warning
  PERFORM t.must('ilyas', t.approve(t.draft_of(b)));
  b := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-06-11"}');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(b)));
  RETURN NEXT is(r.code, NULL, 'submitted');
  RETURN NEXT ok(r.value NOT LIKE '%inv_date_order%', 'no warning after the last numbered one');
END $$;

CREATE FUNCTION test."F4-16 a reprint uses the snapshot"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
BEGIN
  PERFORM t.post(i);
  UPDATE core.party SET address = '9 Avenue Nouvelle' WHERE name = 'Souk';
  UPDATE core.company SET address = '5 Rue Neuve';
  RETURN NEXT is((SELECT customer ->> 'address' FROM inv.invoice_snapshot WHERE invoice_id = i), '2 Bd Zerktouni', 'the customer as it was');
  RETURN NEXT is((SELECT seller ->> 'address' FROM inv.invoice_snapshot WHERE invoice_id = i), '1 Rue Atlas', 'the seller as it was');
  RETURN NEXT is((SELECT array_agg(k ORDER BY k) FROM inv.invoice_snapshot s, jsonb_object_keys(s.seller) k WHERE invoice_id = i),
    ARRAY['address', 'capital', 'city', 'cnss_number', 'email', 'ice', 'if_number', 'legal_form', 'name', 'phone', 'rc_number', 'tp_number'], 'seller keys');
  RETURN NEXT is((SELECT array_agg(k ORDER BY k) FROM inv.invoice_snapshot s, jsonb_object_keys(s.customer) k WHERE invoice_id = i),
    ARRAY['address', 'city', 'ice', 'if_number', 'is_professional', 'name', 'rc_number'], 'customer keys');
END $$;

CREATE FUNCTION test."F4-17 an advance applied settles the invoice with the balance payment"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  adv bigint := t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 600, %L, %L, %L, NULL, NULL, %L)',
                                                    t.party('Souk'), 'T20', 'transfer', 'VIR-ADV', '2025-06-05'))::uuid);
  i   uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  d   uuid;
BEGIN
  PERFORM t.post(i);
  RETURN NEXT is((SELECT tax_code FROM core.entry_line WHERE id = t.line_of(adv, '4421')), 'T20', 'the advance line carries its code');
  PERFORM t.post_draft(t.must('aya', format('SELECT inv.advance_apply(%L, %s, 600, %L)', i, t.line_of(adv, '4421'), '2025-06-12'))::uuid);
  RETURN NEXT is(t.v(i, 'status || '' '' || open_amount'), 'partly_paid 600.00', 'the advance covers 600,00');
  PERFORM t.pay('Souk', ARRAY[i], NULL, '2025-06-25');
  RETURN NEXT is(t.v(i, 'status'), 'paid', 'the balance payment settles it');
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(account_no || ' ' || balance, ', ') FROM core.party_balance(%L, '2025-06-29')$q$, t.party('Souk'))),
                 '3421 0.00, 4421 0.00', '3421 and 4421 back to 0');
  RETURN NEXT is((SELECT count(*) FROM inv.v_allocation_active a JOIN core.entry_line l ON l.id = a.credit_line_id WHERE l.account_no = '4421'), 1::bigint,
                 'the 4421 lines are matched');
  -- an advance at 10 % never settles an invoice at 20 %: its TVA would be declared twice
  adv := t.post_draft(t.must('aya', format('SELECT inv.advance_draft(%L, 120, %L, %L, %L, NULL, NULL, %L)',
                                             t.party('Souk'), 'T10', 'transfer', 'VIR-ADV10', '2025-06-05'))::uuid);
  i := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  PERFORM t.post(i);
  RETURN NEXT is((t.run('aya', format('SELECT inv.advance_apply(%L, %s, 120, %L)', i, t.line_of(adv, '4421'), '2025-06-12'))).code,
                 'SYNC-INV-21', 'an advance of another code: refused');
  -- an advance keeps its TVA code
  d := t.must('aya', format('SELECT inv.advance_draft(%L, 120, %L, %L, %L, NULL, NULL, %L)', t.party('Souk'), 'T20', 'transfer', 'VIR-ADV2', '2025-06-05'))::uuid;
  PERFORM t.must('aya', format($q$UPDATE core.draft_line SET tax_code = NULL WHERE draft_id = %L AND account_no = '4421'$q$, d));
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', d))).message,
                 'Blocked by: An advance needs its TVA code (SYNC-INV-22)', 'its code taken off by hand: refused at submit');
END $$;

CREATE FUNCTION test."F4-18 a payment without its proof is refused at submit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  e bigint;
  r t.result;
BEGIN
  PERFORM t.post(i);
  r := t.run('aya', format('SELECT core.draft_submit(%L)', btrim((t.pay_draft('Souk', ARRAY[i], 'cheque', NULL)).value, '"')));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-15 Blocked by: Add the payment proof: cheque number (SYNC-INV-13)', 'a cheque needs its number');
  -- a compensation moves no money: never through the bank or the cash journal
  r := t.pay_draft('Souk', ARRAY[i], 'compensation', NULL);
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-INV-14 Method compensation doesn''t fit journal BQ', 'a compensation is not a bank payment');
  e := t.hand('OD', '2025-06-25', '[["4411", 1200, 0, null, "Souk"], ["3421", 0, 1200, null, "Souk"]]');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L)', e, 'compensation'))).message,
                 'Add the payment proof: signed offset agreement', 'its evidence needs the agreement');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L, NULL, NULL, %L)', e, 'compensation', '00000000-0000-0000-0000-000000000001'))).message,
                 'Add the payment proof: signed offset agreement', 'an agreement that does not exist');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L, NULL, NULL, %L)', e, 'compensation',
                   t.must('aya', t.upload($q$convert_to('%PDF-agreement', 'UTF8')$q$))))).code, NULL, 'with the agreement');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L)', t.hand('OD', '2025-06-25', '[["6131", 10, 0], ["4411", 0, 10, null, "Atlas"]]'), 'transfer'))).code,
                 'SYNC-INV-14', 'a transfer is not posted in OD');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', btrim((t.pay_draft('Souk', ARRAY[i], 'card', NULL)).value, '"')));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-15 Blocked by: Add the payment proof: card authorisation number (SYNC-INV-13)', 'a card needs its authorisation');
END $$;

CREATE FUNCTION test."F4-19 lines edited by hand block the submit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  j uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  k uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  r t.result;
BEGIN
  PERFORM t.must('aya', format($q$UPDATE core.draft_line SET account_no = '7124' WHERE draft_id = %L AND account_no = '7111'$q$, t.draft_of(i)));
  r := t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(i)));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-15 Blocked by: Lines were edited by hand; regenerate them from the invoice (SYNC-INV-05)', 'a line');
  PERFORM t.must('aya', format($q$UPDATE core.draft_entry SET entry_date = '2025-06-11' WHERE id = %L$q$, t.draft_of(j)));
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(j)))).message,
                 'Blocked by: Lines were edited by hand; regenerate them from the invoice (SYNC-INV-05)', 'the date');
  PERFORM t.must('aya', format('SELECT inv.invoice_update(%L, %s, %L)', i, (SELECT version FROM core.draft_entry WHERE id = t.draft_of(i)),
                                 t.sale_json('Souk', jsonb_build_array(t.sitem(1000)))));
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(i)))).code, NULL, 'regenerated, it submits');
  PERFORM t.must('aya', format($q$UPDATE core.draft_line SET label = 'Incorrect description' WHERE draft_id = %L AND account_no = '7111'$q$, t.draft_of(k)));
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(k)))).message,
                 'Blocked by: Lines were edited by hand; regenerate them from the invoice (SYNC-INV-05)', 'a label');
  PERFORM t.must('aya', format($q$UPDATE core.draft_entry SET journal_code = 'ACH' WHERE id = %L$q$, t.draft_of(k)));
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_update(%L, %s, %L)', k, (SELECT version FROM core.draft_entry WHERE id = t.draft_of(k)),
                   t.sale_json('Souk', jsonb_build_array(t.sitem(1000)))))).code, NULL, 'the journal edited: regenerated');
  RETURN NEXT is((SELECT journal_code FROM core.draft_entry WHERE id = t.draft_of(k)), 'VTE', 'back on its journal');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(k)))).code, NULL, 'and it submits');
  -- C7.26: the draft editor's save refuses that edit at once, and takes the ones the invoice leaves free
  i := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  r := t.reopen(t.draft_of(i), '{}', '{"account_no": "7124"}');
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-15 Blocked by: Lines were edited by hand; regenerate them from the invoice (SYNC-INV-05)', 'saved with another account');
  RETURN NEXT is((t.reopen(t.draft_of(i), '{"date": "2025-06-11"}')).code, 'SYNC-ECR-15', 'with another date');
  RETURN NEXT is((SELECT concat_ws(' ', x.entry_date, (SELECT count(*) FROM core.draft_line l WHERE l.draft_id = x.id AND l.account_no = '7124')) FROM core.draft_entry x WHERE x.id = t.draft_of(i)),
                 '2025-06-10 0', 'neither is written');
  RETURN NEXT is(t.wrong((t.reopen(t.draft_of(i), '{}', '{"account_no": "7124"}', 'check')).value::jsonb), 'SYNC-ECR-15 block', 'the check says so before');
  RETURN NEXT is((t.reopen(t.draft_of(i), '{"piece_ref": "BC-77"}')).code, NULL, 'another piece reference is saved');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(i)))).code, NULL, 'and the draft still submits');
  RETURN NEXT is(t.must('aya', format('SELECT core.draft_open(%L)', t.draft_of(i)))::jsonb ->> 'plugin', 'inv', 'opened, it says where it comes from');
END $$;

CREATE FUNCTION test."F4-20 one transfer pays two invoices, the second partly"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(500)));
  e bigint;
BEGIN
  PERFORM t.post(a); PERFORM t.post(b);
  e := t.pay('Souk', ARRAY[a, b], NULL, '2025-06-20', ARRAY[NULL, 300]);
  RETURN NEXT is((SELECT count(*) FROM core.entry_line WHERE entry_id = e), 2::bigint, 'one payment entry of two lines');
  RETURN NEXT is((SELECT count(*) FROM inv.allocation a JOIN core.entry_line l ON l.id = a.credit_line_id WHERE l.entry_id = e), 2::bigint, 'two matches');
  RETURN NEXT is(t.v(a, 'status') || ' ' || t.v(b, 'status || '' '' || open_amount'), 'paid partly_paid 300.00', 'paid and partly paid');
END $$;

CREATE FUNCTION test."F4-21 an invoice dated in a closed month is posted in the first open one"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
BEGIN
  PERFORM t.close_upto('2025-05-31');
  i := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-04-15"}');
  RETURN NEXT is((SELECT invoice_date || ' ' || posting_date FROM inv.invoice WHERE id = i), '2025-04-15 2025-06-01', 'posting date moved, invoice date kept');
  RETURN NEXT is((SELECT entry_date FROM core.draft_entry WHERE id = t.draft_of(i)), '2025-06-01'::date, 'the draft is dated on it');
  i := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2024-12-20", "due_date": "2025-01-20"}');
  RETURN NEXT is((SELECT posting_date FROM inv.invoice WHERE id = i), '2025-06-01'::date, 'a date in no fiscal year too');
  RETURN NEXT is(t.post(i) IS NOT NULL, true, 'and it posts');
END $$;

CREATE FUNCTION test."F4-22 a sale to an individual needs no ICE"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Amine', jsonb_build_array(t.sitem(100)));
BEGIN
  RETURN NEXT is(t.post(i) IS NOT NULL, true, 'validates');
  RETURN NEXT is((SELECT customer -> 'ice' FROM inv.invoice_snapshot WHERE invoice_id = i), 'null'::jsonb, 'no customer ICE to print');
END $$;

CREATE FUNCTION test."F4-23 a supplier number is free again once cancelled or discarded"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.buy('Atlas', 'F-7', jsonb_build_array(t.pitem(100)));
  b uuid := t.buy('Atlas', 'F-8', jsonb_build_array(t.pitem(100)));
  c uuid := t.buy('Atlas', 'F-100', jsonb_build_array(t.pitem(500)));
BEGIN
  PERFORM t.reversed(t.post(a));
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', t.draft_of(b)));
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'purchase', 'party_id', t.party('Atlas'),
    'supplier_number', 'F-7', 'items', jsonb_build_array(t.pitem(100)))))).code, NULL, 'after a cancelled invoice');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'purchase', 'party_id', t.party('Atlas'),
    'supplier_number', 'F-8', 'items', jsonb_build_array(t.pitem(100)))))).code, NULL, 'after a discarded draft');
  PERFORM t.post(c);
  b := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', c, '{"supplier_number": "AV-100"}'))::uuid;
  PERFORM t.post(b);
  RETURN NEXT is(t.v(c, 'status'), 'cancelled', 'credited in full');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'purchase', 'party_id', t.party('Atlas'),
    'supplier_number', 'F-100', 'items', jsonb_build_array(t.pitem(100)))))).code, NULL, 'after an invoice credited in full');
END $$;

CREATE FUNCTION test."F4-24 lines of two parties cannot be matched"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  b uuid := t.sale('Amine', jsonb_build_array(t.sitem(1000)));
  e bigint;
BEGIN
  PERFORM t.post(a); PERFORM t.post(b);
  e := t.pay('Amine', ARRAY[b], 1500);
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 10)', t.v(a, 'party_line_id'), t.line_of(e, '3421')))).code,
                 'SYNC-INV-08', 'refused');
END $$;

CREATE FUNCTION test."F4-25 an invoice of total 0 is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', t.sale_json('Souk', jsonb_build_array(t.sitem(0), t.sitem(0, 'T10')))))).code,
                 'SYNC-INV-11', 'refused');
END $$;

CREATE FUNCTION test."F4-26 an invoice and an asset draft of one document both submit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'F-26', jsonb_build_array(t.pitem(300)));
  d uuid := t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'PUR_ASSET',
    jsonb_build_object('date', '2025-06-10', 'party_id', t.party('Atlas'), 'piece_ref', 'F-26',
                       'items', jsonb_build_array(jsonb_build_object('ht', 1000, 'tva_code', 'T20', 'accounts', jsonb_build_object('asset', '2340'))))))::uuid;
  r t.result;
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(i)))).code, NULL, 'the invoice submits');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code, NULL, 'the asset draft submits');
  RETURN NEXT ok(r.value LIKE '%Possible duplicate%', 'with the duplicate-piece warning');
END $$;

CREATE FUNCTION test."F4-27 item HT is rounded once per item"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(3, 'T20', 0.333)));
  c uuid;
BEGIN
  RETURN NEXT is((SELECT ht FROM inv.invoice_item WHERE invoice_id = i), 1.00, 'HT 1,00');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', t.sale_json('Souk', jsonb_build_array(t.sitem(3, 'T20', 0.3333)))))).code,
                 'SYNC-INV-17', 'a fourth decimal is refused');
  -- two items of 0,15 at 10 % off: 0,135 each, rounded per item
  i := t.sale('Souk', jsonb_build_array(t.sitem(0.15) || '{"discount_pct": 10}', t.sitem(0.15) || '{"discount_pct": 10}'));
  RETURN NEXT is(t.v(i, 'ht'), '0.28', 'HT 0,14 + 0,14');
  PERFORM t.post(i);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{}'))::uuid;
  RETURN NEXT is((SELECT string_agg(discount_pct || ' ' || ht, ', ' ORDER BY line_no) FROM inv.invoice_item WHERE invoice_id = c), '10.00 0.14, 10.00 0.14',
                 'its credit note keeps the discount');
END $$;

CREATE FUNCTION test."F4-28 an invoice is never paid twice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  p1 uuid;
  p2 uuid;
  e  bigint;
  r  t.result;
BEGIN
  PERFORM t.post(i);
  p1 := btrim((t.pay_draft('Souk', ARRAY[i], ref => 'VIR-A')).value, '"');
  p2 := btrim((t.pay_draft('Souk', ARRAY[i], ref => 'VIR-B')).value, '"');
  PERFORM t.post_draft(p1);
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', p2));
  r := t.run('ilyas', t.approve(p2));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-INV-09 Amount is more than what remains to match (0,00)', 'a second payment planned earlier: refused at validation');
  RETURN NEXT is((t.pay_draft('Souk', ARRAY[i], ref => 'VIR-C')).code, 'SYNC-INV-09', 'a new one: refused at once');
  e := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'CUST_PAY',
         jsonb_build_object('date', '2025-06-21', 'party_id', t.party('Souk'), 'piece_ref', 'VIR-D', 'amount', 500)))::uuid);
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 0.01)', t.v(i, 'party_line_id'), t.line_of(e, '3421')))).code,
                 'SYNC-INV-09', 'a manual match beyond the remaining: refused');
  RETURN NEXT is(t.v(i, 'open_amount'), '0.00', 'the invoice stays paid once');
END $$;

CREATE FUNCTION test."F4-31 opening, reversed and reversal lines are not matchable"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a  uuid := t.buy('Atlas', 'F-31', jsonb_build_array(t.pitem(100)));
  b  uuid := t.buy('Atlas', 'F-32', jsonb_build_array(t.pitem(100)));
  s  uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  ea bigint := t.post(a);
  eb bigint;
  rv bigint;
  pay bigint;
  pay2 bigint;
  rv2 bigint;
  an bigint;
  pay26 bigint;
BEGIN
  eb := t.post(b);
  PERFORM t.post(s);
  rv := t.reversed(ea);
  pay := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'SUPP_PAY',
           jsonb_build_object('date', '2025-06-21', 'party_id', t.party('Atlas'), 'piece_ref', 'VIR-S', 'amount', 50)))::uuid);
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 1)', t.line_of(pay, '4411'), t.line_of(ea, '4411')))).code,
                 'SYNC-INV-20', 'a line of a reversed entry');
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 1)', t.line_of(rv, '4411'), t.line_of(eb, '4411')))).code,
                 'SYNC-INV-20', 'a line of a reversal');
  pay2 := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'SUPP_PAY',
            jsonb_build_object('date', '2025-06-22', 'party_id', t.party('Atlas'), 'piece_ref', 'VIR-T', 'amount', 30)))::uuid);
  rv2 := t.reversed(pay2);
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 1)', t.line_of(pay2, '4411'), t.line_of(eb, '4411')))).code,
                 'SYNC-INV-20', 'a reversed entry''s line on the debit side');
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 1)', t.line_of(pay, '4411'), t.line_of(rv2, '4411')))).code,
                 'SYNC-INV-20', 'a reversal''s line on the credit side');
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 1)', t.line_of(pay, '4411'), t.line_of(eb, '4411')))).code,
                 NULL, 'ordinary lines match');
  -- 2026 opens with Souk's 120,00 on 3421 in its opening entries.
  an := t.must('ilyas', t.approve(t.opening_draft()))::bigint;
  pay26 := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'CUST_PAY',
             jsonb_build_object('date', '2026-01-02', 'party_id', t.party('Souk'), 'piece_ref', 'VIR-26', 'amount', 120)))::uuid);
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 1)',
                   (SELECT id FROM core.entry_line WHERE entry_id = an AND account_no = '3421'), t.line_of(pay26, '3421')))).code,
                 'SYNC-INV-20', 'an opening line');
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 120)', t.v(s, 'party_line_id'), t.line_of(pay26, '3421')))).code,
                 NULL, 'the 2025 invoice line itself matches across years');
END $$;

CREATE FUNCTION test."F4-32 a reversed purchase is cancelled; a matched one is not reversed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.buy('Atlas', 'F-32', jsonb_build_array(t.pitem(100)));
  b uuid := t.buy('Atlas', 'F-33', jsonb_build_array(t.pitem(100)));
  eb bigint;
  r t.result;
BEGIN
  PERFORM t.reversed(t.post(a));
  RETURN NEXT is(t.v(a, 'status'), 'cancelled', 'cancelled');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'purchase', 'party_id', t.party('Atlas'),
    'supplier_number', 'F-32', 'items', jsonb_build_array(t.pitem(100)))))).code, NULL, 'its supplier number is free');
  eb := t.post(b);
  PERFORM t.pay('Atlas', ARRAY[b], 50, '2025-06-20', ARRAY[50]);
  r := t.run('aya', format('SELECT core.entry_reverse(%s)', eb));
  RETURN NEXT is(r.code, 'SYNC-INV-10', 'a matched purchase is not reversed');
  RETURN NEXT matches(r.message, '^Line is matched \(allocation \d+\); unmatch it first$', 'naming the match');
END $$;

CREATE FUNCTION test."F4-33 evidence is added once to a hand-posted payment"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.post_draft(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', 'SUPP_PAY',
                jsonb_build_object('date', '2025-06-21', 'party_id', t.party('Atlas'), 'piece_ref', 'CHQ-9', 'amount', 100)))::uuid);
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L)', e, 'cash'))).code, 'SYNC-INV-14', 'cash on a bank journal: refused');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L)', e, 'cheque'))).code, 'SYNC-INV-13', 'a cheque without its number: refused');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L, %L)', e, 'cheque', 'CHQ-9'))).code, NULL, 'added');
  RETURN NEXT is((SELECT method || ' ' || reference FROM inv.payment WHERE entry_id = e), 'cheque CHQ-9', 'one row');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE category = 'plugin' AND action = 'payment_evidence_add' AND object_id = e::text), 1::bigint, 'one plugin audit row');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_evidence_add(%s, %L, %L)', e, 'cheque', 'CHQ-10'))).code, 'SYNC-INV-12', 'a second add: refused');
  RETURN NEXT is((t.run('ilyas', format('SELECT inv.payment_evidence_add(%s, %L, %L)', e, 'cheque', 'CHQ-10'))).code, '42501', 'only an accountant adds it');
END $$;

CREATE FUNCTION test."F4-34 a due date beyond 120 days needs the sector decree"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  j jsonb := t.sale_json('Souk', jsonb_build_array(t.sitem(100)), '{"due_date": "2025-11-07"}');
  r t.result;
BEGIN
  r := t.run('aya', format('SELECT inv.invoice_create(%L)', j));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-INV-16 Due date must be within 120 days of the invoice date', '150 days without the decree');
  UPDATE core.party SET sector_decree_ref = 'Decree 2-24-123' WHERE name = 'Souk';
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', j))).code, NULL, 'accepted with it');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', j || '{"due_date": "2025-12-08"}'))).code, 'SYNC-INV-16', 'never beyond 180');
END $$;

CREATE FUNCTION test."F4-35 cash above the daily limit to one supplier is a warning, never a refusal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'CL-1', jsonb_build_array(t.pitem(5833.33)));
  r t.result;
BEGIN
  PERFORM t.post(i);
  r := t.pay_draft('Atlas', ARRAY[i], 'cash', NULL, '2025-06-20', NULL, 'CAI');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', btrim(r.value, '"')));
  RETURN NEXT is(r.code, NULL, 'submitted');
  RETURN NEXT ok(r.value LIKE '%inv_cash_limit: cash to Atlas reaches 7 000,00 this day%', 'with the warning');
  -- 4 000,00 cash by hand without its record, then 4 000,00 through a payment the same day
  PERFORM t.hand('CAI', '2025-06-21', '[["4411", 4000, 0, null, "Atlas"], ["5161", 0, 4000]]');
  i := t.buy('Atlas', 'CL-2', jsonb_build_array(t.pitem(3333.33)));
  PERFORM t.post(i);
  r := t.pay_draft('Atlas', ARRAY[i], 'cash', NULL, '2025-06-21', NULL, 'CAI');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', btrim(r.value, '"')));
  RETURN NEXT ok(r.value LIKE '%inv_cash_limit: cash to Atlas reaches 8 000,00 this day%', 'the cash posted by hand counts');
END $$;

CREATE FUNCTION test."F4-36 a credit note copies and only reduces lines of a posted invoice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(100, 'T20', 2)));
  p uuid := t.buy('Atlas', 'F-36', jsonb_build_array(t.pitem(100)));
  s uuid := t.sale('Souk', jsonb_build_array(t.sitem(100), t.sitem(120, 'EXO')));
  c uuid;
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{}'))).code, 'SYNC-INV-15', 'not on an unposted invoice');
  PERFORM t.post(i);
  PERFORM t.post(s);
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "quantity": 3}]}'))).code, 'SYNC-INV-17', 'more quantity');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 150}]}'))).code, 'SYNC-INV-17', 'a higher price');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 9}]}'))).code, 'SYNC-INV-17', 'a line it does not have');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', s, '{"items": [{"line_no": 1}, {"line_no": 1}]}'))).code,
                 'SYNC-INV-17', 'one line twice in a note');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', s, '{"items": [{"line_no": 1}]}'))::uuid;
  PERFORM t.post(c);
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', s, '{"items": [{"line_no": 1, "unit_price": 1}]}'))).message,
                 'Item 1: line 1 has 0,00 left to credit', 'a line already credited in full');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "quantity": 1}]}'))::uuid;
  RETURN NEXT is((SELECT description || ' ' || tva_code || ' ' || account_no || ' ' || quantity || ' ' || credits_line_no FROM inv.invoice_item WHERE invoice_id = c),
                 'Goods T20 7111 1.000 1', 'copied, reduced');
  RETURN NEXT is(t.lines(t.draft_of(c)), '7111 T20 D 100.00 | 4455 T20 D 20.00 | 3421 C 120.00', 'the credit note lines');
  PERFORM t.post(c);
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', c, '{}'))).code, 'SYNC-INV-15', 'not on a posted credit note');
  PERFORM t.reversed(t.post(p));
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', p, '{"supplier_number": "AV-1"}'))).code, 'SYNC-INV-15', 'not on a cancelled purchase');
END $$;

CREATE FUNCTION test."F4-37 a credit note is matched to its invoice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000, 'EXO')));
  c uuid;
BEGIN
  PERFORM t.post(i);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 200}]}'))::uuid;
  PERFORM t.post(c);
  RETURN NEXT is(t.v(i, 'status || '' '' || open_amount'), 'credited 800.00', 'credited, 800,00 open');
  RETURN NEXT is(t.v(c, 'number || '' '' || status'), 'AV-2025-0001 paid', 'the credit note is numbered and applied');
  RETURN NEXT is((SELECT source FROM inv.allocation), 'credit', 'one match, source credit');
  PERFORM t.pay('Souk', ARRAY[i], 300, '2025-06-20', ARRAY[300]);
  RETURN NEXT is(t.v(i, 'status || '' '' || open_amount'), 'partly_paid 500.00', 'then partly paid, 500,00 open');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 800}]}'))::uuid;
  PERFORM t.post(c);
  RETURN NEXT is(t.v(i, 'status') || ' ' || t.v(c, 'status || '' '' || open_amount'), 'cancelled partly_paid 300.00',
                 'credited in full: cancelled; 300,00 of the credit note stays unapplied');
END $$;

CREATE FUNCTION test."F4-38 the number takes the posting date's year, the rate the invoice date's"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
BEGIN
  PERFORM t.opening_draft();
  i := t.sale('Souk', jsonb_build_array(t.sitem(1000, 'T14')), '{"invoice_date": "2025-12-31", "due_date": "2026-01-31"}');
  RETURN NEXT is((SELECT posting_date FROM inv.invoice WHERE id = i), '2026-01-01'::date, 'posted in 2026');
  RETURN NEXT is(t.lines(t.draft_of(i)), '3421 D 1180.00 | 7111 T14 C 1000.00 | 4455 T14 C 180.00', 'at the 18 % of 31/12/2025, not the 20 % of 2026');
  PERFORM t.post(i);
  RETURN NEXT is(t.v(i, 'number'), 'FAC-2026-0001', 'numbered in 2026');
  i := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"invoice_date": "2026-01-02"}'))::uuid;
  RETURN NEXT is(t.lines(t.draft_of(i)),
                 '7111 T14 D 1000.00 | 4455 T14 D 180.00 | 3421 C 1180.00', 'its credit note of 02/01/2026 at the same 18 %');
END $$;

CREATE FUNCTION test."F4-39 a cheque on a cash journal is refused at submit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  r t.result;
BEGIN
  PERFORM t.post(i);
  r := t.run('aya', format('SELECT core.draft_submit(%L)', btrim((t.pay_draft('Souk', ARRAY[i], 'cheque', 'CHQ-1', journal => 'CAI')).value, '"')));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-15 Blocked by: Method cheque doesn''t fit journal CAI (SYNC-INV-14)', 'refused');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', btrim((t.pay_draft('Souk', ARRAY[i], 'cash', NULL, journal => 'BQ')).value, '"')));
  RETURN NEXT is(r.message, 'Blocked by: Method cash doesn''t fit journal BQ (SYNC-INV-14)', 'and cash on a bank journal');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', btrim((t.pay_draft('Souk', ARRAY[i], 'cash', NULL)).value, '"')));
  RETURN NEXT is(r.code, NULL, 'cash goes to the cash journal');
END $$;

CREATE FUNCTION test."F4-40 a purchase credit note keeps its supplier number"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p uuid := t.buy('Atlas', 'F-40', jsonb_build_array(t.pitem(500)));
  c uuid;
BEGIN
  PERFORM t.post(p);
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', p, '{}'))).code, '22023', 'its supplier number is required');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', p, '{"supplier_number": "AV-ATLAS-3"}'))::uuid;
  PERFORM t.post(c);
  RETURN NEXT is((SELECT supplier_number FROM inv.invoice WHERE id = c), 'AV-ATLAS-3', 'its own number');
  RETURN NEXT is((SELECT count(*) FROM inv.invoice_number), 0::bigint, 'no AV number');
  RETURN NEXT is(t.lines(t.draft_of(c)), '4411 D 600.00 | 6111 T20 C 500.00 | 34552 T20 C 100.00', 'the supplier credit note lines');
  RETURN NEXT is(t.v(p, 'status'), 'cancelled', 'the purchase, credited in full, is cancelled');
END $$;

CREATE FUNCTION test."F4-41 party history gives the average days to pay"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000, 'EXO')), '{"invoice_date": "2025-01-10"}');
  h json;
BEGIN
  PERFORM t.post(i);
  PERFORM t.pay('Souk', ARRAY[i], 200, '2025-02-10', ARRAY[200]);
  PERFORM t.pay('Souk', ARRAY[i], 800, '2025-05-10', ARRAY[800]);
  h := t.must('aya', format('SELECT inv.party_history(%L)', t.party('Souk')))::json;
  RETURN NEXT is(h ->> 'average_days_to_pay', '120.0', '120 days');
  RETURN NEXT is(json_array_length(h -> 'payments'), 2, 'two payments');
  RETURN NEXT is(h ->> 'open_amount', '0.00', 'nothing open');
  RETURN NEXT is((t.run('admin', format('SELECT inv.party_history(%L)', t.party('Souk')))).code, '42501', 'not for the sysadmin');
END $$;

CREATE FUNCTION test."F4-42 a deactivated TVA code is refused on a new invoice, kept by a credit note of an older one"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(100, 'T10')));
  j uuid;
BEGIN
  PERFORM t.post(i);
  UPDATE core.tva_code SET active = false WHERE code = 'T10';
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_create(%L)', t.sale_json('Souk', jsonb_build_array(t.sitem(100, 'T10')))))).code,
                 'SYNC-INV-17', 'new invoice refused');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1}]}'))).code, NULL,
                 'the credit note keeps T10');
  UPDATE core.tva_code SET active = true WHERE code = 'T10';
  j := t.sale('Souk', jsonb_build_array(t.sitem(100, 'T10')));
  UPDATE core.tva_code SET active = false WHERE code = 'T10';
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft_of(j)))).message,
                 'Blocked by: Item 1: TVA code T10 is not active (SYNC-INV-17)', 'an invoice made before the code was deactivated: refused at submit');
END $$;

-- A payment of `amount` to a supplier, posted by hand in BQ; returns its 4411 line.
CREATE FUNCTION t.paid_by_hand(supplier text, amount numeric) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', 'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (''BQ'', ''2025-06-12'', ''Paid'', ''VIR-9'') RETURNING id');
  e bigint;
BEGIN
  PERFORM t.must('aya', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, debit, credit) VALUES (%1$L, 1, ''4411'', %2$L, %3$s, 0), (%1$L, 2, ''5141'', NULL, 0, %3$s)',
    d, t.party(supplier), amount));
  e := t.post_draft(d);
  RETURN t.line_of(e, '4411');
END
$$;

CREATE FUNCTION test."F4-43 an entry being reversed takes no new match"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e  bigint := t.purchased();
  pl bigint := t.paid_by_hand('Atlas', 50);
  d  uuid := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT inv.allocate(%s, %s, 50)', pl, t.line_of(e, '4411')))).code, 'SYNC-INV-20', 'reversal requested');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, NULL, 'the reversal posts');
END $$;

CREATE FUNCTION test."F4-44 a match that appears after a reversal request blocks its validation"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e  bigint := t.purchased();
  pl bigint := t.paid_by_hand('Atlas', 50);
  d  uuid := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
BEGIN
  -- what a payment validated at the same moment as the request would leave
  SET LOCAL session_replication_role = replica;
  INSERT INTO inv.allocation (kind, debit_line_id, credit_line_id, amount, source, on_date) VALUES ('match', pl, t.line_of(e, '4411'), 50, 'manual', '2025-06-12');
  SET LOCAL session_replication_role = origin;
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, 'SYNC-INV-10', 'validation refused');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE reverses_entry_id = e), 0::bigint, 'nothing reversed');
END $$;

CREATE FUNCTION test."F4-45 sale numbers keep every digit after 9999"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
BEGIN
  INSERT INTO inv.number_counter (fiscal_year_id, series, last_number) SELECT id, 'FAC', 9999 FROM core.fiscal_year;
  PERFORM t.post(i);
  RETURN NEXT is((SELECT ref FROM inv.invoice_number WHERE invoice_id = i), 'FAC-2025-10000', 'FAC-2025-10000');
END $$;

CREATE FUNCTION test."F4-46 a reversed credit note gives its amount back"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p uuid := t.buy('Atlas', 'F-46', jsonb_build_array(t.pitem(500)));
  c uuid;
  e bigint;
BEGIN
  PERFORM t.post(p);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', p, '{"supplier_number": "AV-46"}'))::uuid;
  e := t.post(c);
  RETURN NEXT is(t.v(p, 'status'), 'cancelled', 'credited in full: cancelled');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT id FROM inv.allocation WHERE source = 'credit'), 'Wrong credit note'));
  PERFORM t.reversed(e);
  RETURN NEXT is(t.v(p, 'status || '' '' || credited || '' '' || open_amount'), 'open 0 600.00', 'the credit note reversed: open again for 600,00');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', p, '{"supplier_number": "AV-46B"}'))).code, NULL,
                 'and it can be credited again in full');
END $$;

CREATE FUNCTION test."F4-47 an aged balance pinned to a seal keeps what came after it out"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  p uuid := t.buy('Atlas', 'F-47', jsonb_build_array(t.pitem(100)));
  n bigint;
  e bigint;
BEGIN
  PERFORM t.post(i);
  e := t.post(p);
  n := (SELECT max(id) FROM core.entry_seal);
  PERFORM t.pay('Souk', ARRAY[i], NULL, '2025-06-20');
  PERFORM t.reversed(e);
  RETURN NEXT is(t.must('aya', format($q$SELECT total FROM inv.aged_balance('2025-06-29', 'customers', %s) WHERE party_name = 'Souk'$q$, n)),
                 '1200.00', 'the payment sealed after it leaves the invoice open');
  RETURN NEXT is(t.must('aya', format($q$SELECT total FROM inv.aged_balance('2025-06-29', 'suppliers', %s) WHERE party_name = 'Atlas'$q$, n)),
                 '120.00', 'the reversal sealed after it leaves the purchase in');
  RETURN NEXT is(t.must('aya', $q$SELECT count(*) FROM inv.aged_balance('2025-06-29', 'customers') WHERE party_name = 'Souk'$q$),
                 '0', 'unpinned: paid');
END $$;

CREATE FUNCTION test."F4-48 an invoice reads its TVA on sub-accounts of the TVA accounts"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
BEGIN
  -- C3.13: the templates on 4455 step aside while it gets its sub-account
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('SALE')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('SALE_CREDIT')$q$);
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('44551', 'TVA facturée 20 %')$q$);
  PERFORM t.must('ilyas', t.publish('SALE', jsonb_build_array(t.line('D', '3421', 'ttc', true), t.line('C', '{revenue:71}', 'ht'), t.line('C', '44551', 'tva')), 'VTE'));
  i := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  RETURN NEXT is(t.lines(t.draft_of(i)), '3421 D 120.00 | 7111 T20 C 100.00 | 44551 T20 C 20.00', 'the tax on 44551');
  RETURN NEXT is(t.v(i, 'ht || ''/'' || tva || ''/'' || ttc'), '100.00/20.00/120.00', 'HT, TVA, TTC');
END $$;

CREATE FUNCTION test."F4-49 books readers read the open items"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
BEGIN
  PERFORM t.post(i);
  RETURN NEXT is((t.run('aya', 'SELECT open_amount FROM inv.v_open_item')).value, '1200.00', 'an accountant');
  RETURN NEXT is((t.run('ilyas', 'SELECT open_amount FROM inv.v_open_item')).value, '1200.00', 'a finance manager');
  RETURN NEXT is((t.run('omar', 'SELECT open_amount FROM inv.v_open_item')).value, '1200.00', 'an auditor');
END $$;

CREATE FUNCTION test."F4-50 an invoice dated in an open month before the TVA lock keeps its date"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r json;
  i uuid;
BEGIN
  UPDATE core.company SET demo_today = '2025-07-10';
  r := t.must('aya', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$)::json;
  IF r ->> 'draft_id' IS NOT NULL THEN
    PERFORM t.post_draft((r ->> 'draft_id')::uuid);
  END IF;
  RETURN NEXT is((SELECT period_from || ' ' || period_to FROM tva.lock), '2025-06-01 2025-06-30', 'June is filed');
  i := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-05-15"}');
  RETURN NEXT is((SELECT posting_date FROM inv.invoice WHERE id = i), '2025-05-15'::date, 'May is open and not filed: its own date');
  i := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-06-15"}');
  RETURN NEXT is((SELECT posting_date FROM inv.invoice WHERE id = i), '2025-07-01'::date, 'June is filed: the day after');
END $$;

CREATE FUNCTION test."F4-53 a compensation that moves bank or cash money is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i   uuid := t.buy('Atlas', 'OD-120', jsonb_build_array(t.pitem(100)));
  e   bigint;
  doc text;
BEGIN
  PERFORM t.post(i);
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('51611', 'Till 1')$q$);
  doc := t.must('aya', t.upload($b$convert_to('%PDF-agreement', 'UTF8')$b$));
  e := t.hand('OD', '2025-06-20', '[["4411", 120, 0, null, "Atlas"], ["5141", 0, 120]]');
  RETURN NEXT is((t.run('aya', format($q$SELECT inv.payment_evidence_add(%s, 'compensation', NULL, NULL, %L)$q$, e, doc))).code,
                 'SYNC-INV-14', 'an OD entry paying from the bank, as a compensation: refused');
  e := t.hand('OD', '2025-06-20', '[["4411", 120, 0, null, "Atlas"], ["51611", 0, 120]]');
  RETURN NEXT is((t.run('aya', format($q$SELECT inv.payment_evidence_add(%s, 'compensation', NULL, NULL, %L)$q$, e, doc))).code,
                 'SYNC-INV-14', 'from a sub-account of the cash account: refused');
  RETURN NEXT is((SELECT count(*) FROM inv.payment), 0::bigint, 'no evidence stored');
END $$;

CREATE FUNCTION test."F4-54 an advance made from its template alone keeps its TVA code"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.must('aya', format('SELECT core.draft_from_template(''CUST_ADVANCE'', %L)', jsonb_build_object(
              'party_id', t.party('Souk'), 'amount', 120, 'tva_code', 'T20', 'date', '2025-06-05', 'piece_ref', 'ADV-1')))::uuid;
BEGIN
  RETURN NEXT ok((SELECT NOT meta ? 'inv' FROM core.draft_entry WHERE id = d), 'no payment meta');
  PERFORM t.must('aya', format($q$UPDATE core.draft_line SET tax_code = NULL WHERE draft_id = %L AND account_no = '4421'$q$, d));
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', d))).message,
                 'Blocked by: An advance needs its TVA code (SYNC-INV-22)', 'its code taken off by hand: refused at submit');
END $$;

CREATE FUNCTION test."F4-55 cash to two suppliers in one draft: each is checked against the limit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.must('aya', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref)
                               VALUES ('CAI', '2025-06-20', 'Two suppliers', 'CAI-2') RETURNING id$q$)::uuid;
  r t.result;
BEGIN
  PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, debit, credit) VALUES
    (%1$L, 1, '4411', %2$L, 100, 0), (%1$L, 2, '4411', %3$L, 6000, 0), (%1$L, 3, '5161', NULL, 0, 6100)$q$, d, t.party('Hassan'), t.party('Atlas')));
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code, NULL, 'submitted');
  RETURN NEXT ok(r.value LIKE '%inv_cash_limit: cash to Atlas reaches 6 000,00 this day%', 'the supplier above the limit is warned of');
  RETURN NEXT ok(r.value NOT LIKE '%cash to Hassan%', 'the one under it is not');
END $$;

CREATE FUNCTION test."F4-56 a payment in a journal that is neither bank nor cash is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.buy('Atlas', 'OD-121', jsonb_build_array(t.pitem(100)));
  r t.result;
BEGIN
  PERFORM t.post(i);
  r := t.pay_draft('Atlas', ARRAY[i], 'transfer', 'V-OD', '2025-06-20', 120, 'OD');
  RETURN NEXT is(r.code, 'SYNC-INV-14', 'refused');
  RETURN NEXT is(r.message, 'Method transfer doesn''t fit journal OD', 'naming the method and the journal');
END $$;

CREATE FUNCTION test."F4-57 an invoice's draft is labelled by its kind and party"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  p uuid := t.buy('Atlas', 'L-57', jsonb_build_array(t.pitem(100)));
  sc uuid;
  pc uuid;
BEGIN
  PERFORM t.post(s);
  PERFORM t.post(p);
  sc := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', s, '{"items": [{"line_no": 1, "unit_price": 10}]}'))::uuid;
  pc := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', p, '{"supplier_number": "AV-57", "items": [{"line_no": 1, "unit_price": 10}]}'))::uuid;
  RETURN NEXT is((SELECT string_agg(d.label, ' | ' ORDER BY d.created_at) FROM core.draft_entry d
                   WHERE d.id IN (t.draft_of(s), t.draft_of(p), t.draft_of(sc), t.draft_of(pc))),
                 'Sale Souk | Purchase Atlas | Credit note Souk | Supplier credit note Atlas', 'each its own');
END $$;

CREATE FUNCTION test."F4-58 a sale's piece reference comes from a counter"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s1 uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  s2 uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  p1 uuid := t.buy('Atlas', 'L-58', jsonb_build_array(t.pitem(100)));
  a  text;
  b  text;
BEGIN
  a := (SELECT piece_ref FROM core.draft_entry WHERE id = t.draft_of(s1));
  b := (SELECT piece_ref FROM core.draft_entry WHERE id = t.draft_of(s2));
  RETURN NEXT matches(a, '^INV-[0-9]{6}$', 'six digits');
  RETURN NEXT is(substr(b, 5)::int, substr(a, 5)::int + 1, 'the next sale, the next number');
  RETURN NEXT is((SELECT piece_ref FROM core.draft_entry WHERE id = t.draft_of(p1)), 'L-58', 'a purchase keeps its supplier number');
END $$;

CREATE FUNCTION test."F4-59 a late customer is reminded at most once a day, by an accountant or a finance manager"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  souk uuid := t.party('Souk');
  i    uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)), '{"due_date": "2025-06-20"}');
  a    bigint;
  b    bigint;
BEGIN
  PERFORM t.post(i);
  UPDATE core.company SET demo_today = '2025-06-24';
  a := t.must('aya', format('SELECT inv.remind(%L)', souk))::bigint;
  UPDATE core.company SET demo_today = '2025-06-25';
  b := t.must('ilyas', format('SELECT inv.remind(%L)', souk))::bigint;
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r.on_date, r.reminded_by = t.uid('aya'), r.reminded_by = t.uid('ilyas')) ORDER BY r.id)
                    FROM inv.reminder r WHERE r.party_id = souk),
                 '[["2025-06-24", true, false], ["2025-06-25", false, true]]'::jsonb, 'each reminder with its day and who');
  RETURN NEXT is((SELECT array_agg(object_id ORDER BY id) FROM core.audit_log WHERE category = 'plugin' AND action = 'remind'),
                 ARRAY[souk::text, souk::text], 'each one audited, on the customer');
  RETURN NEXT is((t.run('aya', format('SELECT inv.remind(%L)', souk))).code, 'SYNC-INV-24', 'once a day');
  RETURN NEXT is((t.run('ilyas', format('SELECT inv.remind(%L)', t.party('Amine')))).code, 'SYNC-INV-23', 'no overdue sale');
  RETURN NEXT is((t.run('ilyas', format('SELECT inv.remind(%L)', '00000000-0000-0000-0000-000000000000'))).code, 'P0002', 'an unknown party: not found');
  RETURN NEXT is((t.run('omar', format('SELECT inv.remind(%L)', souk))).code, '42501', 'not the auditor: no grant');
  RETURN NEXT is((t.run('postgres', format('UPDATE inv.reminder SET on_date = on_date + 1 WHERE id = %s', a))).code, 'SYNC-ECR-00', 'never changes');
  RETURN NEXT is((t.run('postgres', format('DELETE FROM inv.reminder WHERE id = %s', b))).code, 'SYNC-ECR-00', 'never goes');
  PERFORM t.pay('Souk', ARRAY[i], NULL, '2025-06-25');
  UPDATE core.company SET demo_today = '2025-06-26';
  RETURN NEXT is((t.run('aya', format('SELECT inv.remind(%L)', souk))).code, 'SYNC-INV-23', 'paid: nothing to remind');
END $$;

CREATE FUNCTION test."F4-61 an advance goes whole to 4421: it is not turned into a sale"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  x record;
  r t.result;
BEGIN
  d := t.must('aya', format('SELECT core.draft_from_template(''CUST_ADVANCE'', %L)', jsonb_build_object(
         'party_id', t.party('Souk'), 'amount', 120, 'tva_code', 'T20', 'date', '2025-06-05', 'piece_ref', 'ADV-1')))::uuid;
  FOR x IN SELECT * FROM (VALUES
      ('booked as a sale', '[["5141", 120, 0], ["7111", 0, 120]]', 'SYNC-INV-25'),
      ('booked as a sale with its tax', '[["5141", 120, 0], ["7111", 0, 100], ["4455", 0, 20]]', 'SYNC-INV-25'),
      ('a part of it as a sale', '[["5141", 120, 0], ["4421", 0, 20], ["7111", 0, 100]]', 'SYNC-INV-25'),
      ('on the other side', '[["5141", 0, 120], ["4421", 120, 0]]', 'SYNC-INV-25'),
      ('with the bank''s fee', '[["5141", 110, 0], ["6147", 10, 0], ["4421", 0, 120]]', NULL)) v(what, lines, code) LOOP
    BEGIN
      PERFORM t.must('aya', format('DELETE FROM core.draft_line WHERE draft_id = %L', d));
      PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, tax_code, debit, credit)
        SELECT %L, n, l ->> 0, CASE WHEN l ->> 0 LIKE '4421%%' THEN %L::uuid END, CASE WHEN l ->> 0 ~ '^(4421|7|4455)' THEN 'T20' END, (l ->> 1)::numeric, (l ->> 2)::numeric
          FROM jsonb_array_elements(%L) WITH ORDINALITY g(l, n)$q$, d, t.party('Souk'), x.lines));
      r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
      RAISE EXCEPTION USING ERRCODE = 'TT000';
    EXCEPTION WHEN SQLSTATE 'TT000' THEN NULL;
    END;
    RETURN NEXT is(coalesce(substring(r.message FROM 'SYNC-INV-\d+'), r.code), x.code, x.what);
  END LOOP;
  UPDATE core.draft_entry SET meta = '{"inv": {"payment": {"method": "transfer", "reference": "V-1"}}}' WHERE id = d;
  RETURN NEXT is((t.reopen(d, '{"lines": []}')).message, 'Blocked by: An advance is money received by the bank or the cash, whole on account 4421 (SYNC-INV-25)', 'recorded as a payment, its lines are not taken away either');
  RETURN NEXT ok(t.post_draft(d) IS NOT NULL, 'as made, it validates');
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', (SELECT id FROM core.entry WHERE draft_id = d)))::uuid;
  RETURN NEXT ok(t.post_draft(d) IS NOT NULL, 'and is reversed');
END $$;

CREATE FUNCTION test."F4-62 an advance is money received, its bank fee apart or not"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  x record;
  r t.result;
BEGIN
  FOR x IN SELECT * FROM (VALUES
      ('as made, in the general journal', 'OD', '[["5141", 120, 0], ["4421", 0, 120]]', 'SYNC-INV-25'),
      ('as made, in the sales journal', 'VTE', '[["5141", 120, 0], ["4421", 0, 120]]', 'SYNC-INV-25'),
      ('from what the customer owes', 'BQ', '[["5141", 1, 0], ["3421", 119, 0], ["4421", 0, 120]]', 'SYNC-INV-25'),
      ('from the sales', 'BQ', '[["5141", 20, 0], ["7111", 100, 0], ["4421", 0, 120]]', 'SYNC-INV-25'),
      ('its TVA taken back', 'BQ', '[["5141", 100, 0], ["4455", 20, 0], ["4421", 0, 120]]', 'SYNC-INV-25'),
      ('a part taken back', 'BQ', '[["5141", 20, 0], ["4421", 100, 0], ["4421", 0, 120]]', 'SYNC-INV-25'),
      ('with nothing left in the bank', 'BQ', '[["5141", 120, 0], ["4421", 0, 120], ["6147", 120, 0], ["5141", 0, 120]]', 'SYNC-INV-25'),
      ('with the bank''s fee on a line of its own', 'BQ', '[["5141", 120, 0], ["4421", 0, 120], ["6147", 10, 0], ["5141", 0, 10]]', NULL),
      ('in cash', 'CAI', '[["5161", 120, 0], ["4421", 0, 120]]', NULL)) v(what, journal, lines, code) LOOP
    BEGIN
      d := t.must('aya', format('SELECT core.draft_from_template(''CUST_ADVANCE'', %L)', jsonb_build_object(
             'party_id', t.party('Souk'), 'amount', 120, 'tva_code', 'T20', 'date', '2025-06-05', 'piece_ref', 'ADV-2')))::uuid;
      PERFORM t.must('aya', format('UPDATE core.draft_entry SET journal_code = %L WHERE id = %L', x.journal, d));
      PERFORM t.must('aya', format('DELETE FROM core.draft_line WHERE draft_id = %L', d));
      PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, tax_code, debit, credit)
        SELECT %L, n, l ->> 0, CASE WHEN l ->> 0 ~ '^(4421|3421)' THEN %L::uuid END, CASE WHEN l ->> 0 ~ '^(4421|7|4455)' THEN 'T20' END, (l ->> 1)::numeric, (l ->> 2)::numeric
          FROM jsonb_array_elements(%L) WITH ORDINALITY g(l, n)$q$, d, t.party('Souk'), x.lines));
      r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
      IF r.code IS NULL THEN
        r := t.run('ilyas', t.approve(d));
      END IF;
      RAISE EXCEPTION USING ERRCODE = 'TT000';
    EXCEPTION WHEN SQLSTATE 'TT000' THEN NULL;
    END;
    RETURN NEXT is(coalesce(substring(r.message FROM 'SYNC-\w+-\d+'), r.code), x.code, x.what || CASE WHEN x.code IS NULL THEN ': validated' ELSE ': refused' END);
  END LOOP;
  -- one submitted before the check was there is stopped at the validation
  d := t.must('aya', format('SELECT core.draft_from_template(''CUST_ADVANCE'', %L)', jsonb_build_object(
         'party_id', t.party('Souk'), 'amount', 120, 'tva_code', 'T20', 'date', '2025-06-05', 'piece_ref', 'ADV-3')))::uuid;
  RETURN NEXT ok((t.reopen(d, '{"journal": "OD"}')).value LIKE '%SYNC-INV-25%', 'saved in the general journal: listed');
  DELETE FROM core.draft_check WHERE code = 'inv_payment_evidence';
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  INSERT INTO core.draft_check (code, plugin, fn) VALUES ('inv_payment_evidence', 'inv', 'inv.check_payment_evidence(uuid, text)');
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, 'SYNC-INV-25', 'submitted all the same: not validated');
END $$;

-- What the Invoices screen reads, as `who`.
CREATE FUNCTION t.screen(who text DEFAULT 'aya', side text DEFAULT 'customers', after uuid DEFAULT NULL) RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, format('SELECT inv.screen(%L, %L)', side, after))::jsonb;

-- Its parties with their sums, then their invoices: `Souk 1200.00-0.00 late 5: 1200.00-0.00 A 100.00`.
CREATE FUNCTION t.lanes(s jsonb) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN (SELECT string_agg(concat_ws(' ', p ->> 'name', (p ->> 'invoiced') || '-' || (p ->> 'settled'), 'late ' || (p ->> 'late')) || ': ' ||
                   (SELECT string_agg(concat_ws(' ', (i ->> 'total') || '-' || (i ->> 'settled'),
                             (SELECT string_agg((d ->> 'letter') || ' ' || (d ->> 'amount'), ' ' ORDER BY k) FROM jsonb_array_elements(i -> 'dots') WITH ORDINALITY y(d, k))), ', ' ORDER BY m)
                      FROM jsonb_array_elements(p -> 'invoices') WITH ORDINALITY z(i, m)), ' | ' ORDER BY n)
            FROM jsonb_array_elements(s -> 'parties') WITH ORDINALITY x(p, n));

-- Money received from a customer, or given to a supplier, posted by hand and matched to nothing.
CREATE FUNCTION t.loose(who text, amount numeric, on_date date DEFAULT '2025-06-20') RETURNS bigint
  LANGUAGE sql
  RETURN t.hand('BQ', on_date, CASE (SELECT kind FROM core.party WHERE name = who)
    WHEN 'supplier' THEN jsonb_build_array(jsonb_build_array('4411', amount, 0, NULL, who), jsonb_build_array('5141', 0, amount, NULL, NULL))
    ELSE jsonb_build_array(jsonb_build_array('5141', amount, 0, NULL, NULL), jsonb_build_array('3421', 0, amount, NULL, who)) END);

CREATE FUNCTION test."F4-63 the screen holds what was open at some time in the month"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  may_paid  uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-04-10", "due_date": "2025-05-10"}');
  june_paid uuid := t.sale('Souk', jsonb_build_array(t.sitem(200)), '{"invoice_date": "2025-05-05", "due_date": "2025-06-04"}');
  part      uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)), '{"due_date": "2025-06-24"}');
  noted     uuid := t.sale('Amine', jsonb_build_array(t.sitem(500)), '{"due_date": "2025-06-29"}');
  gone      uuid := t.sale('Amine', jsonb_build_array(t.sitem(300)));
  c         uuid;
BEGIN
  RETURN NEXT is((t.screen()) - 'aged' - 'parties', '{"as_of": "2025-06-29", "side": "customers", "from": "2025-04-15", "to": "2025-08-31", "invoiced": "0.00",
    "settled": "0.00", "even": true, "count": 2, "next": null, "waiting": null}'::jsonb, 'drafts only: no sum');
  RETURN NEXT is(jsonb_path_query_array(t.screen(), '$.parties[*].invoices[*]'), '[]'::jsonb, 'and no invoice');
  PERFORM t.post(x) FROM unnest(ARRAY[may_paid, june_paid, part, noted, gone]) x;
  PERFORM t.pay('Souk', ARRAY[may_paid], NULL, '2025-05-31');
  PERFORM t.pay('Souk', ARRAY[june_paid], NULL, '2025-06-01');
  PERFORM t.pay('Souk', ARRAY[part], 500, '2025-06-20', ARRAY[500]);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', noted, '{"items": [{"line_no": 1, "unit_price": 100}]}'))::uuid;
  PERFORM t.post(c);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', gone, '{}'))::uuid;
  PERFORM t.post(c);
  s := t.screen();
  RETURN NEXT is(t.lanes(s), 'Souk 1440.00-740.00 late 5: 240.00-240.00 B 240.00, 1200.00-500.00 C 500.00 | Amine 480.00-0.00: 480.00-0.00',
    'paid in May: out, its letter kept; paid on 01/06: in; a credit note lowers the total and is no payment; credited in full: out');
  RETURN NEXT is(s ->> 'invoiced' || ' ' || (s ->> 'settled') || ' ' || (s ->> 'even'), '1920.00 740.00 false', 'the header');
  RETURN NEXT is(s #>> '{parties,1,invoices,0,credited}', '120.00', 'the credited part apart');
  RETURN NEXT is(s #>> '{parties,1,late}', NULL, 'due today: not late');
  RETURN NEXT is(s #>> '{parties,0,invoices,1,number}', t.v(part, 'number'), 'its sale number');
  RETURN NEXT is((SELECT jsonb_agg(i ->> 'open' ORDER BY i ->> 'id') FROM jsonb_path_query(s, '$.parties[*].invoices[*]') i),
                 (SELECT jsonb_agg(t.v(x, 'open_amount') ORDER BY x::text) FROM unnest(ARRAY[june_paid, part, noted]) x), 'open as on each invoice');
  PERFORM t.pay('Souk', ARRAY[part], NULL, '2025-06-21');
  PERFORM t.pay('Amine', ARRAY[noted], NULL, '2025-06-21');
  RETURN NEXT is((t.screen()) ->> 'even', 'true', 'all paid: even');
END $$;

CREATE FUNCTION test."F4-64 a payment keeps its letter, on every invoice it settles"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-06-01"}');
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(200)), '{"invoice_date": "2025-06-02"}');
  c uuid := t.sale('Amine', jsonb_build_array(t.sitem(300)));
  e bigint;
BEGIN
  RETURN NEXT is((SELECT string_agg(inv.letter(n), ' ' ORDER BY n) FROM unnest(ARRAY[1, 2, 26, 27, 52, 53, 702, 703]) n), 'A B Z AA AZ BA ZZ AAA', 'letters');
  PERFORM t.post(x) FROM unnest(ARRAY[a, b, c]) x;
  e := t.loose('Souk', 40, '2025-06-03');
  PERFORM t.pay('Souk', ARRAY[a], 20, '2025-06-22', ARRAY[20]);
  PERFORM t.pay('Souk', ARRAY[a, b], 200, '2025-06-21', ARRAY[100, 100]);
  PERFORM t.pay('Amine', ARRAY[c], 60, '2025-06-23', ARRAY[60]);
  RETURN NEXT is(t.lanes(t.screen()), 'Amine 360.00-60.00: 360.00-60.00 A 60.00 | Souk 360.00-220.00: 120.00-120.00 B 100.00 A 20.00, 240.00-100.00 B 100.00',
    'one letter for one payment, each customer from A, in the order of their days');
  PERFORM t.must('aya', format('SELECT inv.unmatch(%s, %L)', (SELECT min(id) FROM inv.allocation), 'Wrong invoice'));
  RETURN NEXT is(t.lanes(t.screen()), 'Amine 360.00-60.00: 360.00-60.00 A 60.00 | Souk 360.00-200.00: 120.00-100.00 B 100.00, 240.00-100.00 B 100.00',
    'A unmatched: B stays B');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 40)', t.line_of((SELECT id FROM core.entry WHERE draft_id = t.draft_of(b)), '3421'), t.line_of(e, '3421')));
  RETURN NEXT is(t.lanes(t.screen()), 'Amine 360.00-60.00: 360.00-60.00 A 60.00 | Souk 360.00-240.00: 120.00-100.00 B 100.00, 240.00-140.00 C 40.00 B 100.00',
    'an older payment matched last takes the next letter');
END $$;

CREATE FUNCTION test."F4-65 a payment that waits is offered with the invoice of its amount"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"due_date": "2025-07-20"}');
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"due_date": "2025-07-10"}');
  o uuid := t.sale('Amine', jsonb_build_array(t.sitem(250)));
  p uuid := t.buy('Atlas', 'F-65', jsonb_build_array(t.pitem(400)));
  e bigint;
  f bigint;
  d uuid;
  w jsonb;
BEGIN
  PERFORM t.post(x) FROM unnest(ARRAY[a, b, o, p]) x;
  PERFORM t.loose('Souk', 300);
  RETURN NEXT is((t.screen()) -> 'waiting', 'null'::jsonb, '300,00 of Souk is Amine''s amount, not his');
  f := t.loose('Souk', 120, '2025-06-21');
  e := t.loose('Souk', 120, '2025-06-19');
  w := (t.screen()) -> 'waiting';
  RETURN NEXT is(w - 'label' - 'ref' - 'number', jsonb_build_object('party_id', t.party('Souk'), 'party', 'Souk', 'entry_id', e, 'date', '2025-06-19', 'invoice_id', b,
    'due', '2025-07-10', 'amount', '120.00', 'debit_line_id', t.line_of((SELECT id FROM core.entry WHERE draft_id = t.draft_of(b)), '3421'),
    'credit_line_id', t.line_of(e, '3421'), 'credit', false, 'letter', 'A'), 'the oldest payment, the invoice due first');
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  RETURN NEXT is((t.screen()) #>> '{waiting,entry_id}', f::text, 'its reversal asked for: the next one');
  PERFORM t.must('ilyas', t.approve(d)) FROM (SELECT t.run('aya', format('SELECT core.draft_submit(%L)', d))) x;
  w := (t.screen()) -> 'waiting';
  RETURN NEXT is(w ->> 'entry_id', f::text, 'reversed: neither it nor its reversal');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, %s)', w ->> 'debit_line_id', w ->> 'credit_line_id', w ->> 'amount'));
  RETURN NEXT is(t.lanes(t.screen()), 'Amine 300.00-0.00: 300.00-0.00 | Souk 240.00-120.00: 120.00-0.00, 120.00-120.00 ' || (w ->> 'letter') || ' 120.00', 'matched, with the letter told');
  RETURN NEXT is((t.screen()) -> 'waiting', 'null'::jsonb, 'used up: no more');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 60)', t.line_of((SELECT id FROM core.entry WHERE draft_id = t.draft_of(a)), '3421'),
    (SELECT id FROM core.entry_line WHERE party_id = t.party('Souk') AND credit = 300)));
  f := t.loose('Souk', 60, '2025-06-22');
  RETURN NEXT is((t.screen()) #>> '{waiting,letter}', 'C', 'the letter after those given');
  o := t.sale('Souk', jsonb_build_array(t.sitem(200)));
  PERFORM t.post(o);
  w := (t.screen()) -> 'waiting';
  RETURN NEXT is((w ->> 'amount') || ' ' || (w ->> 'letter'), '240.00 B', 'the rest of a payment used in part, with the letter it has');
  -- a supplier's
  RETURN NEXT is((t.screen('aya', 'suppliers')) -> 'waiting', 'null'::jsonb, 'nothing given to Atlas');
  e := t.loose('Atlas', 480);
  w := (t.screen('aya', 'suppliers')) -> 'waiting';
  RETURN NEXT is(w ->> 'number' || ' ' || (w ->> 'debit_line_id'), 'F-65 ' || t.line_of(e, '4411'), 'the payment on the debit side');
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', (SELECT id FROM core.entry WHERE draft_id = t.draft_of(p))))::uuid;
  RETURN NEXT is((t.screen('aya', 'suppliers')) -> 'waiting', 'null'::jsonb, 'the invoice''s reversal asked for: not offered');
END $$;

CREATE FUNCTION test."F4-66 fifty parties a page, the most late first"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid;
  s  jsonb;
  s2 jsonb;
BEGIN
  INSERT INTO core.party (kind, name, is_professional) SELECT 'customer', 'P' || lpad(k::text, 2, '0'), false FROM generate_series(1, 52) k;
  FOR n IN 1..52 LOOP
    i := t.sale('P' || lpad(n::text, 2, '0'), jsonb_build_array(t.sitem(100, 'EXO')), jsonb_build_object('invoice_date', '2025-04-20',
      'due_date', CASE n WHEN 52 THEN '2025-04-29' WHEN 51 THEN '2025-05-29' WHEN 50 THEN '2025-05-30' ELSE '2025-06-29' END));
    PERFORM t.post(i);
  END LOOP;
  PERFORM t.loose('P03', 30);
  PERFORM t.loose('P04', 12);
  s := t.screen();
  RETURN NEXT is(jsonb_array_length(s -> 'parties') || ' ' || (s ->> 'count') || ' ' || (s ->> 'invoiced'), '50 52 5200.00', 'fifty of 52, the sums of all');
  RETURN NEXT is((SELECT string_agg(p ->> 'name', ' ' ORDER BY k) FROM jsonb_array_elements(s -> 'parties') WITH ORDINALITY x(p, k) WHERE k < 6), 'P52 P51 P50 P01 P02', 'most late first, then by name');
  s2 := t.screen('aya', 'customers', (s ->> 'next')::uuid);
  RETURN NEXT is((SELECT string_agg(p ->> 'name', ' ' ORDER BY k) FROM jsonb_array_elements(s2 -> 'parties') WITH ORDINALITY x(p, k)), 'P48 P49', 'the next page');
  RETURN NEXT is(s2 -> 'next', 'null'::jsonb, 'and the last');
  RETURN NEXT is(s2 - 'parties' - 'next', s - 'parties' - 'next', 'the rest is the same on each page');
  RETURN NEXT is(s -> 'aged', '{"open": "5200.00", "not_due": "4900.00", "d1_30": "100.00", "d31_60": "100.00", "over_60": "100.00", "unapplied": "42.00"}'::jsonb,
    'aged: 30 days, 31 and 61, what is not applied apart');
END $$;

CREATE FUNCTION test."F4-67 a supplier's side, and who reads the screen"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.buy('Atlas', 'F-81', jsonb_build_array(t.pitem(100)), '{"due_date": "2025-06-20"}');
  b uuid := t.buy('Atlas', 'F-82', jsonb_build_array(t.pitem(200)));
  s uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)), '{"due_date": "2025-06-20"}');
  r t.result;
BEGIN
  PERFORM t.post(x) FROM unnest(ARRAY[a, b, s]) x;
  PERFORM t.reversed((SELECT id FROM core.entry WHERE draft_id = t.draft_of(b)));
  PERFORM t.pay('Atlas', ARRAY[a], 50, '2025-06-21', ARRAY[50]);
  RETURN NEXT is(t.lanes(t.screen('aya', 'suppliers')), 'Atlas 120.00-50.00 late 9: 120.00-50.00 A 50.00', 'the reversed purchase is out');
  RETURN NEXT is((t.screen('aya', 'suppliers')) #>> '{parties,0,invoices,0,number}', 'F-81', 'the supplier''s number');
  RETURN NEXT is((t.screen()) #>> '{parties,0,reminded}', 'false', 'not reminded');
  PERFORM t.must('ilyas', format('SELECT inv.remind(%L)', t.party('Souk')));
  RETURN NEXT is((t.screen()) #>> '{parties,0,reminded}', 'true', 'reminded today');
  UPDATE core.company SET demo_today = '2025-06-30';
  RETURN NEXT is((t.screen()) #>> '{parties,0,reminded}', 'false', 'yesterday''s is over');
  RETURN NEXT is(t.screen('ilyas'), t.screen('aya'), 'the finance manager reads the same');
  RETURN NEXT is(t.screen('omar'), t.screen('aya'), 'the auditor too');
  RETURN NEXT is((t.run('admin', 'SELECT inv.screen()')).code, '42501', 'not the system administrator');
  RETURN NEXT is((t.run('aya', 'SELECT inv.screen(''all'')')).code, '22023', 'no such side');
  RETURN NEXT is((t.run('aya', 'SELECT inv.screen(NULL)')).code, '22023', 'no side');
  RETURN NEXT is((t.run('aya', format('SELECT inv.screen(after => %L)', t.uid('aya')))).code, 'P0002', 'no such party');
  RETURN NEXT is((t.run('aya', 'SELECT inv.letter(1)')).code, '42501', 'the letters are its own');
END $$;

CREATE FUNCTION test."F4-71 drafts stand beside the invoices, never in the sums"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"invoice_date": "2025-06-03"}');
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(200)), '{"invoice_date": "2025-06-02"}');
  c uuid := t.sale('Souk', jsonb_build_array(t.sitem(300)), '{"invoice_date": "2025-06-04"}');
  g uuid := t.sale('Souk', jsonb_build_array(t.sitem(400)));
  o uuid := t.sale('Amine', jsonb_build_array(t.sitem(50)), '{"invoice_date": "2025-01-05"}');
  f uuid := t.buy('Atlas', 'F-91', jsonb_build_array(t.pitem(70)));
  k uuid;
  d uuid;
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', t.draft_of(b)));
  d := t.draft_of(c);
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, %L)', d, (SELECT version FROM core.draft_entry WHERE id = d), 'The price is another one'));
  PERFORM t.post(g);
  k := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', g, '{"items": [{"line_no": 1, "unit_price": 100}]}'))::uuid;
  s := t.screen();
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', p ->> 'name', (p ->> 'invoiced'), (SELECT string_agg((x ->> 'total') || ' ' || (x ->> 'status'), ', ' ORDER BY n)
                    FROM jsonb_array_elements(p -> 'drafts') WITH ORDINALITY y(x, n))), ' | ' ORDER BY m) FROM jsonb_array_elements(s -> 'parties') WITH ORDINALITY z(p, m)),
    'Amine 0.00 60.00 draft | Souk 480.00 240.00 submitted, 120.00 draft, 360.00 rejected', 'by their date, a customer with a draft alone too; no credit note');
  RETURN NEXT is(s ->> 'invoiced' || ' ' || (s ->> 'count') || ' ' || (s #>> '{aged,open}'), '480.00 2 480.00', 'the sums are those of what is posted');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', t.draft_of(o)));
  RETURN NEXT is((SELECT jsonb_agg(x -> 'name') FROM jsonb_array_elements(t.screen() -> 'parties') x), '["Souk"]'::jsonb, 'discarded: gone');
  RETURN NEXT is((t.screen('aya', 'suppliers')) #>> '{parties,0,drafts,0,piece_ref}', 'F-91', 'a purchase, on its side');
END $$;

CREATE FUNCTION test."F4-72 what an invoice books is told before it is written"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  j jsonb := t.sale_json('Souk', jsonb_build_array(t.sitem(450, 'T20', 12), t.sitem(300, 'T10', 4, '7121') || '{"discount_pct": 10}'), '{"invoice_date": "2025-06-20"}');
  k jsonb;
  n bigint := (SELECT count(*) FROM core.draft_entry);
  i uuid;
BEGIN
  k := t.must('aya', format('SELECT inv.invoice_check(%L)', j))::jsonb;
  RETURN NEXT is(k - 'lines', '{"date": "2025-06-20", "due": "2025-08-19", "days": 60, "terms": 60, "posting_date": "2025-06-20", "items": ["5400.00", "1080.00"], "ht": "6480.00",
    "taxes": [{"code": "T10", "label": "TVA 10 %", "amount": "108.00"}, {"code": "T20", "label": "TVA 20 %", "amount": "1080.00"}], "ttc": "7668.00", "problems": []}'::jsonb, 'its dates and its sums');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry), n, 'nothing is written');
  i := t.must('aya', format('SELECT inv.invoice_create(%L)', j))::uuid;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'account_no', x ->> 'tax_code', CASE WHEN (x ->> 'debit')::numeric > 0 THEN 'D ' || (x ->> 'debit') ELSE 'C ' || (x ->> 'credit') END), ' | ' ORDER BY m)
                    FROM jsonb_array_elements(k -> 'lines') WITH ORDINALITY y(x, m)), t.lines(t.draft_of(i)), 'then its draft has the same lines');
  RETURN NEXT is((t.must('aya', format('SELECT inv.invoice_check(%L, %L)', j || '{"items": [{"description": "x", "quantity": 1, "unit_price": 10, "tva_code": "T20", "account_no": "7111"}]}', i))::jsonb) ->> 'ttc', '12.00', 'of a draft too');
  PERFORM t.post(i);
  RETURN NEXT is((t.must('aya', format('SELECT inv.invoice_check(%L)', j || '{"invoice_date": "2025-06-19"}'))::jsonb) #>> '{problems,0,message}',
    'Dated before the last numbered invoice (20/06/2025)', 'dated before the last one: said');
  UPDATE core.party SET ice = NULL, is_professional = false WHERE name = 'Souk';
  RETURN NEXT is((t.must('aya', format('SELECT inv.invoice_check(%L)', j))::jsonb) -> 'problems', '[]'::jsonb, 'an individual needs no ICE');
  UPDATE core.company SET rc_number = NULL;
  RETURN NEXT is((t.must('aya', format('SELECT inv.invoice_check(%L)', j))::jsonb) -> 'problems',
    '[{"severity": "block", "code": "SYNC-INV-06", "message": "Company profile is missing RC"}]'::jsonb, 'what would stop it is said before');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_check(%L)', j || '{"due_date": "2025-06-01"}'))).code, 'SYNC-INV-16', 'a due date before it');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_check(%L)', j || '{"kind": "purchase"}'))).code, '22023', 'a sale only');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_check(%L, %L)', j, t.buy('Atlas', 'F-92', jsonb_build_array(t.pitem(70)))))).code, '22023', 'nor a purchase by its id');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_check(%L, %L)', j, t.uid('aya')))).code, 'P0002', 'no such invoice');
  RETURN NEXT is((t.run('ilyas', format('SELECT inv.invoice_check(%L)', j))).code, '42501', 'the accountant''s');
END $$;

CREATE FUNCTION test."F4-73 the customers an invoice chooses from, with what each owes"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  f jsonb;
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"due_date": "2025-06-20"}');
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(200)), '{"due_date": "2025-06-10"}');
  c uuid := t.sale('Souk', jsonb_build_array(t.sitem(300)), '{"due_date": "2025-06-29"}');
  d uuid := t.sale('Souk', jsonb_build_array(t.sitem(400)), '{"due_date": "2025-06-15"}');
BEGIN
  PERFORM t.post(x) FROM unnest(ARRAY[a, b, c]) x;
  PERFORM t.pay('Souk', ARRAY[b], 200, '2025-06-21', ARRAY[200]);
  INSERT INTO core.party (kind, name, is_professional, active) VALUES ('customer', 'Gone', false, false);
  INSERT INTO core.party (kind, name, is_professional) VALUES ('both', 'Zed', false);
  f := t.must('aya', 'SELECT inv.invoice_form()')::jsonb;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'name', x ->> 'late', x ->> 'late_days', x ->> 'not_due'), ' | ' ORDER BY n) FROM jsonb_array_elements(f -> 'customers') WITH ORDINALITY y(x, n)
                   WHERE x ->> 'name' IN ('Souk', 'Amine', 'Gone', 'Zed', 'Atlas')),
    'Amine 0.00 0.00 | Souk 160.00 19 360.00 | Zed 0.00 0.00', 'late since the oldest due; a draft owes nothing; no supplier, none inactive');
  RETURN NEXT is(f ->> 'account_no', '7111', 'sold under 7111');
  RETURN NEXT ok(NOT jsonb_path_exists(f, '$.accounts[*] ? (!(@.number starts with "71"))'), 'accounts under 71');
  RETURN NEXT is(f #>> '{company,ice}', '000000000000291', 'the company as it signs');
  RETURN NEXT is((t.run('ilyas', 'SELECT inv.invoice_form()')).code, '42501', 'the accountant''s');
END $$;

CREATE FUNCTION test."F4-74 one invoice opened: as written, as sent, as paid"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  o jsonb;
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(500, 'T20', 2.5) || '{"discount_pct": 20}'), '{"due_date": "2025-06-24", "notes": "Thanks"}');
  p uuid := t.buy('Atlas', 'F-93', jsonb_build_array(t.pitem(70)));
  d uuid := t.draft_of(i);
  c uuid;
BEGIN
  o := t.must('aya', format('SELECT inv.invoice_open(%L)', i))::jsonb;
  RETURN NEXT is(o -> 'draft' ->> 'status' || ' ' || (o -> 'draft' ->> 'mine') || ' ' || (o ->> 'ttc') || ' ' || coalesce(o ->> 'number', 'no number') || coalesce(o ->> 'open', ' none open') || ' ' || (o ->> 'notes'),
    'draft true 1200.00 no number none open Thanks', 'a draft of hers');
  RETURN NEXT is(o #>> '{items,0,quantity}' || ' ' || (o #>> '{items,0,discount_pct}') || ' ' || (o #>> '{items,0,ht}'), '2.5 20 1000.00', 'its lines as typed');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, %L)', d, (SELECT version FROM core.draft_entry WHERE id = d), 'The price is another one'));
  o := t.must('aya', format('SELECT inv.invoice_open(%L)', i))::jsonb;
  RETURN NEXT is(o #>> '{draft,reason}' || ' ' || ((o #>> '{draft,by}') = (SELECT full_name FROM core.app_user WHERE id = t.uid('ilyas'))), 'The price is another one true', 'sent back: why and by whom');
  PERFORM t.post(i);
  PERFORM t.pay('Souk', ARRAY[i], 300, '2025-06-21', ARRAY[300]);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "quantity": 0.25}]}'))::uuid;
  PERFORM t.post(c);
  UPDATE core.party SET address = '9 Elsewhere', name = 'Souk Two' WHERE name = 'Souk';
  o := t.must('omar', format('SELECT inv.invoice_open(%L)', i))::jsonb;
  RETURN NEXT is(o ->> 'total' || ' ' || (o ->> 'settled') || ' ' || (o ->> 'open') || ' ' || (o ->> 'late') || ' ' || (o ->> 'number'), '1080.00 300.00 780.00 5 ' || t.v(i, 'number'), 'what is left, as F4.72');
  RETURN NEXT is((SELECT string_agg(coalesce(x ->> 'letter', 'credit note') || ' ' || (x ->> 'amount'), ', ' ORDER BY x ->> 'letter' NULLS LAST) FROM jsonb_array_elements(o -> 'settled_by') x), 'A 300.00, credit note 120.00', 'by what');
  RETURN NEXT is(o #>> '{party,name}' || ', ' || (o #>> '{party,address}'), 'Souk, 2 Bd Zerktouni', 'the customer as printed on it');
  RETURN NEXT is(o #> '{draft,reason}', 'null'::jsonb, 'no reason left');
  o := t.must('ilyas', format('SELECT inv.invoice_open(%L)', p))::jsonb;
  RETURN NEXT is(o ->> 'number' || ' ' || (o ->> 'ttc') || ' ' || (o #>> '{draft,mine}'), 'F-93 84.00 false', 'a purchase');
  RETURN NEXT is((t.run('aya', format('SELECT inv.invoice_open(%L)', c))).code, 'P0002', 'not a credit note');
  RETURN NEXT is((t.run('admin', format('SELECT inv.invoice_open(%L)', i))).code, '42501', 'not the system administrator');
END $$;

-- What inv.payment_check says of a payment typed from invoice `i`: each invoice's number, what it is paid and what is left of it; then its sums.
CREATE FUNCTION t.pay_check(i uuid, more jsonb DEFAULT '{}') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT inv.payment_check(%L)', '{"method": "transfer", "reference": "VIR-9", "date": "2025-06-20"}'::jsonb || jsonb_build_object('invoice_id', i) || more))::jsonb;

CREATE FUNCTION t.paid_rows(c jsonb) RETURNS text
  LANGUAGE sql
  RETURN (SELECT string_agg((r ->> 'pays') || '/' || (r ->> 'left'), ' ' ORDER BY n) FROM jsonb_array_elements(c -> 'invoices') WITH ORDINALITY x(r, n))
         || ' = ' || (c ->> 'placed') || ' of ' || (c ->> 'amount') || ', over ' || (c ->> 'over') || ', left ' || (c ->> 'left');

CREATE FUNCTION test."F4-78 a payment typed: the money goes down the invoices"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)), '{"due_date": "2025-06-20"}');
  b uuid := t.sale('Souk', jsonb_build_array(t.sitem(200)), '{"due_date": "2025-06-25"}');
  c uuid := t.sale('Souk', jsonb_build_array(t.sitem(300)), '{"due_date": "2025-07-20"}');
  z uuid := t.sale('Amine', jsonb_build_array(t.sitem(900)));
  k jsonb;
  n bigint;
  d uuid;
  r t.result;
BEGIN
  PERFORM t.post(x) FROM unnest(ARRAY[a, b, c, z]) x;
  n := (SELECT count(*) FROM core.draft_entry);
  k := t.pay_check(b);
  RETURN NEXT is(t.paid_rows(k), '0.00/120.00 240.00/0.00 0.00/360.00 = 240.00 of 240.00, over 0.00, left 480.00', 'no amount: the invoice it was opened on, in full; the oldest due shown first');
  RETURN NEXT is(t.paid_rows(t.pay_check(b, '{"amount": 100}')), '0.00/120.00 100.00/140.00 0.00/360.00 = 100.00 of 100.00, over 0.00, left 620.00', 'a part goes to it, not to an older one');
  RETURN NEXT is(t.paid_rows(t.pay_check(b, '{"amount": 500}')), '120.00/0.00 240.00/0.00 140.00/220.00 = 500.00 of 500.00, over 0.00, left 220.00', 'the rest to the oldest due');
  RETURN NEXT is(t.paid_rows(t.pay_check(b, '{"amount": 800}')), '120.00/0.00 240.00/0.00 360.00/0.00 = 720.00 of 800.00, over 80.00, left 0.00', 'more than all of them: over');
  RETURN NEXT is(t.paid_rows(t.pay_check(b, jsonb_build_object('amount', 500, 'lines', jsonb_build_array(jsonb_build_object('invoice_id', a, 'pay', false), jsonb_build_object('invoice_id', c, 'pay', true, 'amount', 50))))),
    '0.00/120.00 240.00/0.00 50.00/310.00 = 290.00 of 500.00, over 210.00, left 430.00', 'one left out, one by hand');
  RETURN NEXT is(t.paid_rows(t.pay_check(b, jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('invoice_id', c, 'pay', true))))),
    '0.00/120.00 240.00/0.00 360.00/0.00 = 600.00 of 600.00, over 0.00, left 120.00', 'one more picked, no amount: both in full');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry), n, 'nothing is written');

  k := t.pay_check(b, '{"amount": 500}');
  r := t.pay_draft('Souk', ARRAY[a, b, c], 'transfer', 'VIR-9', '2025-06-20', 500, NULL, ARRAY[120, 240, 140]);
  d := btrim(r.value, '"')::uuid;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'account_no', CASE WHEN (x ->> 'debit')::numeric > 0 THEN 'D ' || (x ->> 'debit') ELSE 'C ' || (x ->> 'credit') END), ' | ' ORDER BY m)
                    FROM jsonb_array_elements(k -> 'lines') WITH ORDINALITY y(x, m)), t.lines(d), 'its draft then has the same lines');
  RETURN NEXT is((SELECT string_agg(x ->> 'waits', ' ' ORDER BY m) FROM jsonb_array_elements(t.pay_check(b) -> 'invoices') WITH ORDINALITY y(x, m)), '120.00 240.00 140.00', 'what a draft pays already is said');
  RETURN NEXT is(t.paid_rows(t.pay_check(b, '{"amount": 500}')), '0.00/120.00 0.00/240.00 220.00/140.00 = 220.00 of 500.00, over 280.00, left 500.00', 'and is not paid again unless typed');
  PERFORM t.post_draft(d);
  RETURN NEXT is(t.v(a, 'status') || ' ' || t.v(b, 'status') || ' ' || t.v(c, 'open_amount'), 'paid paid 220.00', 'validated: as told');
  RETURN NEXT is(jsonb_array_length(t.pay_check(c) -> 'invoices'), 1, 'a paid one is not proposed');
END $$;

CREATE FUNCTION test."F4-79 a payment typed: what stops it, what it warns of"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  p uuid := t.buy('Atlas', 'F-95', jsonb_build_array(t.pitem(6000)));
  g jsonb := jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('invoice_id', a, 'amount', 130)));
  f jsonb;
  codes text := $q$ SELECT string_agg(coalesce(x ->> 'code', x ->> 'severity'), ' ' ORDER BY n) FROM jsonb_array_elements($1 -> 'problems') WITH ORDINALITY y(x, n) $q$;
  s text;
BEGIN
  PERFORM t.post(x) FROM unnest(ARRAY[a, p]) x;
  EXECUTE codes INTO s USING t.pay_check(a, g);
  RETURN NEXT is(s, 'SYNC-INV-09', 'more than what is left of it');
  RETURN NEXT is((t.pay_check(a, g)) #>> '{problems,0,message}', t.v(a, 'number') || ': amount is more than what remains to match (120,00)', 'which one, and what is left');
  EXECUTE codes INTO s USING t.pay_check(a, jsonb_build_object('amount', 50, 'lines', jsonb_build_array(jsonb_build_object('invoice_id', a, 'amount', 60))));
  RETURN NEXT is(s, 'SYNC-INV-19', 'more on the invoices than was received');
  EXECUTE codes INTO s USING t.pay_check(a, '{"reference": " "}');
  RETURN NEXT is(s, 'SYNC-INV-13', 'no proof');
  EXECUTE codes INTO s USING t.pay_check(a, '{"journal": "CAI"}');
  RETURN NEXT is(s, 'SYNC-INV-14', 'a transfer in the cash');
  EXECUTE codes INTO s USING t.pay_check(a, '{"date": "2025-06-30"}');
  RETURN NEXT is(s, 'SYNC-ECR-08', 'tomorrow');
  EXECUTE codes INTO s USING t.pay_check(a, '{"date": "2023-06-30"}');
  RETURN NEXT is(s, 'SYNC-ECR-07', 'a year not opened');
  UPDATE core.period SET status = 'closed' WHERE '2025-05-10' BETWEEN starts_on AND ends_on;
  EXECUTE codes INTO s USING t.pay_check(a, '{"date": "2025-05-10"}');
  RETURN NEXT is(s, 'SYNC-ECR-06', 'a closed month');
  RETURN NEXT ok((t.pay_check(p, '{"method": "cash", "reference": null}')) #>> '{problems,0,message}' LIKE 'Cash to Atlas reaches 7 200,00 this day%', 'cash above the limit: warned before it is made');
  RETURN NEXT is((t.pay_check(p, '{"method": "cash"}')) ->> 'journal', 'CAI', 'in the cash journal');
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'account_no', x ->> 'debit'), ' | ' ORDER BY n) FROM jsonb_array_elements(t.pay_check(p) -> 'lines') WITH ORDINALITY y(x, n)), '4411 7200.00 | 5141 0.00', 'a supplier: the other way round');
  PERFORM t.pay('Souk', ARRAY[a], 20, '2025-06-21', ARRAY[20]);
  EXECUTE codes INTO s USING t.pay_check(a, '{"reference": " vir-2025-06-21"}');
  RETURN NEXT is(s, 'warn', 'a reference this party already has');
  f := t.must('aya', format('SELECT inv.payment_form(%L)', a))::jsonb;
  RETURN NEXT is((f ->> 'letter') || ' ' || (SELECT string_agg(x ->> 'code', ' ' ORDER BY n) FROM jsonb_array_elements(f -> 'journals') WITH ORDINALITY y(x, n)), 'B BQ CAI', 'its letter, and the journals it can go to');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_check(%L)', jsonb_build_object('invoice_id', a, 'amount', 0)))).code, '22023', 'an amount of 0');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_check(%L)', jsonb_build_object('invoice_id', t.uid('aya'))))).code, 'P0002', 'no such invoice');
  RETURN NEXT is((t.run('ilyas', format('SELECT inv.payment_check(%L)', jsonb_build_object('invoice_id', a)))).code || (t.run('omar', format('SELECT inv.payment_form(%L)', a))).code, '4250142501', 'the accountant''s');
END $$;

CREATE FUNCTION test."F4-80 a credit note typed: what it books and leaves"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(450, 'T20', 12), t.sitem(300, 'T10', 4) || '{"discount_pct": 10}'));
  p uuid := t.buy('Atlas', 'F-96', jsonb_build_array(t.pitem(100)));
  j jsonb := '{"invoice_date": "2025-06-20", "items": [{"line_no": 1, "quantity": 3}, {"line_no": 2, "quantity": 4, "unit_price": 100}]}';
  k jsonb;
  c uuid;
  n bigint;
BEGIN
  PERFORM t.post(x) FROM unnest(ARRAY[i, p]) x;
  n := (SELECT count(*) FROM core.draft_entry);
  k := t.must('aya', format('SELECT inv.credit_check(%L, %L)', i, j))::jsonb;
  RETURN NEXT is(k - 'lines', '{"date": "2025-06-20", "posting_date": "2025-06-20", "items": [{"line_no": 1, "ht": "1350.00"}, {"line_no": 2, "ht": "360.00"}], "ht": "1710.00",
    "taxes": [{"code": "T10", "label": "TVA 10 %", "amount": "36.00"}, {"code": "T20", "label": "TVA 20 %", "amount": "270.00"}], "ttc": "2016.00",
    "open": "7668.00", "left": "5652.00", "over": "0.00", "problems": []}'::jsonb, 'its lines, its sums, what is left to pay');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry), n, 'nothing is written');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, j))::uuid;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'account_no', x ->> 'tax_code', CASE WHEN (x ->> 'debit')::numeric > 0 THEN 'D ' || (x ->> 'debit') ELSE 'C ' || (x ->> 'credit') END), ' | ' ORDER BY m)
                    FROM jsonb_array_elements(k -> 'lines') WITH ORDINALITY y(x, m)), t.lines(t.draft_of(c)), 'then its draft has the same lines');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', t.draft_of(c)));
  k := t.must('aya', format('SELECT inv.credit_check(%L, %L)', i, '{"items": [{"line_no": 1, "quantity": 10}]}'))::jsonb;
  RETURN NEXT is(k #>> '{problems,0,code}' || ' ' || jsonb_array_length(k -> 'problems'), 'SYNC-INV-17 1', 'more of a line than the one that waits leaves');
  k := t.must('aya', format('SELECT inv.credit_check(%L, %L, %L)', i, '{"items": [{"line_no": 1, "quantity": 10}]}', c))::jsonb;
  RETURN NEXT is(k -> 'problems', '[]'::jsonb, 'the one that waits, changed: its own does not count');
  PERFORM t.must('ilyas', t.approve(t.draft_of(c)));
  k := t.must('aya', format('SELECT inv.credit_check(%L, %L)', i, '{"invoice_date": "2025-06-19", "items": [{"line_no": 1, "quantity": 1}]}'))::jsonb;
  RETURN NEXT is(k #>> '{problems,0,message}', 'Dated before the last numbered credit note (20/06/2025)', 'dated before the last one: said');
  PERFORM t.pay('Souk', ARRAY[i], NULL, '2025-06-21');
  k := t.must('aya', format('SELECT inv.credit_check(%L, %L)', i, '{"items": [{"line_no": 1, "quantity": 1}]}'))::jsonb;
  RETURN NEXT is(k ->> 'open' || ' ' || (k ->> 'left') || ' ' || (k ->> 'over'), '0.00 0.00 540.00', 'on a paid invoice, all of it is over');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_check(%L, %L)', i, '{"items": [{"line_no": 1, "quantity": 13}]}'))).code, 'SYNC-INV-17', 'more than was sold');

  k := t.must('aya', format('SELECT inv.credit_check(%L, %L)', p, '{"invoice_date": "2025-06-20"}'))::jsonb;
  RETURN NEXT is(k ->> 'ttc' || ' ' || (k ->> 'left') || ' ' || (SELECT string_agg(concat_ws(' ', x ->> 'account_no', x ->> 'debit'), ' | ' ORDER BY n1) FROM jsonb_array_elements(k -> 'lines') WITH ORDINALITY y(x, n1)),
    '120.00 0.00 4411 120.00 | 6111 0.00 | 34552 0.00', 'a purchase in full, its number not typed yet');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_check(%L, ''{}'')', t.sale('Souk', jsonb_build_array(t.sitem(1)))))).code, 'SYNC-INV-15', 'not on a draft');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_check(%L, ''{}'', %L)', p, c))).code || ' ' || (t.run('aya', format('SELECT inv.credit_check(%L, ''{}'')', c))).code, 'P0002 P0002', 'another invoice''s credit note, or on one');
  RETURN NEXT is((t.run('ilyas', format('SELECT inv.credit_check(%L, ''{}'')', i))).code, '42501', 'the accountant''s');
END $$;

CREATE FUNCTION test."F4-81 what is left of each line, and a credit note taken up again"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(450, 'T20', 12), t.sitem(10, 'T20', 3), t.sitem(300, 'T20', 4) || '{"discount_pct": 10}'));
  c uuid;
  d uuid;
  f jsonb;
  g text := $q$ SELECT string_agg(concat_ws(' ', x ->> 'left', x ->> 'quantity', x ->> 'price'), ' | ' ORDER BY n) FROM jsonb_array_elements($1 -> 'lines') WITH ORDINALITY y(x, n) $q$;
  s text;
BEGIN
  PERFORM t.post(i);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"notes": "Broken", "items": [{"line_no": 1, "quantity": 3}, {"line_no": 2, "quantity": 3, "unit_price": 2.50}, {"line_no": 3}]}'))::uuid;
  d := t.draft_of(c);
  f := t.must('aya', format('SELECT inv.credit_form(%L)', i))::jsonb;
  EXECUTE g INTO s USING f;
  RETURN NEXT is(s, '5400.00 12 450.00 | 30.00 3 10.00 | 1080.00 4 300.00', 'a draft not submitted holds nothing back');
  RETURN NEXT is(f -> 'note', 'null'::jsonb, 'a new one');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  f := t.must('aya', format('SELECT inv.credit_form(%L)', i))::jsonb;
  EXECUTE g INTO s USING f;
  RETURN NEXT is(s, '4050.00 9 450.00 | 22.50 2.25 10.00 | 0.00', 'submitted: what it leaves of each, nothing of the last');
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, %L)', d, (SELECT version FROM core.draft_entry WHERE id = d), 'Four of them were broken'));
  f := t.must('aya', format('SELECT inv.credit_form(NULL, %L)', c))::jsonb;
  EXECUTE g INTO s USING f;
  RETURN NEXT is(s, '5400.00 12 450.00 | 30.00 3 10.00 | 1080.00 4 300.00', 'its own lines are not taken off');
  RETURN NEXT is(concat_ws(' ', f #>> '{note,notes}', f #>> '{note,items,1,unit_price}', f #>> '{note,draft,status}', f #>> '{note,draft,mine}', f #>> '{note,draft,reason}', f #>> '{invoice,number}'),
    'Broken 2.50 rejected true Four of them were broken ' || t.v(i, 'number'), 'the note as written, why it came back, and its invoice');
  RETURN NEXT is(t.must('aya', format('SELECT inv.invoice_update(%L, %s, %L)', c, f #>> '{note,draft,version}', '{"notes": "Broken", "items": [{"line_no": 1, "quantity": 4}]}'))::int > (f #>> '{note,draft,version}')::int, true, 'changed there');
  RETURN NEXT is(t.lines(d), '7111 T20 D 1800.00 | 4455 T20 D 360.00 | 3421 C 2160.00', 'and its entry with it');
  RETURN NEXT is(t.must('aya', format('SELECT inv.credit_form(NULL, %L)', i)), NULL, 'an invoice is no credit note');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_form(%L)', t.uid('aya')))).code || ' ' || (t.run('ilyas', format('SELECT inv.credit_form(%L)', i))).code, 'P0002 42501', 'no such invoice; the accountant''s');
END $$;

CREATE FUNCTION test."F4-82 what is on its way to an invoice shows on it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  o jsonb;
  r t.result;
  d uuid;
  c uuid;
  doc uuid;
  w text := $q$ SELECT string_agg(concat_ws(' ', x ->> 'kind', x ->> 'amount', x ->> 'status', x ->> 'mine'), ' | ' ORDER BY n) FROM jsonb_array_elements($1 -> 'waiting') WITH ORDINALITY y(x, n) $q$;
  s text;
BEGIN
  PERFORM t.post(i);
  doc := t.must('aya', t.upload('''%PDF-1.4 avis''::bytea', 'avis.pdf'))::uuid;
  d := t.must('aya', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-9'', date => ''2025-06-20'', document_id => %L)', t.party('Souk'), jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', 300)), doc))::uuid;
  RETURN NEXT is((SELECT document_id FROM core.draft_entry WHERE id = d), doc, 'a payment with its paper');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"invoice_date": "2025-06-21", "items": [{"line_no": 1, "unit_price": 100}]}'))::uuid;
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  o := t.must('aya', format('SELECT inv.invoice_open(%L)', i))::jsonb;
  EXECUTE w INTO s USING o;
  RETURN NEXT is(s, 'payment 300.00 submitted true | credit 120.00 draft true', 'both, by date');
  RETURN NEXT is(o #>> '{waiting,1,credit_id}' || ' ' || (o ->> 'open') || ' ' || (o ->> 'creditable'), c || ' 1200.00 true', 'in no sum; the credit note by its id');
  o := t.must('omar', format('SELECT inv.invoice_open(%L)', i))::jsonb;
  RETURN NEXT is(o #>> '{waiting,0,mine}', 'false', 'another reader''s');
  PERFORM t.must('ilyas', t.approve(d));
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', t.draft_of(c)));
  o := t.must('aya', format('SELECT inv.invoice_open(%L)', i))::jsonb;
  RETURN NEXT is(o -> 'waiting', '[]'::jsonb, 'validated or discarded: gone');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, ''{}'')', i))::uuid;
  PERFORM t.post(c);
  RETURN NEXT is((t.must('aya', format('SELECT inv.invoice_open(%L)', i))::jsonb) ->> 'creditable', 'false', 'credited in full: nothing left to credit');
END $$;

CREATE FUNCTION test."F4-86 an invoice whose reversal waits is neither paid nor credited"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.buy('Atlas', 'LV-1', jsonb_build_array(t.pitem(1000)));
  b uuid := t.buy('Atlas', 'LV-2', jsonb_build_array(t.pitem(500)));
  e bigint := t.post(a);
  back uuid;
  k jsonb;
  r t.result;
  pay text := 'SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-86'', date => ''2025-06-20'')';
  say text := 'SELECT inv.payment_check(%L)';
BEGIN
  PERFORM t.post(b);
  back := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  r := t.run('aya', format(pay, t.party('Atlas'), jsonb_build_array(jsonb_build_object('invoice_id', a))));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-INV-20 LV-1 can''t be paid: its reversal waits', 'no payment made');
  r := t.run('aya', format('SELECT inv.credit_note_create(%L, ''{"supplier_number": "AV-86"}'')', a));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-INV-15 This invoice can''t be credited: its reversal waits', 'no credit note made');
  RETURN NEXT is((t.run('aya', format('SELECT inv.credit_check(%L, ''{}'')', a))).code, 'SYNC-INV-15', 'said while it is typed');
  k := t.must('aya', format(say, jsonb_build_object('invoice_id', a, 'method', 'cash')))::jsonb;
  RETURN NEXT is(k #>> '{problems,0,code}', 'SYNC-INV-20', 'a payment opened on it is stopped');
  k := t.must('aya', format(say, jsonb_build_object('invoice_id', b, 'method', 'cash', 'amount', 1500)))::jsonb;
  RETURN NEXT is(concat_ws(' ', k ->> 'placed', k ->> 'over', jsonb_array_length(k -> 'invoices')), '600.00 900.00 1', 'it is left out of a payment of another');
  k := t.must('aya', format('SELECT inv.invoice_open(%L)', a))::jsonb;
  RETURN NEXT is((k ->> 'leaving') || ' ' || (k ->> 'creditable'), 'true false', 'its screen offers neither');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', back));
  k := t.must('aya', format('SELECT inv.invoice_open(%L)', a))::jsonb;
  RETURN NEXT is((k ->> 'leaving') || ' ' || (k ->> 'creditable'), 'false true', 'the reversal discarded: both again');
  RETURN NEXT is((t.run('aya', format(pay, t.party('Atlas'), jsonb_build_array(jsonb_build_object('invoice_id', a))))).code, NULL, 'and paid');
END $$;

CREATE FUNCTION test."F4-87 what a credit note leaves is offered as a credit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(1000)));
  b uuid;
  c uuid;
  w jsonb;
BEGIN
  PERFORM t.post(a);
  PERFORM t.pay('Souk', ARRAY[a]);
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, ''{"invoice_date": "2025-06-21", "items": [{"line_no": 1, "unit_price": 500}]}'')', a))::uuid;
  PERFORM t.post(c);
  b := t.sale('Souk', jsonb_build_array(t.sitem(500)), '{"invoice_date": "2025-06-22"}');
  PERFORM t.post(b);
  w := t.must('aya', 'SELECT inv.screen()')::jsonb -> 'waiting';
  RETURN NEXT is(concat_ws(' ', w ->> 'credit', w ->> 'amount', w ->> 'invoice_id'), 'true 600.00 ' || b, 'a credit');
  PERFORM t.must('aya', format('SELECT inv.allocate(%s, %s, 600)', w ->> 'debit_line_id', w ->> 'credit_line_id'));
  b := t.sale('Amine', jsonb_build_array(t.sitem(250)));
  PERFORM t.post(b);
  PERFORM t.hand('BQ', '2025-06-22', '[["5141", 300, 0], ["3421", 0, 300, null, "Amine"]]');
  w := t.must('aya', 'SELECT inv.screen()')::jsonb -> 'waiting';
  RETURN NEXT is(concat_ws(' ', w ->> 'credit', w ->> 'amount', w ->> 'invoice_id'), 'false 300.00 ' || b, 'money is a payment');
END $$;

CREATE FUNCTION test."F4-88 what an invoice's file prints, and its credit note's"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.sale('Souk', jsonb_build_array(t.sitem(100), t.sitem(50), t.sitem(200, 'T10'), t.sitem(30, 'EXO'), t.sitem(100, 'T14')));
  c uuid;
  f jsonb;
  say constant text := 'SELECT inv.invoice_file(%L)';
BEGIN
  RETURN NEXT is((t.run('aya', format(say, a))).code || ' ' || t.must('aya', format('SELECT inv.papers(%L)', a)), 'P0002 []', 'a draft has no file yet');
  PERFORM t.post(a);
  UPDATE core.party SET address = 'Moved' WHERE id = t.party('Souk');
  f := t.must('omar', format(say, a))::jsonb;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'code', x ->> 'rate', x ->> 'base', x ->> 'amount'), ' | ' ORDER BY x ->> 'code') FROM jsonb_array_elements(f -> 'taxes') x),
                 'EXO 0 30.00 0.00 | T10 10 200.00 20.00 | T14 18 100.00 18.00 | T20 20 150.00 30.00', 'each code: its rate, its base, its tax');
  RETURN NEXT is(concat_ws(' ', f ->> 'ht', f ->> 'tva', f ->> 'ttc', jsonb_array_length(f -> 'items'), f ->> 'reversed'), '480.00 68.00 548.00 5 false', 'and the totals');
  RETURN NEXT isnt(coalesce(f #>> '{customer,address}', ''), 'Moved', 'the customer as it was sent (F4.21)');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, ''{"invoice_date": "2025-06-25", "items": [{"line_no": 3, "unit_price": 40}]}'')', a))::uuid;
  RETURN NEXT is(json_array_length(t.must('aya', format('SELECT inv.papers(%L)', a))::json), 1, 'a credit note not stamped is no paper');
  PERFORM t.post(c);
  f := t.must('aya', format(say, c))::jsonb;
  RETURN NEXT is(concat_ws(' ', f ->> 'kind', f ->> 'ttc', f #>> '{credits,number}' = (SELECT ref FROM inv.invoice_number WHERE invoice_id = a), f #>> '{taxes,0,rate}'), 'sale_credit 44.00 t 10', 'the credit note names its invoice');
  RETURN NEXT is((SELECT string_agg(x ->> 'credit', ' ' ORDER BY o) FROM jsonb_array_elements(t.must('omar', format('SELECT inv.papers(%L)', a))::jsonb) WITH ORDINALITY y(x, o)), 'false true', 'both listed');
  RETURN NEXT is((t.run('admin', format(say, a))).code || ' ' || (t.run('admin', format('SELECT inv.papers(%L)', a))).code || ' ' || (t.run('admin', 'SELECT core.company_card()')).code, '42501 42501 42501', 'none of it for the administrator');
END $$;

-- A credit note of quantities by line, posted: its lines, or the code it was refused with.
CREATE FUNCTION t.credited(i uuid, items jsonb, more jsonb DEFAULT '{}') RETURNS text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result := t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, jsonb_build_object('invoice_date', '2025-06-12', 'items', items) || more));
BEGIN
  IF r.code IS NOT NULL THEN
    RETURN r.code || ' ' || r.message;
  END IF;
  PERFORM t.post(btrim(r.value, '"')::uuid);
  RETURN t.lines(t.draft_of(btrim(r.value, '"')::uuid));
END $$;

CREATE FUNCTION test."F4-89 an invoice credited in pieces is credited to the cent"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  one jsonb := '[{"line_no": 1, "quantity": "1"}]';
  i   uuid := t.sale('Souk', jsonb_build_array(t.sitem(33.33, 'T20', 3)));
  j   uuid := t.sale('Souk', jsonb_build_array(t.sitem(33.32, 'T20', 3)));
  k   uuid := t.sale('Souk', jsonb_build_array(t.sitem(0.03, 'T20', 10)));
  p   uuid := t.buy('Atlas', 'F-300', jsonb_build_array(t.pitem(33.33) || '{"quantity": 3}'));
  n   uuid := t.buy('Atlas', 'F-301', jsonb_build_array(t.pitem(33.33) || '{"quantity": 3}'), '{"deductible": false}');
  x   int;
  got text;
  r   t.result;
BEGIN
  PERFORM t.post(i), t.post(j), t.post(k), t.post(p), t.post(n);
  RETURN NEXT is(t.credited(i, one), '7111 T20 D 33.33 | 4455 T20 D 6.67 | 3421 C 40.00', 'the first as the rate gives it');
  RETURN NEXT is(t.credited(i, one), '7111 T20 D 33.33 | 4455 T20 D 6.66 | 3421 C 39.99', 'two together: 13,33 of tax');
  got := t.must('aya', format('SELECT inv.credit_check(%L, %L)', i, jsonb_build_object('invoice_date', '2025-06-12', 'items', one)));
  RETURN NEXT is(got::jsonb ->> 'ttc', '40.00', 'told before it is made');
  RETURN NEXT is(got::jsonb -> 'problems', '[]'::jsonb, 'with nothing to fix');
  RETURN NEXT is(t.credited(i, one), '7111 T20 D 33.33 | 4455 T20 D 6.67 | 3421 C 40.00', 'the last takes what is left: 119,99 in all');
  RETURN NEXT is(t.v(i, 'status') || ' ' || t.v(i, 'open_amount'), 'cancelled 0.00', 'credited in full');
  FOR x IN 1..3 LOOP PERFORM t.credited(j, one); END LOOP;
  RETURN NEXT is(t.v(j, 'status') || ' ' || t.v(j, 'open_amount'), 'cancelled 0.00', 'a tax that rounds down leaves no cent open');
  FOR x IN 1..10 LOOP got := t.credited(k, one); END LOOP;
  RETURN NEXT is(t.v(k, 'status') || ' ' || t.v(k, 'open_amount'), 'cancelled 0.00', 'ten notes of three cents: ' || got);
  FOR x IN 1..3 LOOP got := t.credited(p, one, jsonb_build_object('supplier_number', 'AV-' || x)); END LOOP;
  RETURN NEXT is(t.v(p, 'status') || ' ' || t.v(p, 'open_amount'), 'cancelled 0.00', 'a purchase: ' || got);
  FOR x IN 1..3 LOOP got := t.credited(n, one, jsonb_build_object('supplier_number', 'AX-' || x)); END LOOP;
  RETURN NEXT is(t.v(n, 'status') || ' ' || t.v(n, 'open_amount'), 'cancelled 0.00', 'one not deductible: ' || got);
  i := t.sale('Souk', jsonb_build_array(t.sitem(100)));
  PERFORM t.post(i);
  r := t.run('aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"tax_override": {"T20": 20.01}}'));
  RETURN NEXT is(r.message, 'Printed TVA applies to purchases only', 'the tax of a sale is never typed');
END $$;

CREATE FUNCTION test."F4-90 the first credit note of a purchase takes the tax its supplier printed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p uuid := t.buy('Atlas', 'F-310', jsonb_build_array(t.pitem(100), t.pitem(100)), '{"tax_override": {"T20": 40.02}}');
  q uuid := t.buy('Atlas', 'F-311', jsonb_build_array(t.pitem(100), t.pitem(100)), '{"tax_override": {"T20": 40.02}}');
  got text;
BEGIN
  PERFORM t.post(p), t.post(q);
  got := t.credited(p, '[{"line_no": 1}, {"line_no": 2}]', '{"supplier_number": "AV-310"}');
  RETURN NEXT is(t.v(p, 'status') || ' ' || t.v(p, 'open_amount'), 'cancelled 0.00', 'in one note: ' || got);
  got := t.credited(q, '[{"line_no": 1}]', '{"supplier_number": "AV-311"}');
  got := got || ' then ' || t.credited(q, '[{"line_no": 2}]', '{"supplier_number": "AV-312"}');
  RETURN NEXT is(t.v(q, 'status') || ' ' || t.v(q, 'open_amount'), 'cancelled 0.00', 'in two: ' || got);
END $$;

CREATE FUNCTION test."F4-91 a TVA not deducted shows between the two sums of a purchase"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  said text := $q$SELECT concat_ws(' | ', j ->> 'ht', (SELECT string_agg(x ->> 'label' || ' ' || (x ->> 'amount'), ' + ' ORDER BY o) FROM json_array_elements(j -> 'taxes') WITH ORDINALITY a(x, o)), j ->> 'ttc') FROM (SELECT %s AS j) s$q$;
  a uuid := t.buy('Atlas', 'F-320', jsonb_build_array(t.pitem(100)));
  n uuid := t.buy('Atlas', 'F-321', jsonb_build_array(t.pitem(1000)), '{"deductible": false}');
  z uuid := t.buy('Atlas', 'F-322', jsonb_build_array(t.pitem(100, 'EXO')));
BEGIN
  RETURN NEXT is(t.must('aya', format(said, format('inv.invoice_open(%L)', a))), '100.00 | TVA 20 % 20.00 | 120.00', 'one deducted, as before');
  RETURN NEXT is(t.must('aya', format(said, format('inv.invoice_open(%L)', n))), '1000.00 | TVA 20 %, not deducted 200.00 | 1200.00', 'one that is not, still a draft');
  PERFORM t.post(n);
  RETURN NEXT is(t.must('aya', format(said, format('inv.invoice_open(%L)', n))), '1000.00 | TVA 20 %, not deducted 200.00 | 1200.00', 'and validated');
  RETURN NEXT is(t.must('aya', format(said, format('inv.credit_check(%L, %L)', n, '{}'))), '1000.00 | TVA 20 %, not deducted 200.00 | 1200.00', 'its credit note too');
END $$;
