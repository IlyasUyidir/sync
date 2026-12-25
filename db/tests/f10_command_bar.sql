-- Command bar (features/command-bar.md). The parser, the hand-off and the parity of F10-8 and F10-14 are browser tests.

-- A company ready for sales; Acme a professional customer.
UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
INSERT INTO core.party (kind, name, is_professional, ice, city) VALUES ('customer', 'Acme', true, '000000000000388', 'Rabat');

-- ---------------------------------------------------------------- helpers of this file

CREATE FUNCTION t.sale(customer uuid, price numeric, more jsonb DEFAULT '{}', code text DEFAULT 'T20') RETURNS uuid
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', 'sale', 'party_id', customer, 'invoice_date', '2025-06-10',
    'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', price,
                                                  'tva_code', code, 'account_no', '7111'))) || more))::uuid;

CREATE FUNCTION t.buy(supplier uuid, number text, price numeric, more jsonb DEFAULT '{}') RETURNS uuid
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', 'purchase', 'party_id', supplier, 'supplier_number', number, 'invoice_date', '2025-06-10',
    'items', jsonb_build_array(jsonb_build_object('description', 'Supplies', 'quantity', 1, 'unit_price', price,
                                                  'tva_code', 'T20', 'account_no', '6111'))) || more))::uuid;

-- Submits as Aya, validates as Ilyas; returns the entry id.
CREATE FUNCTION t.post(i uuid) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := coalesce((SELECT x.draft_id FROM inv.invoice x WHERE x.id = i), i);
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d))::bigint;
END
$$;

-- A bank payment of `amount` on one invoice, posted.
CREATE FUNCTION t.pay(party uuid, i uuid, amount numeric) RETURNS bigint
  LANGUAGE sql
  RETURN t.post(btrim(t.must('aya', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-1'', NULL, NULL, ''2025-06-20'', NULL, %L)',
                  party, jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', amount)), amount)), '"')::uuid);

-- A credit note of `ttc` on a T20 purchase, posted.
CREATE FUNCTION t.credit(i uuid, ttc numeric) RETURNS bigint
  LANGUAGE sql
  RETURN t.post(t.must('aya', format('SELECT inv.credit_note_create(%L, %L)', i, jsonb_build_object(
                  'supplier_number', 'AV-' || left(i::text, 8),
                  'items', jsonb_build_array(jsonb_build_object('line_no', 1, 'unit_price', round(ttc / 1.2, 2))))))::uuid);

CREATE FUNCTION t.v(i uuid, col text DEFAULT 'open_amount') RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT %s FROM inv.v_invoice WHERE id = %L', col, i));

CREATE FUNCTION t.propose(action text, party text, amount text, on_date text DEFAULT NULL, cash boolean DEFAULT false,
                          code text DEFAULT NULL, who text DEFAULT 'aya') RETURNS t.result
  LANGUAGE sql
  RETURN t.run(who, format('SELECT cmd.propose(%L, %L, %L, %L, %L, %L)', action, party, amount, on_date, cash, code));

CREATE FUNCTION t.p(action text, party text, amount text, on_date text DEFAULT NULL, cash boolean DEFAULT false, code text DEFAULT NULL) RETURNS jsonb
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT cmd.propose(%L, %L, %L, %L, %L, %L)', action, party, amount, on_date, cash, code))::jsonb;

-- Each reading as `party text amount`: `Atlas 2700.00 | Atlas 2 700.00`.
CREATE FUNCTION t.splits(p jsonb) RETURNS text
  LANGUAGE sql
  RETURN (SELECT string_agg((r ->> 'party_text') || ' ' || (r ->> 'amount'), ' | ' ORDER BY m)
            FROM jsonb_array_elements(p -> 'readings') WITH ORDINALITY x(r, m));

-- The candidate names of one reading, in order.
CREATE FUNCTION t.names(p jsonb, reading int DEFAULT 0) RETURNS text
  LANGUAGE sql
  RETURN (SELECT coalesce(string_agg(c ->> 'name', ', ' ORDER BY n), '') FROM jsonb_array_elements(p -> 'readings' -> reading -> 'party_candidates') WITH ORDINALITY y(c, n));

-- The candidate ids of one reading, in order.
CREATE FUNCTION t.ids(p jsonb, reading int DEFAULT 0) RETURNS text
  LANGUAGE sql
  RETURN (SELECT coalesce(string_agg(c ->> 'id', ',' ORDER BY n), '') FROM jsonb_array_elements(p -> 'readings' -> reading -> 'party_candidates') WITH ORDINALITY y(c, n));

-- cmd.payment_candidates as rows `reference due open`, each reference read back from its returned id (`!` when they differ).
CREATE FUNCTION t.candidates(action text, party uuid, amount text) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format($q$
    SELECT coalesce(string_agg(concat((SELECT coalesce(v.number, v.supplier_number) FROM inv.v_invoice v WHERE v.id = x.id),
                                      CASE WHEN x.reference IS DISTINCT FROM (SELECT coalesce(v.number, v.supplier_number) FROM inv.v_invoice v WHERE v.id = x.id) THEN '!' END,
                                      ' ', to_char(x.due_date, 'DD/MM'), ' ', x.open_amount), ' | ' ORDER BY n), 'none')
      FROM cmd.payment_candidates(%L, %L, %L) WITH ORDINALITY x(id, reference, due_date, open_amount, n)$q$, action, party, amount));

-- cmd.search as `who`: the hits of one kind as `label`, in order.
CREATE FUNCTION t.search(who text, q text, kind text DEFAULT NULL) RETURNS text
  LANGUAGE sql
  RETURN t.must(who, format('SELECT coalesce(string_agg(%s, '' | '' ORDER BY n), ''none'') FROM cmd.search(%L) WITH ORDINALITY x(kind, id, label, detail, n) WHERE %L IS NULL OR kind = %L',
                            CASE WHEN kind IS NULL THEN 'kind || '' '' || label' ELSE 'label' END, q, kind, kind));

-- ---------------------------------------------------------------- proposals

CREATE FUNCTION test."F10-1 paid gives a supplier payment proposal and writes nothing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before text;
  p jsonb;
BEGIN
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Al Baraka', false);
  PERFORM t.run('aya', 'SELECT 1');  -- the caller's session exists before counting
  before := t.counts();
  p := t.p('supplier_payment', 'Al Baraka', '2700');
  RETURN NEXT is(p - 'readings', '{"action": "supplier_payment", "template": "SUPP_PAY", "amount": "2700.00", "date": "2025-06-29", "cash": false, "code": null}'::jsonb,
                 'the proposal, with today when no date is typed');
  RETURN NEXT is(t.ids(p), t.party('Al Baraka')::text, 'that party, by its id');
  RETURN NEXT is(t.counts(), before, 'nothing written');
END $$;

CREATE FUNCTION test."F10-2 amounts read as G2 says"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,700.5')).code, 'SYNC-CMD-01', '2,700.5 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,700.50')).code, 'SYNC-CMD-01', '2,700.50 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,700')).code, 'SYNC-CMD-01', '2,700 refused');
  RETURN NEXT is(t.p('bank_fee', NULL, '2,7') ->> 'amount', '2.70', '2,7 read as 2,70');
  RETURN NEXT is(t.p('bank_fee', NULL, '2 700') ->> 'amount', '2700.00', '2 700 accepted');
END $$;

CREATE FUNCTION test."F10-3 an open purchase of the same amount is proposed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.post(t.buy(t.party('Atlas'), 'P-61', 2250));
  RETURN NEXT is(t.candidates('supplier_payment', t.party('Atlas'), '2700'), 'P-61 09/08 2700.00', 'the purchase of 2 700,00, by its id');
  RETURN NEXT is(t.candidates('supplier_payment', t.party('Atlas'), '2 700,00'), 'P-61 09/08 2700.00', 'the amount as typed');
  RETURN NEXT is(t.candidates('supplier_payment', t.party('Atlas'), '2600'), 'none', 'another amount: none');
  PERFORM t.opening_draft();
  RETURN NEXT is(t.candidates('supplier_payment', t.party('Atlas'), '2700'), 'P-61 09/08 2700.00', 'still offered once in the next year');
END $$;

CREATE FUNCTION test."F10-4 an auditor creates nothing from the bar"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.propose('supplier_payment', 'Atlas', '2700', who => 'omar')).code, '42501', 'no proposal');
  RETURN NEXT is((t.run('omar', format('SELECT * FROM cmd.payment_candidates(''supplier_payment'', %L, ''2700'')', t.party('Atlas')))).code,
                 '42501', 'no payment candidates');
  RETURN NEXT is((t.run('omar', $q$INSERT INTO cmd.word VALUES ('pay', 'en', 'supplier_payment')$q$)).code, '42501', 'no word written');
  RETURN NEXT is(t.search('omar', 'Atlas'), 'party Atlas', 'search only');
END $$;

CREATE FUNCTION test."F10-5 French words give the same actions as English ones"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.must('aya', $q$SELECT string_agg(word || '/' || lang || '=' || action, ' ' ORDER BY action, lang) FROM cmd.word$q$),
                 'fee/en=bank_fee frais/fr=bank_fee received/en=customer_payment reçu/fr=customer_payment invoice/en=sale_invoice facture/fr=sale_invoice paid/en=supplier_payment payé/fr=supplier_payment',
                 'each French word next to its English one');
END $$;

CREATE FUNCTION test."F10-6 a name matching two parties offers both"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Bouazza Import', false), ('supplier', 'Bouazza Export', false);
  RETURN NEXT is(t.names(t.p('supplier_payment', 'Bouazza', '100')), 'Bouazza Export, Bouazza Import', 'both, by score then name');

  INSERT INTO core.party (kind, name, is_professional, city) VALUES ('both', 'Atlas', false, 'Figuig'), ('both', 'Atlas', false, 'Rabat');
  RETURN NEXT is(t.ids(t.p('sale_invoice', 'Atlas', '2700')),
                 (SELECT string_agg(id::text, ',' ORDER BY id) FROM core.party WHERE name = 'Atlas' AND kind = 'both'), 'a sale: the two of kind both, by id');
  RETURN NEXT is(t.ids(t.p('customer_payment', 'Atlas', '2700')), t.ids(t.p('sale_invoice', 'Atlas', '2700')), 'a receipt: the same');
  RETURN NEXT is(t.ids(t.p('supplier_payment', 'Atlas', '2700')),
                 (SELECT string_agg(id::text, ',' ORDER BY id) FROM core.party WHERE name = 'Atlas'), 'a supplier payment: all three');
  RETURN NEXT is((SELECT string_agg(concat(c ->> 'city', ':', c ->> 'exact', ':', c ->> 'kind'), ',' ORDER BY c ->> 'id')
                    FROM jsonb_array_elements(t.p('sale_invoice', 'Atlas', '2700') -> 'readings' -> 0 -> 'party_candidates') c),
                 (SELECT string_agg(city || ':true:both', ',' ORDER BY id::text) FROM core.party WHERE name = 'Atlas' AND kind = 'both'),
                 'each with its city, kind and exact mark');
END $$;

CREATE FUNCTION test."F10-7 a name matching no party offers to create it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before text;
BEGIN
  PERFORM t.run('aya', 'SELECT 1');  -- the caller's session exists before counting
  before := t.counts();
  RETURN NEXT is(t.p('supplier_payment', 'Zzyzx Trading', '100') -> 'readings' -> 0 -> 'party_candidates', '[]'::jsonb,
                 'no candidate: the browser offers the party form');
  RETURN NEXT is(t.counts(), before, 'no party inserted');
END $$;

CREATE FUNCTION test."F10-9 names are scored without granting ext to a user"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.names(t.p('supplier_payment', 'atlas', '1')), 'Atlas', 'the accountant gets scores');
  RETURN NEXT is(t.must('aya', $q$SELECT cmd.name_score('atlas', 'atlas nord')$q$)::real, ext.similarity('atlas', 'atlas nord'), 'the extension''s score');
  RETURN NEXT is((t.run('aya', $q$SELECT ext.similarity('a', 'b')$q$)).code, '42501', 'but cannot execute ext');
  RETURN NEXT is((t.run('ilyas', $q$SELECT cmd.name_score('a', 'b')$q$, 'accountant')).code, 'SYNC-PERM-01',
                 'a finance manager reaching it with the accountant''s database role: refused by its own check');
  RETURN NEXT is_empty($q$
    SELECT r.rolname, p.oid::regprocedure FROM pg_proc p, pg_roles r
     WHERE p.pronamespace = 'ext'::regnamespace
       AND r.rolname IN ('accountant', 'finance_manager', 'auditor', 'sysadmin', 'sync_backup')
       AND has_function_privilege(r.oid, p.oid, 'EXECUTE')$q$, 'no user role executes ext');
END $$;

-- ---------------------------------------------------------------- search

CREATE FUNCTION test."F10-10 search finds every status and keeps duplicates apart"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  uuid := t.sale(t.party('Acme'), 1000);
  c  bigint;
  ta uuid;
BEGIN
  PERFORM t.post(s);
  PERFORM t.pay(t.party('Acme'), s, 1200);
  RETURN NEXT is(t.search('omar', 'fac-2025-0001'), 'invoice FAC-2025-0001', 'a paid sale, whatever the case');
  RETURN NEXT matches(t.must('omar', $q$SELECT detail FROM cmd.search('FAC-2025-0001')$q$), 'paid$', 'shown as paid');

  c := t.post(t.buy(t.party('Atlas'), 'P-99', 100));
  PERFORM t.reversed(c);
  RETURN NEXT matches(t.must('omar', $q$SELECT detail FROM cmd.search('P-99')$q$), 'cancelled$', 'a cancelled purchase');

  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Tazi', false) RETURNING id INTO ta;
  PERFORM t.buy(t.party('Atlas'), 'X-P-42', 100);
  PERFORM t.buy(t.party('Atlas'), 'P-422', 100);
  PERFORM t.buy(t.party('Atlas'), 'P-421', 100);
  PERFORM t.buy(t.party('Atlas'), 'P-420', 100);
  PERFORM t.buy(ta, 'P-42', 100);
  PERFORM t.buy(t.party('Atlas'), 'P-42', 100);
  RETURN NEXT is(t.search('omar', 'p-42', 'invoice'), 'P-42 | P-42 | P-420 | P-421 | P-422', 'exact first, then starting with; the sixth left out');
  RETURN NEXT is(t.must('omar', $q$SELECT string_agg(id, ',' ORDER BY id) FROM (SELECT id FROM cmd.search('p-42') WHERE kind = 'invoice' LIMIT 2) x$q$),
                 (SELECT string_agg(id::text, ',' ORDER BY id::text) FROM inv.invoice WHERE supplier_number = 'P-42'), 'the two P-42, each its own id');

  RETURN NEXT is(t.must('omar', $q$SELECT count(DISTINCT id) || ' ' || count(*) FROM cmd.search('cH-00') WHERE kind = 'entry'$q$),
                 (SELECT least(count(*), 5) || ' ' || least(count(*), 5) FROM core.entry e WHERE e.ref ILIKE '%ch-00%'),
                 'entries by part of their ref, each its own hit, at most 5');
  RETURN NEXT is(t.must('omar', $q$SELECT bool_and(split_part(x.detail, ' · ', 1) = y.label AND split_part(x.detail, ' · ', 2) = to_char(e.entry_date, 'DD/MM/YYYY'))
                                 FROM cmd.search('ch-00') x JOIN core.entry e ON e.id::text = x.id JOIN core.fiscal_year y ON y.id = e.fiscal_year_id
                                WHERE x.kind = 'entry'$q$), 'true', 'each with its year and date');

  INSERT INTO core.party (kind, name, is_professional) SELECT 'customer', 'Kasbah ' || n, false FROM generate_series(1, 6) n;
  RETURN NEXT is(t.search('omar', 'kasbah', 'party'), 'Kasbah 1 | Kasbah 2 | Kasbah 3 | Kasbah 4 | Kasbah 5', 'six parties: five');
  RETURN NEXT is(t.search('omar', '147', 'account'), '6147 ' || (SELECT label FROM core.account WHERE number = '6147'), 'an account number by its inside');

  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('supplier', 'Atlas  Nord', false, NULL), ('supplier', U&'Cafe\0301 Nour', false, NULL),
                                                                  ('supplier', 'Numa', true, '000613100000029');
  PERFORM t.buy(t.party('Atlas'), 'PO  42', 100);
  RETURN NEXT is(t.search('omar', 'Atlas  Nord', 'party'), 'Atlas  Nord', 'two inner spaces, typed as stored');
  RETURN NEXT is(t.search('omar', 'PO  42', 'invoice'), 'PO  42', 'a supplier number with two spaces');
  RETURN NEXT is(t.search('omar', 'Café Nour', 'party'), U&'Cafe\0301 Nour', 'a decomposed accent found by the composed one');
  RETURN NEXT is(t.search('omar', 'Cafe Nour', 'party'), 'none', 'but the accent still counts');
  RETURN NEXT is(t.search('omar', '6131'), 'party Numa | account 6131 ' || (SELECT a.label FROM core.account a WHERE a.number = '6131'),
                 'an ICE and an account with the same digits, each under its kind');
END $$;

-- ---------------------------------------------------------------- payments

CREATE FUNCTION test."F10-11 no equal invoice: no suggestion, never an empty allocation"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s uuid := t.sale(t.party('Acme'), 833.33);
BEGIN
  PERFORM t.post(s);
  RETURN NEXT is(t.v(s), '1000.00', 'one sale of 1 000,00 open');
  RETURN NEXT is(t.candidates('customer_payment', t.party('Acme'), '300'), 'none', 'received Acme 300: no candidate');
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_draft(%L, ''[]'', ''transfer'', ''VIR-1'', NULL, NULL, NULL, NULL, 300)', t.party('Acme')))).code,
                 '22023', 'an empty allocation is refused, so the bar never sends one');
  PERFORM t.pay(t.party('Acme'), s, 300);
  RETURN NEXT is(t.v(s), '700.00', '300,00 chosen in the form leaves 700,00');
END $$;

CREATE FUNCTION test."F10-12 a payment is only offered invoices of its own side"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a   uuid := t.party('Atlas');
  p7  uuid;
  pc  uuid;
  pp  uuid;
  pf  uuid;
  e   bigint;
  rv  uuid;
BEGIN
  UPDATE core.party SET kind = 'both' WHERE name = 'Atlas';
  p7 := t.buy(a, 'P-7', 2500, '{"due_date": "2025-07-15"}');
  PERFORM t.post(p7);
  PERFORM t.pay(a, p7, 300);
  pc := t.buy(a, 'P-CR', 2500, '{"due_date": "2025-07-15"}');
  PERFORM t.post(pc);
  PERFORM t.credit(pc, 300);
  PERFORM t.post(t.sale(a, 2250, '{"due_date": "2025-07-15"}'));
  RETURN NEXT is(t.v(p7, 'status') || ' ' || t.v(pc, 'status'), 'partly_paid credited', 'one partly paid, one credited');
  RETURN NEXT is(t.candidates('supplier_payment', a, '2700'), 'P-7 15/07 2700.00 | P-CR 15/07 2700.00', 'paid: both purchases with 2 700,00 open');
  RETURN NEXT is(t.candidates('customer_payment', a, '2700'), 'FAC-2025-0001 15/07 2700.00', 'received: the sale');

  PERFORM t.buy(a, 'P-UNPOSTED', 2250);
  pp := t.buy(a, 'P-PAID', 2250);
  PERFORM t.post(pp);
  PERFORM t.pay(a, pp, 2700);
  pf := t.buy(a, 'P-FULLCR', 2250);
  PERFORM t.post(pf);
  PERFORM t.pay(a, pf, 2700);
  PERFORM t.credit(pf, 2700);
  RETURN NEXT is(t.v(pf, 'status'), 'cancelled', 'paid, then credited in full: cancelled');
  RETURN NEXT is(t.candidates('supplier_payment', a, '2700'), 'P-7 15/07 2700.00 | P-CR 15/07 2700.00',
                 'never an unposted, paid or cancelled invoice, nor a credit note''s unapplied credit');

  e := t.post(t.buy(a, 'P-REV', 2250));
  rv := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  RETURN NEXT unalike(t.candidates('supplier_payment', a, '2700'), '%P-REV%', 'a reversal draft: left out');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', rv));
  RETURN NEXT unalike(t.candidates('supplier_payment', a, '2700'), '%P-REV%', 'submitted: left out');
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Wrong reversal date'')', rv, (SELECT version FROM core.draft_entry WHERE id = rv)));
  RETURN NEXT unalike(t.candidates('supplier_payment', a, '2700'), '%P-REV%', 'rejected: left out');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L, ''Not reversing after all'')', rv));
  RETURN NEXT alike(t.candidates('supplier_payment', a, '2700'), '%P-REV 09/08 2700.00', 'discarded: offered again');
  PERFORM t.reversed(e);
  RETURN NEXT unalike(t.candidates('supplier_payment', a, '2700'), '%P-REV%', 'reversal posted: left out');
END $$;

CREATE FUNCTION test."F10-13 equal invoices are all listed and a stale choice is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a      uuid := t.party('Atlas');
  p11    uuid := t.buy(a, 'P-11', 2250, '{"due_date": "2025-07-05"}');
  p12    uuid := t.buy(a, 'P-12', 2250, '{"due_date": "2025-07-01"}');
  p13    uuid := t.buy(a, 'P-13', 2250, '{"due_date": "2025-07-05"}');
  chosen uuid;
  drafts bigint;
BEGIN
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Tazi', false);
  PERFORM t.post(t.buy(t.party('Tazi'), 'P-11', 2250, '{"due_date": "2025-07-05"}'));
  PERFORM t.post(p13);
  PERFORM t.post(p11);
  PERFORM t.post(p12);
  RETURN NEXT is(t.candidates('supplier_payment', a, '2700'), 'P-12 01/07 2700.00 | P-11 05/07 2700.00 | P-13 05/07 2700.00',
                 'by due date, then reference; never another supplier''s P-11');
  chosen := t.must('aya', format($q$SELECT id FROM cmd.payment_candidates('supplier_payment', %L, '2700') WHERE reference = 'P-11'$q$, a))::uuid;
  RETURN NEXT is(chosen, p11, 'the chosen id is P-11''s');

  PERFORM t.pay(a, p11, 300);
  drafts := (SELECT count(*) FROM core.draft_entry);
  RETURN NEXT is((t.run('aya', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-2'', NULL, NULL, NULL, NULL, 2700)', a,
                   jsonb_build_array(jsonb_build_object('invoice_id', chosen, 'amount', 2700))))).code,
                 'SYNC-INV-09', 'the confirmed choice at 2 700,00 is refused');
  RETURN NEXT is(t.v(p11) || ' ' || t.v(p12) || ' ' || ((SELECT count(*) FROM core.draft_entry) - drafts), '2400.00 2700.00 0',
                 'P-11 at 2 400,00, P-12 untouched, no draft made in its place');
  RETURN NEXT is(t.candidates('supplier_payment', a, '2700'), 'P-12 01/07 2700.00 | P-13 05/07 2700.00', 'a fresh search shows the change');
END $$;

-- ---------------------------------------------------------------- invoice and fee hand-off

CREATE FUNCTION test."F10-15 the sale form gets the code and the amount as HT"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb;
  s uuid;
  r t.result;
BEGIN
  FOREACH p IN ARRAY ARRAY[t.p('sale_invoice', 'Acme', '1000', code => 't20'), t.p('sale_invoice', 'Acme', '1000', code => 'T10')] LOOP
    s := t.sale((p -> 'readings' -> 0 -> 'party_candidates' -> 0 ->> 'id')::uuid, (p ->> 'amount')::numeric,
                jsonb_build_object('invoice_date', p ->> 'date'), p ->> 'code');
    RETURN NEXT is(t.must('aya', format('SELECT quantity || '' '' || unit_price || '' '' || tva_code || '' '' || discount_pct FROM inv.invoice_item WHERE invoice_id = %L', s)) || ' ' || t.v(s, 'ttc'),
                   CASE p ->> 'code' WHEN 'T20' THEN '1.000 1000.00 T20 0.00 1200.00' ELSE '1.000 1000.00 T10 0.00 1100.00' END,
                   p ->> 'code' || ': one item of 1 000,00 HT from the proposal');
  END LOOP;
  RETURN NEXT is(jsonb_typeof(t.p('sale_invoice', 'Acme', '1000') -> 'code'), 'null', 'no code: null, the form asks');
  RETURN NEXT is((t.propose('sale_invoice', 'Acme', '1000', '31/05/2025')).code, 'SYNC-CMD-04', 'a sale takes no date');

  p := t.p('sale_invoice', 'Acme', '1000', code => 'T10');
  UPDATE core.tva_code SET active = false WHERE code = 'T10';
  r := t.run('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'sale', 'party_id', t.party('Acme'), 'invoice_date', p ->> 'date',
         'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', p ->> 'amount',
                                                       'tva_code', p ->> 'code', 'account_no', '7111')))));
  RETURN NEXT is(r.code, 'SYNC-INV-17', 'deactivated after the proposal: the sale form refuses it with its own code');
  RETURN NEXT is((t.propose('sale_invoice', 'Acme', '1000', code => 'T10')).code, 'SYNC-CMD-04', 'deactivated before: not a code');
END $$;

CREATE FUNCTION test."F10-16 a fee goes through the template with its TVA"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb := t.p('bank_fee', NULL, '100', '29/06');
  params jsonb;
  d uuid;
BEGIN
  RETURN NEXT is(p ->> 'template', 'BANK_FEE', 'the fee template');
  params := jsonb_build_object('date', p ->> 'date', 'journal', 'BQ', 'piece_ref', 'BF-29', 'items', jsonb_build_array(jsonb_build_object('ht', p ->> 'amount', 'tva_code', 'T10')));
  RETURN NEXT is((t.preview(params, p ->> 'template')).value, '6147 T10 D 100.00 | 34552 T10 D 10.00 | 5141 C 110.00', 'preview: 110,00 from the bank');
  d := t.must('aya', format('SELECT core.draft_from_template(%L, %L)', p ->> 'template', params))::uuid;
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(concat_ws(' ', account_no, tax_code, CASE WHEN debit > 0 THEN 'D' ELSE 'C' END, debit + credit), ' | ' ORDER BY line_no) FROM core.draft_line WHERE draft_id = %L$q$, d)),
                 '6147 T10 D 100.00 | 34552 T10 D 10.00 | 5141 C 110.00', 'saved from the same parameters: the same lines and sides');

  PERFORM t.close_upto('2025-05-31');
  p := t.p('bank_fee', NULL, '100', '31/05/2025');
  d := t.must('aya', format('SELECT core.draft_from_template(%L, %L)', p ->> 'template',
                params || jsonb_build_object('date', p ->> 'date', 'piece_ref', 'BF-31')))::uuid;
  RETURN NEXT is(t.must('aya', format('SELECT status || '' '' || entry_date FROM core.draft_entry WHERE id = %L', d)), 'draft 2025-05-31',
                 'a closed month still saves a draft, on the date typed');
  RETURN NEXT matches((SELECT r.code || ' ' || r.detail FROM t.run('aya', format('SELECT core.draft_submit(%L)', d)) r), 'SYNC-ECR-06',
                      'its submit lists SYNC-ECR-06');
END $$;

-- ---------------------------------------------------------------- parties, grammar, dates, roles

CREATE FUNCTION test."F10-17 only active parties of the action's side"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  UPDATE core.party SET kind = 'customer' WHERE name = 'Atlas';
  INSERT INTO core.party (kind, name, is_professional, active) VALUES ('supplier', 'Atlas', false, false);
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Atlas Nord', false), ('supplier', 'Atlas Sud', false), ('supplier', 'Atlas Est', false);
  RETURN NEXT is(t.names(t.p('supplier_payment', 'Atlas', '2700')), 'Atlas Est, Atlas Sud, Atlas Nord', 'the three suppliers, by score then name');
  RETURN NEXT is(t.names(t.p('customer_payment', 'Atlas', '2700'), 0), 'Atlas', 'the customer-only Atlas for a receipt');
  RETURN NEXT is((t.propose('bank_fee', 'Atlas', '100')).code, 'SYNC-CMD-04', 'a fee takes no party');
  RETURN NEXT is(t.p('bank_fee', NULL, '100') -> 'readings', '[]'::jsonb, 'nor offers one');
  RETURN NEXT is((t.run('aya', $q$SELECT cmd.party_candidates('bank_fee', 'Acme')$q$)).code, 'SYNC-CMD-04', 'nor does the helper called directly');

  INSERT INTO core.party (kind, name, is_professional) SELECT 'supplier', 'Souss', false FROM generate_series(1, 11);
  RETURN NEXT is(t.ids(t.p('supplier_payment', 'Souss', '1')),
                 (SELECT string_agg(id::text, ',' ORDER BY id) FROM (SELECT id FROM core.party WHERE name = 'Souss' ORDER BY id LIMIT 10) x),
                 'eleven of one name: the first ten by id');
END $$;

CREATE FUNCTION test."F10-18 every reading of a spaced amount that names a party"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.splits(t.p('supplier_payment', 'Atlas', '2 700')), 'Atlas 2700.00', 'no party Atlas 2: one reading');
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Atlas 2 300', false);
  RETURN NEXT is(t.splits(t.p('supplier_payment', 'Atlas', '2 300 700')), 'Atlas 2300700.00 | Atlas 2 300 700.00',
                 'the shorter run that names a party is found, at any space');
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Atlas 2', false);
  RETURN NEXT is(t.splits(t.p('supplier_payment', 'Atlas', '2 300 700')), 'Atlas 2300700.00 | Atlas 2 300700.00 | Atlas 2 300 700.00',
                 'each reading that names a party, in order');
  RETURN NEXT is(t.names(t.p('supplier_payment', 'Atlas', '2 300 700'), 2), 'Atlas 2 300, Atlas 2, Atlas', 'each with its own candidates');
END $$;

CREATE FUNCTION test."F10-19 a direct call meets the same contract"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.p('supplier_payment', 'Atlas', '2700', '28/06', true) - 'readings',
                 '{"action": "supplier_payment", "template": "SUPP_PAY_CASH", "amount": "2700.00", "date": "2025-06-28", "cash": true, "code": null}'::jsonb, 'paid in cash');
  RETURN NEXT is(t.p('customer_payment', 'Acme', '2700') - 'readings',
                 '{"action": "customer_payment", "template": "CUST_PAY", "amount": "2700.00", "date": "2025-06-29", "cash": false, "code": null}'::jsonb, 'received by bank');
  RETURN NEXT is(t.p('customer_payment', 'Acme', '700', cash => true) - 'readings',
                 '{"action": "customer_payment", "template": "CUST_PAY_CASH", "amount": "700.00", "date": "2025-06-29", "cash": true, "code": null}'::jsonb, 'received in cash');
  RETURN NEXT is(t.p('bank_fee', NULL, '100'),
                 '{"action": "bank_fee", "template": "BANK_FEE", "amount": "100.00", "date": "2025-06-29", "cash": false, "code": null, "readings": []}'::jsonb, 'a fee');
  RETURN NEXT is(t.p('sale_invoice', 'Acme', '1000', code => 'T20') - 'readings',
                 '{"action": "sale_invoice", "template": null, "amount": "1000.00", "date": "2025-06-29", "cash": false, "code": "T20"}'::jsonb, 'a sale');

  RETURN NEXT is((t.propose('sale_invoice', 'Acme', '1000', cash => true)).code, 'SYNC-CMD-04', 'a sale in cash');
  RETURN NEXT is((t.propose('sale_invoice', NULL, '1000')).code, 'SYNC-CMD-04', 'a sale with no party');
  RETURN NEXT is((t.propose('supplier_payment', 'Atlas', '100', code => 'T20')).code, 'SYNC-CMD-04', 'a payment with a code');
  RETURN NEXT is((t.propose('bank_fee', NULL, '100', code => 'T10')).code, 'SYNC-CMD-04', 'a fee with a code');
  RETURN NEXT is((t.propose('bank_fee', 'X', '100')).code, 'SYNC-CMD-04', 'a fee with a party');
  RETURN NEXT is((t.propose('bank_fee', NULL, '100', cash => true)).code, 'SYNC-CMD-04', 'a fee in cash');
  RETURN NEXT is((t.propose('supplier_payment', '   ', '100')).code, 'SYNC-CMD-04', 'a payment with a blank party');
  RETURN NEXT is((t.propose(NULL, 'Atlas', '100')).code, 'SYNC-CMD-04', 'no action');
  RETURN NEXT is((t.propose('refund', 'Atlas', '100')).code, 'SYNC-CMD-04', 'an unknown action');
  RETURN NEXT is((t.run('aya', format('SELECT * FROM cmd.payment_candidates(''bank_fee'', %L, ''100'')', t.party('Atlas')))).code, 'SYNC-CMD-04', 'candidates for a fee');
  RETURN NEXT is((t.run('aya', $q$SELECT * FROM cmd.payment_candidates('supplier_payment', NULL, '100')$q$)).code, 'SYNC-CMD-04', 'candidates for no party');
  RETURN NEXT is((t.run('aya', $q$SELECT * FROM cmd.payment_candidates('supplier_payment', '00000000-0000-0000-0000-000000000000', '2700')$q$)).code,
                 'P0002', 'an unknown party is not found');

  RETURN NEXT is((t.propose('bank_fee', NULL, E'2\n700')).code, 'SYNC-CMD-01', 'a line break between digits');
  RETURN NEXT is((t.propose('bank_fee', NULL, E'2\t700')).code, 'SYNC-CMD-01', 'a tab between digits');
  RETURN NEXT is((t.run('aya', format('SELECT * FROM cmd.payment_candidates(''supplier_payment'', %L, %L)', t.party('Atlas'), E'2\n700'))).code,
                 'SYNC-CMD-01', 'the same in the candidate lookup');
  RETURN NEXT is(t.p('bank_fee', NULL, U&'2\00A0700') ->> 'amount', '2700.00', 'a no-break space groups digits');
  RETURN NEXT is((t.propose('bank_fee', NULL, '0,00')).code, 'SYNC-CMD-01', '0,00 refused');
  RETURN NEXT is(t.p('bank_fee', NULL, '0.01') ->> 'amount', '0.01', '0.01 accepted');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2.700')).code, 'SYNC-CMD-01', '2.700 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '-1')).code, 'SYNC-CMD-01', '-1 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1e3')).code, 'SYNC-CMD-01', '1e3 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1000000000000')).code, 'SYNC-CMD-01', 'beyond numeric(14,2) refused');
  RETURN NEXT is(t.p('bank_fee', NULL, '999 999 999 999,99') ->> 'amount', '999999999999.99', 'the largest amount');
  RETURN NEXT throws_ok($q$SELECT cmd.amount('x')$q$, 'PT422', 'Couldn''t read the amount (both comma and dot?)', 'raised as PT422 with its sentence');
END $$;

CREATE FUNCTION test."F10-20 dates resolve from the demo date"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.p('bank_fee', NULL, '1', 'yesterday') ->> 'date', '2025-06-28', 'yesterday from 29/06/2025');
  RETURN NEXT is(t.p('bank_fee', NULL, '1', 'today') ->> 'date', '2025-06-29', 'today');
  RETURN NEXT is(t.p('bank_fee', NULL, '1', '28/06/2025') ->> 'date', '2025-06-28', 'dd/mm/yyyy as typed');
  RETURN NEXT is(t.p('bank_fee', NULL, '1', '29/06/2026') ->> 'date', '2026-06-29', 'a future dd/mm/yyyy as typed: the form decides');
  RETURN NEXT is(t.p('bank_fee', NULL, '1', '6/6') ->> 'date', '2025-06-06', 'd/m');
  RETURN NEXT is(t.p('bank_fee', NULL, '1', '1/7') ->> 'date', '2024-07-01', 'a day not yet come this year: the year before');
  UPDATE core.company SET demo_today = '2026-01-05';
  RETURN NEXT is(t.p('bank_fee', NULL, '1', 'yesterday') ->> 'date', '2026-01-04', 'yesterday follows the demo date');
  RETURN NEXT is(t.p('bank_fee', NULL, '1', '31/12') ->> 'date', '2025-12-31', '31/12 on 05/01/2026: the one just past');
  RETURN NEXT is(t.p('bank_fee', NULL, '1', '05/01') ->> 'date', '2026-01-05', 'today itself');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', '31/02')).code, 'SYNC-CMD-03', '31/02 does not exist');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', 'soon')).code, 'SYNC-CMD-03', 'nor does a word');
  UPDATE core.company SET demo_today = '2026-01-01';
  RETURN NEXT is(t.p('bank_fee', NULL, '1', 'yesterday') ->> 'date', '2025-12-31', 'yesterday across the new year');
  UPDATE core.company SET demo_today = '2025-01-05';
  RETURN NEXT is(t.p('bank_fee', NULL, '1', '29/02') ->> 'date', '2024-02-29', '29/02 on 05/01/2025: the last one, in 2024');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', '29/02/2025')).code, 'SYNC-CMD-03', '29/02/2025 does not exist');
END $$;

CREATE FUNCTION test."F10-21 each caller gets only its part"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Paid Atlas', false);
  RETURN NEXT is((t.propose('supplier_payment', 'Atlas', '2700', who => 'ilyas')).code, '42501', 'a finance manager gets no proposal');
  RETURN NEXT is(t.search('ilyas', 'paid atlas'), 'party Paid Atlas', 'their command is searched as text');
  RETURN NEXT is((t.run('admin', $q$SELECT * FROM cmd.search('Atlas')$q$)).code, '42501', 'a sysadmin makes no books call');
  RETURN NEXT is((t.run('anon', $q$SELECT * FROM cmd.search('Atlas')$q$)).code, '42501', 'nor does a signed-out session');
  RETURN NEXT is((t.run('ilyas', $q$SELECT count(*) FROM cmd.word$q$)).code, '42501', 'words are the accountant''s');
  RETURN NEXT is((t.run('aya', $q$UPDATE cmd.word SET action = 'bank_fee'$q$)).code, '42501', 'and written by migrations only');
  RETURN NEXT ok((SELECT c.relrowsecurity AND c.relforcerowsecurity FROM pg_class c WHERE c.oid = 'cmd.word'::regclass), 'row security forced');
  RETURN NEXT set_eq($q$SELECT polname || ' ' || polroles::regrole[]::text FROM pg_policy WHERE polrelid = 'cmd.word'::regclass$q$,
                     ARRAY['accountant_select {accountant}', 'sync_cmd_insert {sync_cmd}'], 'one named policy per role and command');
  RETURN NEXT set_eq($q$
    SELECT p.proname || ' ' || string_agg(r.rolname, ',' ORDER BY r.rolname)
      FROM pg_proc p, aclexplode(p.proacl) a JOIN pg_roles r ON r.oid = a.grantee
     WHERE p.pronamespace = 'cmd'::regnamespace AND r.rolname <> 'sync_cmd'
     GROUP BY p.oid, p.proname$q$,
    ARRAY['propose accountant', 'payment_candidates accountant', 'name_score accountant', 'party_candidates accountant',
          'amount accountant', 'day accountant', 'raise accountant,auditor,finance_manager', 'search accountant,auditor,finance_manager',
          'key accountant,auditor,finance_manager', 'words accountant', 'open_invoices accountant', 'slip accountant', 'place accountant,auditor,finance_manager'],
    'each function has exactly its callers');
  RETURN NEXT is((SELECT string_agg(DISTINCT p.proowner::regrole::text || ' ' || CASE WHEN p.prosecdef THEN 'definer' ELSE 'invoker' END || ' ' || p.provolatile::text, ', ')
                    FROM pg_proc p WHERE p.pronamespace = 'cmd'::regnamespace AND p.proname IN ('propose', 'payment_candidates', 'search', 'party_candidates', 'words', 'open_invoices', 'slip', 'place')),
                 'sync_cmd invoker s', 'the reads run stable, with the caller''s rights');
  RETURN NEXT ok((SELECT p.prosecdef FROM pg_proc p WHERE p.oid = 'cmd.name_score(text, text)'::regprocedure)
                 AND (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'cmd'::regnamespace AND p.prosecdef) = 1, 'name_score is the only definer');
  RETURN NEXT is_empty($q$
    SELECT p.oid::regprocedure FROM pg_proc p
     WHERE ((p.pronamespace = 'core'::regnamespace AND p.proname IN ('draft_create_lines', 'draft_lines_put', 'draft_set_meta', 'draft_meta_put', 'draft_from_template',
                                                                   'draft_regenerate', 'draft_discard', 'draft_create_system'))
        OR p.pronamespace IN ('inv'::regnamespace, 'bank'::regnamespace, 'tva'::regnamespace, 'close'::regnamespace, 'inbox'::regnamespace))
       AND has_function_privilege('sync_cmd', p.oid, 'EXECUTE')$q$, 'sync_cmd makes no draft and calls no other plugin');
  RETURN NEXT ok(NOT has_table_privilege('sync_cmd', 'core.plugin_secret', 'SELECT'), 'and holds no proof');
END $$;

CREATE FUNCTION test."F10-22 the words, the open invoices of a party, and where a hit opens"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a  uuid := t.party('Atlas');
  p1 uuid;
  p2 uuid;
  s  uuid;
  c  uuid;
  e  bigint;
  w  jsonb := t.must('aya', 'SELECT cmd.words()')::jsonb;
  q  constant text := 'SELECT cmd.open_invoices(%L, %L)';
  o  constant text := 'SELECT cmd.place(%L, %L)';
BEGIN
  RETURN NEXT is((SELECT string_agg(x ->> 'word', ' ' ORDER BY x ->> 'word' COLLATE "C") FROM jsonb_array_elements(w -> 'words') x WHERE x ->> 'action' = 'supplier_payment') || ' ' || (w -> 'codes' @> '["t20"]'), 'paid payé true', 'its words and codes');
  UPDATE core.tva_code SET active = false WHERE code = 'T14';
  RETURN NEXT is(t.must('aya', 'SELECT cmd.words()')::jsonb -> 'codes', (w -> 'codes') - 't14', 'an inactive code is not one of them');
  UPDATE core.party SET kind = 'both' WHERE id = a;
  PERFORM t.post(t.buy((t.must('aya', 'SELECT core.party_create(''{"kind": "supplier", "name": "Bricoma"}'')'))::uuid, 'X-1', 70));
  p1 := t.buy(a, 'P-1', 1000, '{"due_date": "2025-07-20"}');
  p2 := t.buy(a, 'P-2', 500, '{"due_date": "2025-07-10"}');
  e := t.post(p1);
  PERFORM t.post(p2);
  s := t.sale(a, 100);
  PERFORM t.post(s);
  PERFORM t.buy(a, 'P-3', 100);
  RETURN NEXT is(t.must('aya', format(q, 'supplier_payment', a))::jsonb, jsonb_build_array(p2, p1), 'the posted open purchases, first due first');
  RETURN NEXT is(t.must('aya', format(q, 'customer_payment', a))::jsonb, jsonb_build_array(s), 'the sale for a receipt');
  PERFORM t.must('aya', format('SELECT core.entry_reverse(%s)', e));
  RETURN NEXT is(t.must('aya', format(q, 'supplier_payment', a))::jsonb, jsonb_build_array(p2), 'one whose reversal waits is left out');
  RETURN NEXT is(t.must('omar', format(o, 'entry', e))::jsonb ->> 'row', 'e' || e, 'an entry, in the Journal');
  RETURN NEXT is(t.must('omar', format(o, 'invoice', p1))::jsonb, jsonb_build_object('invoice', p1), 'an invoice, in Invoices');
  c := t.must('aya', format('SELECT inv.credit_note_create(%L, ''{"items": [{"line_no": 1, "unit_price": 10}]}'')', s))::uuid;
  RETURN NEXT is(t.must('omar', format(o, 'invoice', c))::jsonb ->> 'row', 'd' || (SELECT draft_id FROM inv.invoice WHERE id = c), 'a credit note not stamped: its draft');
  RETURN NEXT is(concat_ws(' ', (t.run('ilyas', format(q, 'supplier_payment', a))).code, (t.run('aya', format(q, 'bank_fee', a))).code, (t.run('admin', format(o, 'entry', e))).code), '42501 SYNC-CMD-04 42501', 'each to its callers');
END $$;

CREATE FUNCTION test."F10-23 the slip: the TVA of a fee or a sale, and what a payment could go to"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  v uuid := t.must('aya', $q$SELECT core.party_create('{"kind": "supplier", "name": "Garage Slip"}')$q$)::uuid;
  a uuid := t.buy(v, 'S-1', 100);
  b uuid := t.buy(v, 'S-2', 250);
  j jsonb;
BEGIN
  PERFORM t.post(a);
  PERFORM t.post(b);
  j := t.must('aya', format('SELECT cmd.slip(''supplier_payment'', %L, ''300'', NULL, NULL)', v))::jsonb;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'reference', x ->> 'open_amount', x ->> 'same', x ->> 'pays'), ', ') FROM jsonb_array_elements(j -> 'open') x),
                 'S-2 300.00 true 300.00, S-1 120.00 false 120.00', 'the one of this amount first; no invoice is paid more than it is open for');
  RETURN NEXT is(j -> 'tax', 'null'::jsonb, 'a payment has no TVA of its own');
  j := t.must('aya', $q$SELECT cmd.slip('sale_invoice', NULL, '1 000,50', NULL, 't20')$q$)::jsonb;
  RETURN NEXT is(j -> 'tax', '{"code": "T20", "rate": "20", "amount": "200.10", "total": "1200.60"}'::jsonb, 'a sale by its code');
  RETURN NEXT is(t.must('aya', $q$SELECT cmd.slip('sale_invoice', NULL, '1000', NULL, NULL) ->> 'tax'$q$), NULL, 'none without one');
  RETURN NEXT is(t.must('aya', $q$SELECT cmd.slip('bank_fee', NULL, '100', NULL, NULL) -> 'tax' ->> 'total'$q$), '110.00', 'a fee at the 10 % of bank services');
  RETURN NEXT is((t.run('ilyas', $q$SELECT cmd.slip('bank_fee', NULL, '100', NULL, NULL)$q$)).code, '42501', 'the accountant''s alone');
  RETURN NEXT is((t.run('aya', $q$SELECT cmd.slip('supplier_payment', NULL, '100', NULL, NULL)$q$)).code, 'SYNC-CMD-04', 'a payment of no one');
END $$;
