-- Command bar (features/command-bar.md). The parser, the hand-off and the parity of F10-8 and F10-14 are browser tests.

-- A company ready for sales; Acme a professional customer.
UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
INSERT INTO core.party (kind, name, is_professional, ice, city) VALUES ('customer', 'Acme', true, '000000000000388', 'Rabat');

-- ---------------------------------------------------------------- helpers of this file

CREATE FUNCTION t.sale(customer text, price numeric, more jsonb DEFAULT '{}', code text DEFAULT 'T20') RETURNS uuid
  LANGUAGE sql
  RETURN t.must('salma', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', 'sale', 'party_id', t.party(customer), 'invoice_date', '2025-06-10',
    'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', price,
                                                  'tva_code', code, 'account_no', '7111'))) || more))::uuid;

CREATE FUNCTION t.buy(supplier text, number text, price numeric, more jsonb DEFAULT '{}') RETURNS uuid
  LANGUAGE sql
  RETURN t.must('salma', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', 'purchase', 'party_id', t.party(supplier), 'supplier_number', number, 'invoice_date', '2025-06-10',
    'items', jsonb_build_array(jsonb_build_object('description', 'Supplies', 'quantity', 1, 'unit_price', price,
                                                  'tva_code', 'T20', 'account_no', '6111'))) || more))::uuid;

-- Submits as Salma, validates as Kenza; returns the entry id.
CREATE FUNCTION t.post(i uuid) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := (SELECT x.draft_id FROM inv.invoice x WHERE x.id = i);
BEGIN
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('kenza', t.approve(d))::bigint;
END
$$;

-- A bank payment of `amount` on one invoice, posted.
CREATE FUNCTION t.pay(party text, i uuid, amount numeric) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := btrim(t.must('salma', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-1'', NULL, NULL, ''2025-06-20'', NULL, %L)',
                     t.party(party), jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', amount)), amount)), '"')::uuid;
BEGIN
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('kenza', t.approve(d))::bigint;
END
$$;

-- cmd.propose as `who`.
CREATE FUNCTION t.propose(action text, party text, amount text, on_date text DEFAULT NULL, cash boolean DEFAULT false,
                          code text DEFAULT NULL, who text DEFAULT 'salma') RETURNS t.result
  LANGUAGE sql
  RETURN t.run(who, format('SELECT cmd.propose(%L, %L, %L, %L, %L, %L)', action, party, amount, on_date, cash, code));

-- The candidate names of each reading: `Atlas: Atlas, Atlas 2 | Atlas 2: Atlas 2`.
CREATE FUNCTION t.readings(p text) RETURNS text
  LANGUAGE sql
  RETURN (SELECT string_agg(concat(r ->> 'party_text', ' ', r ->> 'amount', ': ',
                   (SELECT string_agg(c ->> 'name', ', ' ORDER BY n) FROM jsonb_array_elements(r -> 'party_candidates') WITH ORDINALITY y(c, n))),
                   ' | ' ORDER BY m)
            FROM jsonb_array_elements(p::jsonb -> 'readings') WITH ORDINALITY x(r, m));

-- The references cmd.payment_candidates gives, in order.
CREATE FUNCTION t.candidates(action text, party text, amount text) RETURNS text
  LANGUAGE sql
  RETURN t.must('salma', format('SELECT coalesce(string_agg(reference, '', '' ORDER BY n), ''none'') FROM cmd.payment_candidates(%L, %L, %L) WITH ORDINALITY x(id, reference, due_date, open_amount, n)',
                                action, t.party(party), amount));

-- cmd.search as `who`: `kind label` per hit.
CREATE FUNCTION t.search(who text, q text) RETURNS text
  LANGUAGE sql
  RETURN t.must(who, format('SELECT coalesce(string_agg(kind || '' '' || label, '' | ''), ''none'') FROM cmd.search(%L)', q));

-- ---------------------------------------------------------------- proposals

CREATE FUNCTION test."F10-1 paid gives a supplier payment proposal and writes nothing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before text;
  p json;
BEGIN
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Al Baraka', false);
  PERFORM t.run('salma', 'SELECT 1');  -- the caller's session exists before counting
  before := t.counts();
  p := t.must('salma', $q$SELECT cmd.propose('supplier_payment', 'Al Baraka', '2700', NULL, false, NULL)$q$)::json;
  RETURN NEXT is(p ->> 'template', 'SUPP_PAY', 'the template');
  RETURN NEXT is(p ->> 'amount', '2700.00', 'the amount, as decimal text');
  RETURN NEXT is(p ->> 'date', '2025-06-29', 'today when no date is typed');
  RETURN NEXT is(p -> 'readings' -> 0 -> 'party_candidates' -> 0 ->> 'name', 'Al Baraka', 'that party first');
  RETURN NEXT is(t.counts(), before, 'nothing written');
END $$;

CREATE FUNCTION test."F10-2 amounts read as G2 says"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,700.5')).code, 'SYNC-CMD-01', '2,700.5 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,700.50')).code, 'SYNC-CMD-01', '2,700.50 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,700')).code, 'SYNC-CMD-01', '2,700 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,7')).value::json ->> 'amount', '2.70', '2,7 read as 2,70');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2 700')).value::json ->> 'amount', '2700.00', '2 700 accepted');
END $$;

CREATE FUNCTION test."F10-3 an open purchase of the same amount is proposed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.post(t.buy('Atlas', 'P-61', 2250));
  RETURN NEXT is(t.candidates('supplier_payment', 'Atlas', '2700'), 'P-61', 'the purchase of 2 700,00, by its supplier number');
  RETURN NEXT is(t.candidates('supplier_payment', 'Atlas', '2 700,00'), 'P-61', 'the amount as typed');
  RETURN NEXT is(t.candidates('supplier_payment', 'Atlas', '2600'), 'none', 'another amount: none');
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
  RETURN NEXT is(t.must('salma', $q$SELECT string_agg(word || '=' || action, ' ' ORDER BY action, lang) FROM cmd.word$q$),
                 'fee=bank_fee frais=bank_fee received=customer_payment reçu=customer_payment invoice=sale_invoice facture=sale_invoice paid=supplier_payment payé=supplier_payment',
                 'each French word next to its English one');
END $$;

CREATE FUNCTION test."F10-6 a name matching two parties offers both"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Bennani Import', false), ('supplier', 'Bennani Export', false);
  RETURN NEXT is(t.readings((t.propose('supplier_payment', 'Bennani', '100')).value), 'Bennani 100.00: Bennani Export, Bennani Import',
                 'both, by score then name');
END $$;

CREATE FUNCTION test."F10-7 a name matching no party offers to create it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before text;
BEGIN
  PERFORM t.run('salma', 'SELECT 1');  -- the caller's session exists before counting
  before := t.counts();
  RETURN NEXT is(t.readings((t.propose('supplier_payment', 'Zzyzx Trading', '100')).value), 'Zzyzx Trading 100.00: ',
                 'no candidate: the browser offers the party form');
  RETURN NEXT is(t.counts(), before, 'no party inserted');
END $$;

CREATE FUNCTION test."F10-9 names are scored without granting ext to a user"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.readings((t.propose('supplier_payment', 'atlas', '1')).value), 'atlas 1.00: Atlas', 'the accountant gets scores');
  RETURN NEXT is((t.run('salma', $q$SELECT ext.similarity('a', 'b')$q$)).code, '42501', 'but cannot execute ext');
  RETURN NEXT is((t.run('kenza', $q$SELECT cmd.name_score('a', 'b')$q$)).code, '42501', 'a finance manager cannot score');
  RETURN NEXT is((t.run('salma', $q$SELECT cmd.name_score('a', 'b')$q$, 'finance_manager')).code, '42501', 'nor reach it with another role');
  RETURN NEXT is_empty($q$
    SELECT r.rolname, p.oid::regprocedure FROM pg_proc p, pg_roles r
     WHERE p.pronamespace = 'ext'::regnamespace
       AND r.rolname IN ('accountant', 'finance_manager', 'auditor', 'sysadmin', 'sync_backup')
       AND has_function_privilege(r.oid, p.oid, 'EXECUTE')$q$, 'no user role executes ext');
  RETURN NEXT ok((SELECT p.prosecdef FROM pg_proc p WHERE p.oid = 'cmd.name_score(text, text)'::regprocedure)
                 AND (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'cmd'::regnamespace AND p.prosecdef) = 1,
                 'name_score is the only definer');
END $$;

-- ---------------------------------------------------------------- search

CREATE FUNCTION test."F10-10 search finds every status and keeps duplicates apart"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s uuid := t.sale('Acme', 1000);
  c bigint;
BEGIN
  PERFORM t.post(s);
  PERFORM t.pay('Acme', s, 1200);
  RETURN NEXT is(t.search('omar', 'FAC-2025-0001'), 'invoice FAC-2025-0001', 'a paid sale');
  RETURN NEXT matches(t.must('omar', $q$SELECT detail FROM cmd.search('FAC-2025-0001')$q$), 'paid$', 'shown as paid');

  c := t.post(t.buy('Atlas', 'P-99', 100));
  PERFORM t.reversed(c);
  RETURN NEXT is(t.search('omar', 'P-99'), 'invoice P-99', 'a cancelled purchase');
  RETURN NEXT matches(t.must('omar', $q$SELECT detail FROM cmd.search('P-99')$q$), 'cancelled$', 'shown as cancelled');

  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Tazi', false);
  PERFORM t.post(t.buy('Atlas', 'P-42', 100));
  PERFORM t.post(t.buy('Tazi', 'P-42', 100));
  RETURN NEXT is(t.must('omar', $q$SELECT string_agg(label || ' ' || split_part(detail, ' · ', 1), ', ' ORDER BY detail) FROM cmd.search('P-42')$q$),
                 'P-42 Atlas, P-42 Tazi', 'two suppliers, two hits with their party');

  RETURN NEXT is(t.must('omar', $q$SELECT count(DISTINCT id) || ' ' || count(*) FROM cmd.search('ACH') WHERE kind = 'entry'$q$),
                 (SELECT least(count(*), 5) || ' ' || least(count(*), 5) FROM core.entry e WHERE e.ref ILIKE '%ach%'),
                 'entries found by part of their ref, each its own hit, at most 5');
  RETURN NEXT matches(t.must('omar', $q$SELECT detail FROM cmd.search('ACH') WHERE kind = 'entry' LIMIT 1$q$), '^2025 · ', 'with their year');

  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('supplier', 'Numa', true, '000613100000029');
  RETURN NEXT is(t.search('omar', '6131'), 'party Numa | account 6131 ' || (SELECT a.label FROM core.account a WHERE a.number = '6131'),
                 'an ICE and an account with the same digits, each under its kind');
END $$;

-- ---------------------------------------------------------------- payments

CREATE FUNCTION test."F10-11 no equal invoice: no suggestion, never an empty allocation"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s uuid := t.sale('Acme', 833.33);
BEGIN
  PERFORM t.post(s);
  RETURN NEXT is(t.v(s), '1000.00', 'one sale of 1 000,00 open');
  RETURN NEXT is(t.candidates('customer_payment', 'Acme', '300'), 'none', 'received Acme 300: no candidate');
  RETURN NEXT is((t.run('salma', format('SELECT inv.payment_draft(%L, ''[]'', ''transfer'', ''VIR-1'', NULL, NULL, NULL, NULL, 300)', t.party('Acme')))).code,
                 '22023', 'an empty allocation is refused, so the bar never sends one');
  PERFORM t.pay('Acme', s, 300);
  RETURN NEXT is(t.v(s), '700.00', '300,00 chosen in the form leaves 700,00');
END $$;

CREATE FUNCTION t.v(i uuid) RETURNS text
  LANGUAGE sql
  RETURN t.must('salma', format('SELECT open_amount FROM inv.v_invoice WHERE id = %L', i));

CREATE FUNCTION test."F10-12 a payment is only offered invoices of its own side"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p7 uuid;
  e  bigint;
  pd uuid;
BEGIN
  UPDATE core.party SET kind = 'both' WHERE name = 'Atlas';
  p7 := t.buy('Atlas', 'P-7', 2500, '{"due_date": "2025-06-20"}');
  PERFORM t.post(p7);
  PERFORM t.pay('Atlas', p7, 300);
  PERFORM t.post(t.sale('Atlas', 2250, '{"due_date": "2025-07-15"}'));
  RETURN NEXT is(t.candidates('supplier_payment', 'Atlas', '2700'), 'P-7', 'paid: the purchase with 2 700,00 open');
  RETURN NEXT is(t.candidates('customer_payment', 'Atlas', '2700'), 'FAC-2025-0001', 'received: the sale');

  PERFORM t.buy('Atlas', 'P-UNPOSTED', 2250);
  pd := t.buy('Atlas', 'P-PAID', 2250);
  PERFORM t.post(pd);
  PERFORM t.pay('Atlas', pd, 2700);
  e := t.post(t.buy('Atlas', 'P-REV', 2250));
  pd := t.must('salma', format('SELECT core.entry_reverse(%s)', e))::uuid;
  RETURN NEXT is(t.candidates('supplier_payment', 'Atlas', '2700'), 'P-7', 'never an unposted, paid or reversal-requested invoice');
END $$;

CREATE FUNCTION test."F10-13 equal invoices are all listed and a stale choice is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p11 uuid := t.buy('Atlas', 'P-11', 2250, '{"due_date": "2025-07-01"}');
  p12 uuid := t.buy('Atlas', 'P-12', 2250, '{"due_date": "2025-07-05"}');
BEGIN
  PERFORM t.post(p12);
  PERFORM t.post(p11);
  RETURN NEXT is(t.candidates('supplier_payment', 'Atlas', '2700'), 'P-11, P-12', 'both, by due date');
  PERFORM t.pay('Atlas', p11, 300);
  RETURN NEXT is((t.run('salma', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-2'', NULL, NULL, NULL, NULL, 2700)', t.party('Atlas'),
                   jsonb_build_array(jsonb_build_object('invoice_id', p11, 'amount', 2700))))).code,
                 'SYNC-INV-09', 'the confirmed P-11 at 2 700,00 is refused, never moved to P-12');
  RETURN NEXT is(t.candidates('supplier_payment', 'Atlas', '2700'), 'P-12', 'a fresh search shows the change');
END $$;

-- ---------------------------------------------------------------- invoice and fee hand-off

CREATE FUNCTION test."F10-15 the sale form gets the code and the amount as HT"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p json := t.must('salma', $q$SELECT cmd.propose('sale_invoice', 'Acme', '1000', NULL, false, 't20')$q$)::json;
BEGIN
  RETURN NEXT is(p ->> 'code', 'T20', 'the code reaches the form');
  RETURN NEXT ok(p ->> 'template' IS NULL, 'the form, not a template, makes the sale');
  RETURN NEXT is(t.must('salma', format('SELECT ttc FROM inv.v_invoice WHERE id = %L', t.sale('Acme', (p ->> 'amount')::numeric))), '1200.00', 'T20: TTC 1 200,00');
  RETURN NEXT is(t.must('salma', format('SELECT ttc FROM inv.v_invoice WHERE id = %L', t.sale('Acme', 1000, code => 'T10'))), '1100.00', 'T10: TTC 1 100,00');
  UPDATE core.tva_code SET active = false WHERE code = 'T10';
  RETURN NEXT is((t.propose('sale_invoice', 'Acme', '1000', code => 'T10')).code, 'SYNC-CMD-04', 'a deactivated code is not a code');
END $$;

CREATE FUNCTION test."F10-16 a fee goes through the template with its TVA"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  params jsonb := '{"date": "2025-06-29", "journal": "BQ", "piece_ref": "BF-29", "items": [{"ht": "100.00", "tva_code": "T10"}]}';
  d uuid;
BEGIN
  RETURN NEXT is((t.propose('bank_fee', NULL, '100')).value::json ->> 'template', 'BANK_FEE', 'the fee template');
  RETURN NEXT is((t.preview(params, 'BANK_FEE')).value, '6147 T10 D 100.00 | 34552 T10 D 10.00 | 5141 C 110.00', 'preview: 110,00 from the bank');
  d := t.must('salma', format('SELECT core.draft_from_template(''BANK_FEE'', %L)', params))::uuid;
  RETURN NEXT is(t.must('salma', format('SELECT string_agg(account_no || '' '' || (debit + credit), '' | '' ORDER BY line_no) FROM core.draft_line WHERE draft_id = %L', d)),
                 '6147 100.00 | 34552 10.00 | 5141 110.00', 'saved with the same parameters, the same lines');

  PERFORM t.close_upto('2025-05-31');
  params := params || '{"date": "2025-05-31", "piece_ref": "BF-31"}';
  d := t.must('salma', format('SELECT core.draft_from_template(''BANK_FEE'', %L)', params))::uuid;
  RETURN NEXT is(t.must('salma', format('SELECT status FROM core.draft_entry WHERE id = %L', d)), 'draft', 'a closed month still saves a draft');
  RETURN NEXT matches((SELECT r.code || ' ' || r.detail FROM t.run('salma', format('SELECT core.draft_submit(%L)', d)) r), 'SYNC-ECR-06',
                      'its submit lists SYNC-ECR-06');
END $$;

-- ---------------------------------------------------------------- parties, grammar, dates, roles

CREATE FUNCTION test."F10-17 only active parties of the action's side"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  UPDATE core.party SET kind = 'customer' WHERE name = 'Atlas';
  INSERT INTO core.party (kind, name, is_professional, active) VALUES ('supplier', 'Atlas', false, false);
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Atlas Nord', false), ('supplier', 'Atlas Sud', false), ('supplier', 'Atlas Est', false);
  RETURN NEXT is(t.readings((t.propose('supplier_payment', 'Atlas', '2700')).value), 'Atlas 2700.00: Atlas Est, Atlas Sud, Atlas Nord',
                 'the three suppliers, by score then name');
  RETURN NEXT is((t.propose('bank_fee', 'Atlas', '100')).code, 'SYNC-CMD-04', 'a fee takes no party');
  RETURN NEXT is((t.propose('bank_fee', NULL, '100')).value::json ->> 'readings', '[]', 'nor offers one');
END $$;

CREATE FUNCTION test."F10-18 two readings of a spaced amount"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(t.readings((t.propose('supplier_payment', 'Atlas', '2 700')).value), 'Atlas 2700.00: Atlas', 'no party Atlas 2: one reading');
  INSERT INTO core.party (kind, name, is_professional) VALUES ('supplier', 'Atlas 2', false);
  RETURN NEXT is(t.readings((t.propose('supplier_payment', 'Atlas', '2 700')).value),
                 'Atlas 2700.00: Atlas, Atlas 2 | Atlas 2 700.00: Atlas 2, Atlas', 'Atlas 2 exists: both readings');
END $$;

CREATE FUNCTION test."F10-19 a direct call meets the same contract"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,700')).code, 'SYNC-CMD-01', '2,700 refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '2,7')).value::json ->> 'amount', '2.70', '2,7 is 2.70');
  RETURN NEXT is((t.propose('bank_fee', NULL, '0')).code, 'SYNC-CMD-01', 'zero refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1,234')).code, 'SYNC-CMD-01', 'three decimals refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1000000000000')).code, 'SYNC-CMD-01', 'beyond numeric(14,2) refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '999 999 999 999,99')).value::json ->> 'amount', '999999999999.99', 'the largest amount');
  RETURN NEXT is((t.propose('bank_fee', 'X', '100')).code, 'SYNC-CMD-04', 'a fee with a party refused');
  RETURN NEXT is((t.propose('bank_fee', NULL, '100', cash => true)).code, 'SYNC-CMD-04', 'a fee in cash refused');
  RETURN NEXT is((t.propose('supplier_payment', NULL, '100')).code, 'SYNC-CMD-04', 'a payment with no party refused');
  RETURN NEXT is((t.propose('refund', 'Atlas', '100')).code, 'SYNC-CMD-04', 'an unknown action refused');
  RETURN NEXT is((t.propose('customer_payment', 'Acme', '700', cash => true)).value::json ->> 'template', 'CUST_PAY_CASH', 'a cash receipt');
END $$;

CREATE FUNCTION test."F10-20 dates resolve from the demo date"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', 'yesterday')).value::json ->> 'date', '2025-06-28', 'yesterday from 29/06/2025');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', '28/06/2025')).value::json ->> 'date', '2025-06-28', 'dd/mm/yyyy as typed');
  UPDATE core.company SET demo_today = '2026-01-05';
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', '31/12')).value::json ->> 'date', '2025-12-31', '31/12 on 05/01/2026: the one just past');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', '05/01')).value::json ->> 'date', '2026-01-05', 'today itself');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', '31/02')).code, 'SYNC-CMD-03', '31/02 does not exist');
  RETURN NEXT is((t.propose('bank_fee', NULL, '1', 'soon')).code, 'SYNC-CMD-03', 'nor does a word');
END $$;

CREATE FUNCTION test."F10-21 each caller gets only its part"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.propose('supplier_payment', 'Atlas', '2700', who => 'kenza')).code, '42501', 'a finance manager gets no proposal');
  RETURN NEXT is(t.search('kenza', 'paid Atlas 2700'), 'none', 'their command is searched as text');
  RETURN NEXT is((t.run('ilyas', $q$SELECT * FROM cmd.search('Atlas')$q$)).code, '42501', 'a sysadmin makes no books call');
  RETURN NEXT is((t.run('anon', $q$SELECT * FROM cmd.search('Atlas')$q$)).code, '42501', 'nor does a signed-out session');
  RETURN NEXT is((t.run('kenza', $q$SELECT count(*) FROM cmd.word$q$)).code, '42501', 'words are the accountant''s');
  RETURN NEXT is((t.run('salma', $q$UPDATE cmd.word SET action = 'bank_fee'$q$)).code, '42501', 'and written by migrations only');
  RETURN NEXT ok((SELECT c.relrowsecurity AND c.relforcerowsecurity FROM pg_class c WHERE c.oid = 'cmd.word'::regclass), 'row security forced');
  RETURN NEXT set_eq($q$
    SELECT p.proname || ' ' || string_agg(r.rolname, ',' ORDER BY r.rolname)
      FROM pg_proc p, aclexplode(p.proacl) a JOIN pg_roles r ON r.oid = a.grantee
     WHERE p.pronamespace = 'cmd'::regnamespace AND r.rolname <> 'sync_cmd'
     GROUP BY p.oid, p.proname$q$,
    ARRAY['propose accountant', 'payment_candidates accountant', 'name_score accountant', 'party_candidates accountant',
          'amount accountant', 'day accountant', 'raise accountant,auditor,finance_manager', 'search accountant,auditor,finance_manager'],
    'each function has exactly its callers, never PUBLIC');
END $$;
