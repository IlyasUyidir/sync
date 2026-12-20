-- Invoice tests where two users act at the same moment (P4.1). They commit, so this file has its own data.

UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('customer', 'Souk', true, '000000000000388');

-- A posted sale of 1 000,00 to Souk (no TVA).
CREATE FUNCTION t.posted_sale() RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'sale', 'party_id', t.party('Souk'),
              'invoice_date', '2025-06-10', 'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1,
              'unit_price', 1000, 'tva_code', 'EXO', 'account_no', '7111')))))::uuid;
  d uuid := (SELECT draft_id FROM inv.invoice WHERE id = i);
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', t.approve(d));
  RETURN i;
END
$$;

-- A posted purchase of 120,00 from Atlas.
CREATE FUNCTION t.posted_purchase() RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'purchase', 'party_id', t.party('Atlas'),
              'supplier_number', 'R-120', 'invoice_date', '2025-06-10', 'items', jsonb_build_array(jsonb_build_object('description', 'Supplies',
              'quantity', 1, 'unit_price', 100, 'tva_code', 'T20', 'account_no', '6111')))))::uuid;
  d uuid := (SELECT draft_id FROM inv.invoice WHERE id = i);
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', t.approve(d));
  RETURN i;
END
$$;

-- 120,00 paid to Atlas from the bank, posted by hand; returns the entry.
CREATE FUNCTION t.paid_by_hand() RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('BQ', '2025-06-20', 'By hand', 'H-1') RETURNING id$q$);
BEGIN
  PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, debit, credit)
                                   VALUES (%1$L, 1, '4411', %2$L, 120, 0), (%1$L, 2, '5141', NULL, 0, 120)$q$, d, t.party('Atlas')));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d))::bigint;
END
$$;

CREATE FUNCTION test."F4-29 two credit notes submitted at once never credit more than the invoice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid;
  c1 uuid;
  c2 uuid;
  d1 uuid;
  d2 uuid;
  r  record;
BEGIN
  PERFORM t.connect('s');
  i := btrim((t.on('s', 'postgres', 'SELECT t.posted_sale()')).value, '"');
  c1 := btrim((t.on('s', 'aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 600}]}'))).value, '"');
  c2 := btrim((t.on('s', 'aya', format('SELECT inv.credit_note_create(%L, %L)', i, '{"items": [{"line_no": 1, "unit_price": 600}]}'))).value, '"');
  PERFORM t.disconnect('s');
  d1 := (SELECT draft_id FROM inv.invoice WHERE id = c1);
  d2 := (SELECT draft_id FROM inv.invoice WHERE id = c2);
  -- The second submit checks once the first has committed: a submitted credit note already holds its amount.
  r := t.race('aya', format('SELECT core.draft_submit(%L)', d1), 'aya', format('SELECT core.draft_submit(%L)', d2));
  RETURN NEXT ok(r.blocked, 'the second submit waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first submits');
  RETURN NEXT is((r.second).code || ' ' || (r.second).message, 'SYNC-ECR-15 Blocked by: Credit note exceeds what remains to credit (400,00) (SYNC-INV-03)',
                 'the second is refused');
  RETURN NEXT is((SELECT count(*) FROM inv.invoice n JOIN core.draft_entry d ON d.id = n.draft_id WHERE n.credits_invoice_id = i AND d.status = 'submitted'),
                 1::bigint, 'one credit note submitted');
END $$;

CREATE FUNCTION test."F4-30 two payments validated at once never match more than the invoice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid;
  p1 uuid;
  p2 uuid;
  r  record;
BEGIN
  PERFORM t.connect('s');
  i := btrim((t.on('s', 'postgres', 'SELECT t.posted_sale()')).value, '"');
  p1 := btrim((t.on('s', 'aya', format('SELECT inv.payment_draft(%L, %L, %L, %L)', t.party('Souk'),
                 jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', 700)), 'transfer', 'VIR-1'))).value, '"');
  -- In the cash journal: two journals keep the entry counters apart, so only the matching itself can make them wait.
  p2 := btrim((t.on('s', 'aya', format('SELECT inv.payment_draft(%L, %L, %L)', t.party('Souk'),
                 jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', 700)), 'cash'))).value, '"');
  PERFORM t.on('s', 'aya', format('SELECT core.draft_submit(%L)', p1));
  PERFORM t.on('s', 'aya', format('SELECT core.draft_submit(%L)', p2));
  PERFORM t.disconnect('s');
  r := t.race('ilyas', t.approve(p1), 'hicham', t.approve(p2));
  RETURN NEXT ok(r.blocked, 'the second validation waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first posts');
  RETURN NEXT is((r.second).code || ' ' || (r.second).message, 'SYNC-INV-09 Amount is more than what remains to match (300,00)', 'the second is refused');
  RETURN NEXT is(inv.matched(inv.party_line(i)), 700.00, 'matched: 700,00 only');
END $$;

CREATE FUNCTION test."F4-51 a sale is numbered only with the seller details it prints"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d1 uuid;
  d2 uuid;
  i2 uuid;
  r  t.result;
  w  boolean;
BEGIN
  PERFORM t.connect('s', 'a', 'b');
  FOR n IN 1..2 LOOP
    i2 := btrim((t.on('s', 'aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'sale', 'party_id', t.party('Souk'),
           'invoice_date', '2025-06-10', 'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1,
           'unit_price', 120, 'tva_code', 'EXO', 'account_no', '7111')))))).value, '"');
    d1 := d2;
    d2 := (SELECT draft_id FROM inv.invoice WHERE id = i2);
    PERFORM t.on('s', 'aya', format('SELECT core.draft_submit(%L)', d2));
  END LOOP;
  -- A validates a first sale and has not committed. B validates a second: its checks pass, then it waits for A.
  -- Meanwhile the company ICE is cleared and committed; then A commits and B goes on to the numbering.
  PERFORM dblink_exec('a', 'BEGIN');
  PERFORM t.on('a', 'ilyas', t.approve(d1));
  PERFORM dblink_send_query('b', t.call('hicham', t.approve(d2)));
  w := t.waits('b', 'hicham');
  -- (with no audit row, so it does not queue behind A's audit chain and commits now, while B waits)
  PERFORM t.on('s', 'postgres', $q$UPDATE core.company SET ice = NULL FROM set_config('sync.audited', 'on', false)$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT set_config('sync.audited', '', false)$q$);
  PERFORM dblink_exec('a', 'COMMIT');
  r := t.result_of('b');
  RETURN NEXT ok(w, 'the second validation waits for the first');
  RETURN NEXT is(r.code, 'SYNC-INV-06', 'the numbering refuses it');
  RETURN NEXT is((SELECT count(*) FROM inv.invoice_number WHERE invoice_id = i2), 0::bigint, 'no number, no snapshot without the ICE');
  PERFORM t.on('s', 'postgres', $q$UPDATE core.company SET ice = '000000000000291'$q$);
  PERFORM t.disconnect('s', 'a', 'b');
END $$;

CREATE FUNCTION test."F4-52 a reversal request and a match of its payment at once: the match waits and is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
  e bigint;
  r record;
BEGIN
  PERFORM t.connect('s');
  i := btrim((t.on('s', 'postgres', 'SELECT t.posted_purchase()')).value, '"');
  e := (t.on('s', 'postgres', 'SELECT t.paid_by_hand()')).value::bigint;
  PERFORM t.disconnect('s');
  r := t.race('aya', format('SELECT core.entry_reverse(%s)', e),
              'youssef', format('SELECT inv.allocate(%s, %s, 120)', (SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = '4411'),
                                (SELECT party_line_id FROM inv.v_invoice WHERE id = i)));
  RETURN NEXT ok(r.blocked, 'the match waits for the reversal request');
  RETURN NEXT is((r.first).code, NULL, 'the reversal is requested');
  RETURN NEXT is((r.second).code, 'SYNC-INV-20', 'the match then sees it');
  RETURN NEXT is((SELECT open_amount FROM inv.v_invoice WHERE id = i), 120.00, 'the invoice is still open');
END $$;

CREATE FUNCTION test."F4-60 a payment and a reminder of its customer at once: the reminder waits and finds it paid"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
  d uuid;
  p uuid;
  r record;
BEGIN
  PERFORM t.connect('s');
  i := btrim((t.on('s', 'aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'sale', 'party_id', t.party('Souk'),
         'invoice_date', '2025-06-10', 'due_date', '2025-06-20', 'items', jsonb_build_array(jsonb_build_object('description', 'Goods',
         'quantity', 1, 'unit_price', 1200, 'tva_code', 'EXO', 'account_no', '7111')))))).value, '"');
  d := (SELECT draft_id FROM inv.invoice WHERE id = i);
  PERFORM t.on('s', 'aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.on('s', 'ilyas', t.approve(d));
  p := btrim((t.on('s', 'aya', format('SELECT inv.payment_draft(%L, %L, %L, %L)', t.party('Souk'),
         jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', 1200)), 'transfer', 'VIR-60'))).value, '"');
  PERFORM t.on('s', 'aya', format('SELECT core.draft_submit(%L)', p));
  PERFORM t.disconnect('s');
  RETURN NEXT is(t.must('ilyas', format('SELECT status FROM inv.v_invoice WHERE id = %L', i)), 'overdue', 'the sale is overdue before the payment');
  -- The payment is validated and has not committed; the reminder starts: it must wait for it, then see the sale paid.
  r := t.race('ilyas', t.approve(p), 'aya', format('SELECT inv.remind(%L)', t.party('Souk')));
  RETURN NEXT ok(r.blocked, 'the reminder waits for the payment');
  RETURN NEXT is((r.first).code, NULL, 'the payment posts');
  RETURN NEXT is((r.second).code, 'SYNC-INV-23', 'the reminder finds nothing overdue');
  RETURN NEXT is((SELECT count(*) FROM inv.reminder WHERE party_id = t.party('Souk')), 0::bigint, 'no reminder recorded');
END $$;
