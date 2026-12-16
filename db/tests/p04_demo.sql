-- The demo, end to end in the database (platform/tests-ci.md): the nine steps of P4.4–P4.12, each made of the calls
-- its users make, in the order the demo shows them. One test, so each step starts from what the steps before it left.
-- The screens of the same steps are Playwright's ([P4-2]).

-- ---------------------------------------------------------------- helpers of this file

CREATE FUNCTION t.today(d date) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.company SET demo_today = d;
END;

-- Submits a draft as Salma and validates it as Kenza; the entry id.
CREATE FUNCTION t.post_draft(d uuid) RETURNS bigint
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('kenza', t.approve(d))::bigint;
END
$$;

-- An entry written by hand by Salma and validated by Kenza: lines [[account, debit, credit, party name]].
CREATE FUNCTION t.hand(on_date date, lines jsonb, journal text DEFAULT 'OD', piece text DEFAULT 'H-1') RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''By hand'', %L) RETURNING id',
    journal, on_date, piece));
BEGIN
  PERFORM t.must('salma', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, party_id) SELECT %L, n, l ->> 0, (l ->> 1)::numeric, (l ->> 2)::numeric, (l ->> 3)::uuid FROM jsonb_array_elements(%L) WITH ORDINALITY x(l, n)',
    d, (SELECT jsonb_agg(CASE WHEN l ->> 3 IS NULL THEN l ELSE jsonb_set(l, '{3}', to_jsonb(t.party(l ->> 3))) END ORDER BY n)
          FROM jsonb_array_elements(lines) WITH ORDINALITY x(l, n))));
  RETURN t.post_draft(d);
END
$$;

-- Ticks every active month item of the month of `day`, as Salma.
CREATE FUNCTION t.tick_month(day date) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  c text;
BEGIN
  FOR c IN SELECT i.code FROM close.checklist_item i WHERE i.active AND i.scope = 'month' ORDER BY i.code LOOP
    PERFORM t.must('salma', format('SELECT close.tick_set(%L, %s, true, ''done'')', c, t.month(day)));
  END LOOP;
END
$$;

-- The close blockers of the month of `day`, read as Kenza: '' when there is none.
CREATE FUNCTION t.blockers(day date) RETURNS text
  LANGUAGE sql
  RETURN t.must('kenza', format('SELECT coalesce(array_to_string(core.period_blockers(%s), '' | ''), '''')', t.month(day)));

CREATE FUNCTION t.ln(on_date date, amount numeric, label text, ref text DEFAULT NULL) RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  RETURN jsonb_strip_nulls(jsonb_build_object('op_date', on_date, 'amount', amount, 'label', label, 'ref', ref));

-- Imports a statement of 5141 as Salma; its id.
CREATE FUNCTION t.stmt(date_from date, date_to date, opening numeric, closing numeric, lines jsonb) RETURNS bigint
  LANGUAGE sql
  RETURN (t.must('salma', format('SELECT bank.statement_import(''5141'', %s, %L, sha256(%L::bytea), %L, %L, %s, %s, %L)',
            (SELECT min(p.id) FROM bank.import_profile p WHERE p.account_no = '5141'), 'releve-' || date_from || '.csv',
            date_from::text, date_from, date_to, opening, closing, lines))::json ->> 'statement_id')::bigint;

CREATE FUNCTION t.sl(stmt bigint, n int) RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT l.id FROM bank.statement_line l WHERE l.statement_id = stmt AND l.line_no = n);

-- The 5141 line of an entry.
CREATE FUNCTION t.bl(e bigint) RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT l.id FROM core.entry_line l WHERE l.entry_id = e AND l.account_no = '5141');

CREATE FUNCTION t.match(statement_line bigint, entry bigint) RETURNS bigint
  LANGUAGE sql
  RETURN t.must('salma', format('SELECT bank.match(ARRAY[%s]::bigint[], ARRAY[%s]::bigint[], NULL)', statement_line, t.bl(entry)))::bigint;

-- Prepares the return of a month as Salma; its settlement draft, submitted by her, is validated by Kenza.
CREATE FUNCTION t.declare(period_from date) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  r uuid := (t.must('salma', format('SELECT tva.prepare(%L, %L)', period_from,
               (date_trunc('month', period_from) + interval '1 month - 1 day')::date))::json ->> 'return_id')::uuid;
  d uuid := (SELECT x.draft_id FROM tva.return x WHERE x.id = r);
BEGIN
  IF d IS NOT NULL AND NOT EXISTS (SELECT 1 FROM tva.lock k WHERE k.return_id = r) THEN
    PERFORM t.post_draft(d);
  END IF;
  RETURN r;
END
$$;

-- One column of a row of a view or function, read as `who`.
CREATE FUNCTION t.read(who text, query text) RETURNS text
  LANGUAGE sql
  RETURN t.must(who, query);

-- The bank and TVA close checks of the month of `day`, read as Omar: 'bank_matched true, tva_filed false'.
CREATE FUNCTION t.track(day date) RETURNS text
  LANGUAGE sql
  RETURN t.must('omar', format($q$SELECT string_agg(code || ' ' || ok, ', ' ORDER BY code) FROM close.month_track(%s)
                                   WHERE code IN ('bank_matched', 'tva_filed')$q$, t.month(day)));

-- ---------------------------------------------------------------- the test

CREATE FUNCTION test."P4-3 the nine demo steps run end to end in the database"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y25      int := (SELECT y.id FROM core.fiscal_year y WHERE y.label = '2025');
  r        t.result;
  k        jsonb;
  doc      uuid;
  pur      uuid;
  pur_e    bigint;
  late_pur uuid;
  sale     uuid;
  sale_e   bigint;
  wrong_e  bigint;
  rev_d    uuid;
  rev_e    bigint;
  cpay_e   bigint;
  spay_e   bigint;
  fee_d    uuid;
  fee_e    bigint;
  fee2_d   uuid;
  fee2_e   bigint;
  may_st   bigint;
  jun_st   bigint;
  ret      uuid;
  tpay_e   bigint;
  stamp    jsonb;
  n_audit  bigint;
  m        date;
  y26      int;
  an       uuid;
  an_e     bigint;
  aged     text;
  acme_e   bigint;
  inv_json jsonb;
  stray    uuid;
BEGIN
  -- ------------------------------------------------------------ what the loader leaves (C14.2: through the users' calls)
  PERFORM t.must('kenza', $q$SELECT core.company_update('{"name": "Sync Demo SARL", "legal_form": "SARL", "address": "12 Rue Atlas",
    "city": "Casablanca", "ice": "000000000000291", "if_number": "1234567", "rc_number": "89012", "capital": 76000}')$q$);
  PERFORM t.must('salma', $q$INSERT INTO core.party (kind, name, is_professional, ice, address, city)
    VALUES ('customer', 'Acme', true, '000000000000388', '5 Bd Anfa', 'Casablanca')$q$);
  PERFORM t.must('kenza', $q$SELECT close.item_set('cash_counted', 'Cash counted', 'month', true)$q$);
  PERFORM t.must('kenza', $q$SELECT close.item_set('payroll_booked', 'Payroll booked', 'month', true)$q$);
  PERFORM t.must('kenza', format('SELECT bank.account_set(''5141'', ''BQ'', ''BMCE'', %L, true)',
                                 '0117800000123456789012' || lpad((97 - ('0117800000123456789012'::numeric * 100) % 97)::text, 2, '0')));
  PERFORM t.must('kenza', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object(
    'account_no', '5141', 'name', 'BMCE CSV', 'delimiter', ';', 'encoding', 'windows-1252', 'date_format', 'dd/mm/yyyy',
    'decimal_sep', ',', 'header_rows', 1, 'col_date', 1, 'col_label', 2, 'col_ref', 3, 'col_debit', 4, 'col_credit', 5)));
  -- The opening balances of a first year are an ordinary entry: the AN journal is the system's (C5.12, F8.13).
  PERFORM t.hand('2025-01-01', '[["2340", 60000, 0], ["3111", 14000, 0], ["5161", 2000, 0], ["1111", 0, 76000]]', 'OD', 'OUV-2025');
  -- January to April closed; May has ended and is the month the demo works on; today is 29/06/2025 (setup).
  FOR m IN SELECT p.starts_on FROM core.period p WHERE p.fiscal_year_id = y25 AND p.starts_on < '2025-05-01' ORDER BY p.starts_on LOOP
    PERFORM t.tick_month(m);
    PERFORM t.must('kenza', t.close(m));
  END LOOP;
  RETURN NEXT is((SELECT count(*) FROM core.period p WHERE p.status = 'closed'), 4::bigint, 'loader: January to April closed');

  -- ------------------------------------------------------------ step 1: the sysadmin (P4.4)
  PERFORM t.password('kenza', 'right password');
  FOR i IN 1..5 LOOP
    PERFORM t.run('anon', t.login('kenza', 'wrong password', '10.0.0.7'));
  END LOOP;
  RETURN NEXT is((t.run('anon', t.login('kenza', 'right password', '10.0.0.7'))).code, 'SYNC-AUTH-02',
                 'step 1: five wrong passwords from 10.0.0.7 lock Kenza''s sign-in there, the right one too');
  INSERT INTO ops.job_run (job, started_at, finished_at, status, detail) VALUES
    ('backup', now() - interval '2 days', now() - interval '2 days' + interval '3 minutes', 'ok', '{"size": 1}'),
    ('backup', now() - interval '1 day', now() - interval '1 day' + interval '3 minutes', 'failed', '{}'),
    ('integrity', now() - interval '20 hours', now() - interval '19 hours', 'ok',
     jsonb_build_object('heads', t.must('sync_ops', 'SELECT jsonb_agg(to_jsonb(v)) FROM core.verify_integrity() v')::jsonb));
  RETURN NEXT is(t.read('ilyas', $q$SELECT count(*) FILTER (WHERE suspicious) || ' ' || count(*) FILTER (WHERE event = 'login_lock')
                                    FROM core.v_security_log WHERE user_email = 'kenza@sync.test'$q$),
                 '4 1', 'step 1: the security log flags the failures from the third on, and the lock');
  k := t.read('ilyas', 'SELECT home.admin_summary()')::jsonb;
  RETURN NEXT is(k ->> 'failed_sign_ins', '6', 'step 1: the sysadmin home counts six failed sign-ins, as the security log does');
  RETURN NEXT is(k ->> 'locks', '1', 'step 1: and one lock');
  RETURN NEXT is(k -> 'backup' ->> 'status', 'failed', 'step 1: the last backup failed');
  RETURN NEXT ok(k -> 'backup' ->> 'last_ok_at' IS NOT NULL, 'step 1: with the success before it');
  RETURN NEXT is(k -> 'integrity' ->> 'ok', 'true', 'step 1: integrity ok, and nothing else of the books');
  RETURN NEXT is((t.run('ilyas', 'SELECT count(*) FROM core.entry')).code, '42501', 'step 1: the sysadmin reads no book');
  RETURN NEXT is((t.run('ilyas', 'SELECT count(*) FROM ops.v_tech_log')).code, NULL, 'step 1: and reads the technical logs');
  r := t.run('anon', t.login('kenza', 'right password', '10.0.0.1'));
  RETURN NEXT is(r.code, NULL, 'step 1: from her own address Kenza signs in, so step 2 can go on');
  RETURN NEXT is(t.read('ilyas', $q$SELECT count(*) FROM core.v_security_log WHERE user_email = 'kenza@sync.test' AND event = 'login_success'$q$),
                 '1', 'step 1: and the security log shows it');

  -- ------------------------------------------------------------ step 2: a supplier invoice from the Inbox (P4.5)
  doc := t.must('salma', t.upload($b$'\x255044462d312e340a25e2e3cfd30a'::bytea$b$, 'atlas-ft-0507.pdf'))::uuid;
  RETURN NEXT is(t.read('salma', format('SELECT state FROM inbox.v_item WHERE document_id = %L', doc)), 'new',
                 'step 2: the upload is a new Inbox item');
  inv_json := jsonb_build_object('kind', 'purchase', 'party_id', t.party('Atlas'), 'supplier_number', 'FT-507', 'invoice_date', '2025-05-07',
                'items', jsonb_build_array(jsonb_build_object('description', 'Marchandises', 'quantity', 10, 'unit_price', 225,
                                                              'tva_code', 'T20', 'account_no', '6111')));
  pur := t.must('salma', format('SELECT invoice_id FROM inbox.make_invoice(%L, %L)', doc, inv_json))::uuid;
  RETURN NEXT is(t.read('salma', format('SELECT state FROM inbox.v_item WHERE document_id = %L', doc)), 'drafted',
                 'step 2: the item is drafted');
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', (SELECT i.draft_id FROM inv.invoice i WHERE i.id = pur)));
  RETURN NEXT is((t.run('salma', t.approve((SELECT i.draft_id FROM inv.invoice i WHERE i.id = pur)))).code, '42501',
                 'step 2: the accountant cannot validate');
  PERFORM t.must('kenza', format('SELECT core.draft_reject(%L, %s, %L)', (SELECT i.draft_id FROM inv.invoice i WHERE i.id = pur),
                                 (SELECT d.version FROM inv.invoice i JOIN core.draft_entry d ON d.id = i.draft_id WHERE i.id = pur),
                                 'The supplier number is FT-0507'));
  PERFORM t.must('salma', format('SELECT inv.invoice_update(%L, %s, %L)', pur,
                                 (SELECT d.version FROM inv.invoice i JOIN core.draft_entry d ON d.id = i.draft_id WHERE i.id = pur),
                                 inv_json || '{"supplier_number": "FT-0507"}'));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', (SELECT i.draft_id FROM inv.invoice i WHERE i.id = pur)));
  pur_e := t.must('kenza', t.approve((SELECT i.draft_id FROM inv.invoice i WHERE i.id = pur)))::bigint;
  RETURN NEXT is(t.read('omar', format('SELECT concat_ws('' '', ref, maker, checker, document_id = %L) FROM core.v_entry WHERE id = %s', doc, pur_e)),
                 'ACH-0001 Salma Kenza t', 'step 2: posted, made by Salma, validated by Kenza, with its document');
  RETURN NEXT is(t.read('salma', format('SELECT state FROM inbox.v_item WHERE document_id = %L', doc)), 'posted',
                 'step 2: the item is posted');
  RETURN NEXT is(t.read('salma', format('SELECT concat_ws(''/'', ht, tva, ttc, status) FROM inv.v_invoice WHERE id = %L', pur)),
                 '2250.00/450.00/2700.00/open', 'step 2: the invoice is open for its TTC');

  -- ------------------------------------------------------------ step 3: a mistake fixed by reversal (P4.6)
  wrong_e := t.hand('2025-06-12', '[["6131", 1000, 0], ["4411", 0, 1000, "Atlas"]]', 'OD', 'FT-0507');
  rev_d := t.must('salma', format('SELECT core.entry_reverse(%s)', wrong_e))::uuid;
  rev_e := t.post_draft(rev_d);
  RETURN NEXT is(t.read('omar', format('SELECT concat_ws('' '', status, reversed_by_ref) FROM core.v_entry WHERE id = %s', wrong_e)),
                 'reversed OD-0003', 'step 3: the wrong entry is reversed by its mirror');
  RETURN NEXT is((SELECT e.entry_date FROM core.entry e WHERE e.id = rev_e), '2025-06-29'::date, 'step 3: dated today');
  RETURN NEXT is(t.read('omar', $q$SELECT closing FROM core.trial_balance('2025-01-01', '2025-06-29') WHERE account_no = '6131'$q$),
                 '0.00', 'step 3: rent is back to nothing');
  RETURN NEXT is(t.read('salma', format('SELECT count(*) FROM inv.v_open_item WHERE entry_id IN (%s, %s)', wrong_e, rev_e)), '0',
                 'step 3: neither is an open item');

  -- ------------------------------------------------------------ step 4: a customer invoice, its payment, the aged balance (P4.7)
  sale := t.must('salma', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
            'kind', 'sale', 'party_id', t.party('Acme'), 'invoice_date', '2025-05-12',
            'items', jsonb_build_array(jsonb_build_object('description', 'Conseil', 'quantity', 1, 'unit_price', 6000,
                                                          'tva_code', 'T20', 'account_no', '7111')))))::uuid;
  sale_e := t.post_draft((SELECT i.draft_id FROM inv.invoice i WHERE i.id = sale));
  RETURN NEXT is(t.read('salma', format('SELECT concat_ws(''/'', number, ttc, status, due_date) FROM inv.v_invoice WHERE id = %L', sale)),
                 'FAC-2025-0001/7200.00/open/2025-07-11', 'step 4: numbered at validation, due after the 60 days of Acme');
  cpay_e := t.post_draft(t.must('salma', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-0520'', NULL, NULL, ''2025-05-20'', ''BQ'', 4800)',
              t.party('Acme'), jsonb_build_array(jsonb_build_object('invoice_id', sale, 'amount', 4800))))::uuid);
  spay_e := t.post_draft(t.must('salma', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-0525'', NULL, NULL, ''2025-05-25'', ''BQ'')',
              t.party('Atlas'), jsonb_build_array(jsonb_build_object('invoice_id', pur))))::uuid);
  RETURN NEXT is(t.read('salma', format('SELECT concat_ws(''/'', status, open_amount) FROM inv.v_invoice WHERE id = %L', sale)),
                 'partly_paid/2400.00', 'step 4: the sale is partly paid');
  RETURN NEXT is(t.read('salma', format('SELECT concat_ws(''/'', status, open_amount) FROM inv.v_invoice WHERE id = %L', pur)),
                 'paid/0.00', 'step 4: the purchase is paid');
  aged := t.read('omar', $q$SELECT string_agg(concat_ws(' ', party_name, not_due, d1_30, total), ', ') FROM inv.aged_balance('2025-06-29', 'customers')$q$);
  RETURN NEXT is(aged, 'Acme 2400.00 0 2400.00', 'step 4: Acme owes 2 400,00, not yet due');
  RETURN NEXT is(t.read('omar', format('SELECT balance FROM core.party_balance(%L, ''2025-06-29'') WHERE account_no = ''3421''', t.party('Acme'))),
                 '2400.00', 'step 4: equal to its balance on 3421');
  RETURN NEXT is(t.read('salma', format($q$SELECT string_agg(reference, ', ') FROM cmd.payment_candidates('customer_payment', %L, '2 400')$q$,
                                        t.party('Acme'))),
                 'FAC-2025-0001', 'step 4: the command bar offers that invoice for 2 400');

  -- ------------------------------------------------------------ step 5: May's statement, then its TVA return validated and locked (P4.8)
  may_st := t.stmt('2025-05-01', '2025-05-31', 0, 2056, jsonb_build_array(
              t.ln('2025-05-20', 4800, 'VIR ACME', 'VIR-0520'), t.ln('2025-05-26', -2700, 'VIR ATLAS', 'VIR-0525'),
              t.ln('2025-05-30', -22, 'FRAIS VIREMENTS', 'FR-0530'), t.ln('2025-05-31', -22, 'FRAIS TENUE', 'FR-0531')));
  PERFORM t.match(t.sl(may_st, 1), cpay_e);
  PERFORM t.match(t.sl(may_st, 2), spay_e);
  fee_d := t.must('salma', format('SELECT bank.draft_from_line(%s, ''BANK_FEE'', %L)', t.sl(may_st, 3),
             '{"items": [{"ht": 20, "tva_code": "T10"}]}'))::uuid;
  fee_e := t.post_draft(fee_d);
  RETURN NEXT is(t.track('2025-05-31'), 'bank_matched false, tva_filed true', 'step 5: a statement line still unmatched blocks May');
  ret := (t.must('salma', $q$SELECT tva.prepare('2025-05-01', '2025-05-31')$q$)::json ->> 'return_id')::uuid;
  RETURN NEXT is(t.track('2025-05-31'), 'bank_matched false, tva_filed false', 'step 5: and so does the return being prepared');
  RETURN NEXT is(t.read('salma', format('SELECT concat_ws(''/'', collected, deductible_goods, due, status) FROM tva.v_return WHERE id = %L', ret)),
                 '800.00/452.00/348.00/preparing', 'step 5: collected on the 4 800,00 received, deducted on the 2 700,00 paid and the fee');
  PERFORM t.post_draft((SELECT x.draft_id FROM tva.return x WHERE x.id = ret));
  RETURN NEXT is(t.read('salma', format('SELECT status FROM tva.v_return WHERE id = %L', ret)), 'validated', 'step 5: validated');
  RETURN NEXT is((SELECT count(*) FROM tva.lock k WHERE k.return_id = ret), 1::bigint, 'step 5: and locked');
  RETURN NEXT is(t.track('2025-05-31'), 'bank_matched false, tva_filed true', 'step 5: the validated return no longer blocks May');
  -- The second fee of May is booked after the lock: its May date is walled, the first open day after the lock is not.
  fee2_d := t.must('salma', format('SELECT bank.draft_from_line(%s, ''BANK_FEE'', %L)', t.sl(may_st, 4),
              '{"items": [{"ht": 20, "tva_code": "T10"}]}'))::uuid;
  r := t.run('salma', format('SELECT core.draft_submit(%L)', fee2_d));
  RETURN NEXT is(r.code || ' ' || (r.message LIKE '%SYNC-TVA-01%'), 'SYNC-ECR-15 true', 'step 5: a fee dated in the declared May does not submit');
  PERFORM t.must('salma', format('UPDATE core.draft_entry SET entry_date = %L WHERE id = %L', '2025-06-01', fee2_d));
  fee2_e := t.post_draft(fee2_d);
  RETURN NEXT is(t.read('salma', format('SELECT count(*) FROM bank.match_member m JOIN core.entry_line l ON l.id = m.entry_line_id WHERE l.entry_id = %s', fee2_e)),
                 '1', 'step 5: dated 01/06, it posts and matches May''s statement line');
  RETURN NEXT is(t.track('2025-05-31'), 'bank_matched true, tva_filed true', 'step 5: and with its last line matched, nor does the statement');
  late_pur := t.must('salma', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
                'kind', 'purchase', 'party_id', t.party('Atlas'), 'supplier_number', 'FT-0528', 'invoice_date', '2025-05-28',
                'items', jsonb_build_array(jsonb_build_object('description', 'Emballages', 'quantity', 1, 'unit_price', 1000,
                                                              'tva_code', 'T20', 'account_no', '6111')))))::uuid;
  RETURN NEXT is((SELECT i.posting_date FROM inv.invoice i WHERE i.id = late_pur), '2025-06-01'::date,
                 'step 5: an invoice of 28/05 entered now posts on the first day after the lock');
  PERFORM t.post_draft((SELECT i.draft_id FROM inv.invoice i WHERE i.id = late_pur));
  PERFORM t.must('salma', format('SELECT tva.record_filing(%L, ''2025-06-20'', ''SIMPL-2025-05'')', ret));
  tpay_e := t.post_draft(t.must('salma', format('SELECT tva.payment_draft(%L, ''BQ'')', ret))::uuid);
  RETURN NEXT is(t.read('salma', format('SELECT concat_ws(''/'', status, paid, late) FROM tva.v_return WHERE id = %L', ret)),
                 'paid/348.00/f', 'step 5: filed, then paid on time');

  -- ------------------------------------------------------------ step 6: CPC and bilan, exported with their stamp (P4.9)
  k := t.read('kenza', format('SELECT json_object_agg(line_code, amount) FROM rep.cpc(%s) WHERE line_code IN (''C_TP'', ''C_TC'', ''C_RNT'')', y25))::jsonb;
  RETURN NEXT is(k, '{"C_TP": 6000.00, "C_TC": 3290.00, "C_RNT": 2710.00}'::jsonb,
                 'step 6: CPC: products 6 000,00, charges 3 290,00 (2 250,00 + 1 000,00 + two fees), result 2 710,00');
  stamp := t.must('kenza', format('SELECT core.export_log(''bilan'', %L)', jsonb_build_object('year_id', y25, 'as_of', '2025-05-31')))::jsonb;
  RETURN NEXT is(stamp ->> 'period_to', '2025-05-31', 'step 6: the export is stamped with its period');
  RETURN NEXT is((stamp ->> 'upto_seal')::bigint, (SELECT max(s.id) FROM core.entry_seal s), 'step 6: and the last seal');
  -- The file is the bilan read at that stamp (C15.6).
  RETURN NEXT is(t.read('kenza', format($q$SELECT concat_ws('/', bool_and(valid), sum(net) FILTER (WHERE line_code = 'A_TG') = sum(net) FILTER (WHERE line_code = 'P_TG'),
                                                     sum(net) FILTER (WHERE line_code = 'P_RESULTAT'))
                                             FROM rep.bilan(%s, '2025-05-31', %s)$q$, y25, stamp ->> 'upto_seal')),
                 't/t/3730.00', 'step 6: the stamped bilan of 31/05 balances, has no gap and shows May''s result of 3 730,00');
  -- Home and the reports give the same figures (F9.2, F9.11).
  k := t.read('salma', 'SELECT home.kpis()')::jsonb;
  RETURN NEXT is(k -> 'year' ->> 'revenue',
                 t.read('salma', format('SELECT -closing FROM rep.trial_balance(%s, ''2025-01-01'', ''2025-06-29'', ''2'') WHERE account_no = ''71''', y25)),
                 'step 6: home revenue = class 71 of the trial balance');
  RETURN NEXT is(k ->> 'cash',
                 t.read('salma', format('SELECT closing FROM rep.trial_balance(%s, ''2025-01-01'', ''2025-06-29'', ''2'') WHERE account_no = ''51''', y25)),
                 'step 6: home cash = class 51 of the trial balance');
  RETURN NEXT is(k ->> 'receivables', t.read('salma', $q$SELECT sum(total) FROM inv.aged_balance('2025-06-29', 'customers')$q$),
                 'step 6: receivables = the customers'' aged balance');
  RETURN NEXT is(k ->> 'payables', t.read('salma', $q$SELECT sum(total) FROM inv.aged_balance('2025-06-29', 'suppliers')$q$),
                 'step 6: payables = the suppliers'' aged balance');

  -- ------------------------------------------------------------ step 7: May closed from its checklist (P4.10)
  RETURN NEXT is(t.read('omar', $q$SELECT concat_ws('/', statement_balance, ledger_balance, unmatched_statement_total, holds) FROM bank.reconciliation('5141', '2025-05-31')$q$),
                 '2056.00/2078.00/-22.00/t', 'step 7: May reconciles; the fee dated 01/06 is the difference');
  RETURN NEXT is(t.read('omar', format('SELECT string_agg(code, '', '' ORDER BY code) FROM close.month_track(%s) WHERE NOT ok', t.month('2025-05-31'))),
                 'cash_counted, payroll_booked', 'step 7: only the checklist is left');
  RETURN NEXT is((t.run('kenza', t.close('2025-05-31'))).code, 'SYNC-PER-05', 'step 7: the close is refused while the checklist waits');
  PERFORM t.tick_month('2025-05-31');
  RETURN NEXT is(t.blockers('2025-05-31'), '', 'step 7: nothing blocks May');
  RETURN NEXT is((t.run('kenza', t.close('2025-05-31'))).code, NULL, 'step 7: May closes');
  stray := t.draft('2025-05-15');
  RETURN NEXT is((t.run('salma', format('SELECT core.draft_submit(%L)', stray))).code, 'SYNC-ECR-06',
                 'step 7: a draft dated in May no longer submits');
  PERFORM t.must('salma', format('SELECT core.draft_discard(%L, ''May is closed'')', stray));

  -- ------------------------------------------------------------ step 8: the auditor (P4.11)
  n_audit := (SELECT count(*) FROM core.audit_log);
  RETURN NEXT is(t.read('omar', 'SELECT count(*) FROM core.audit_log')::bigint, n_audit, 'step 8: the auditor reads every audit row');
  RETURN NEXT is((t.run('omar', format('SELECT core.entry_reverse(%s)', sale_e))).code, '42501', 'step 8: and reverses nothing');
  RETURN NEXT is((t.run('omar', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-06-29', 'x', 'x')$q$)).code,
                 '42501', 'step 8: nor writes a draft');
  RETURN NEXT is(t.read('omar', 'SELECT string_agg(chain || '' '' || ok, '', '' ORDER BY chain) FROM core.verify_integrity()'),
                 'audit true, ledger true', 'step 8: both chains check');
  -- The audit trail runs on the real clock (C11): the extract covers the days its rows were written.
  stamp := t.must('omar', format('SELECT core.export_log(''audit_extract'', %L)', (
             SELECT jsonb_build_object('date_from', min((a.at AT TIME ZONE 'Africa/Casablanca')::date), 'date_to', max((a.at AT TIME ZONE 'Africa/Casablanca')::date))
               FROM core.audit_log a)))::jsonb;
  RETURN NEXT is(stamp ->> 'kind', 'audit_extract', 'step 8: the audit extract is stamped');
  RETURN NEXT is(t.read('omar', format($q$SELECT concat_ws(' ', count(*) FILTER (WHERE a.category = 'refusal' AND a.object_id = '%s'),
                                                             count(*) FILTER (WHERE a.action = 'draft_discard' AND a.object_id = '%s'),
                                                             count(*) FILTER (WHERE a.object_type = 'entry' AND a.object_id = '%s'))
                                            FROM core.audit_log a WHERE (a.at AT TIME ZONE 'Africa/Casablanca')::date BETWEEN %L AND %L$q$,
                                         t.month('2025-05-31'), stray, rev_e, stamp ->> 'period_from', stamp ->> 'period_to')),
                 '1 1 1', 'step 8: and holds the refused close, the discarded draft and the reversal');
  k := t.read('omar', 'SELECT home.auditor_summary()')::jsonb;
  RETURN NEXT is(k -> 'counts', '{"refusal": 1, "period_reopen": 0, "reversal": 1, "draft_discard": 1}'::jsonb,
                 'step 8: the week shows the refused close, the reversal and the discarded draft');

  -- ------------------------------------------------------------ step 9: the year closed and opened (P4.12)
  PERFORM t.today('2026-01-05');
  jun_st := t.stmt('2025-06-01', '2025-06-30', 2056, 1708, jsonb_build_array(t.ln('2025-06-30', -348, 'TVA MAI 2025', 'TVA-05')));
  PERFORM t.match(t.sl(jun_st, 1), tpay_e);
  PERFORM t.stmt('2025-07-01', '2025-12-31', 1708, 1708, '[]');
  FOR m IN SELECT p.starts_on FROM core.period p WHERE p.fiscal_year_id = y25 AND p.status = 'open' ORDER BY p.starts_on LOOP
    PERFORM t.declare(m);
    PERFORM t.tick_month(m);
    r := t.run('kenza', t.close(m));
    RETURN NEXT is(r.code, NULL, 'step 9: ' || to_char(m, 'MM/YYYY') || ' closes' || coalesce(': ' || r.message, ''));
    IF r.code IS NOT NULL THEN
      RETURN;
    END IF;
  END LOOP;
  FOREACH aged IN ARRAY ARRAY['stock_counted', 'depreciation_booked', 'corporate_tax_booked'] LOOP
    PERFORM t.must('kenza', format('SELECT close.item_set(%L, %L, ''year'', true)', aged, initcap(replace(aged, '_', ' '))));
  END LOOP;
  PERFORM t.must('kenza', format('SELECT close.tick_set(''stock_counted'', %s, true, NULL)', y25));
  PERFORM t.must('kenza', format('SELECT close.tick_set(''depreciation_booked'', %s, true, NULL)', y25));
  r := t.run('kenza', format('SELECT close.year_close(%s)', y25));
  RETURN NEXT is(r.code, 'SYNC-CLO-01', 'step 9: the year waits for its last checklist item');
  aged := t.read('omar', $q$SELECT string_agg(concat_ws(' ', party_name, over_120, total), ', ' ORDER BY party_name) FROM inv.aged_balance('2026-01-01', 'customers')$q$)
          || ' | ' || t.read('omar', $q$SELECT string_agg(concat_ws(' ', party_name, total), ', ' ORDER BY party_name) FROM inv.aged_balance('2026-01-01', 'suppliers')$q$);
  PERFORM t.must('kenza', format('SELECT close.tick_set(''corporate_tax_booked'', %s, true, NULL)', y25));
  r := t.run('kenza', format('SELECT close.year_close(%s)', y25));
  RETURN NEXT is(r.code, NULL, 'step 9: then it closes' || coalesce(': ' || r.message, ''));
  IF r.code IS NOT NULL THEN
    RETURN;
  END IF;
  y26 := (SELECT y.id FROM core.fiscal_year y WHERE y.label = '2026');
  RETURN NEXT is(t.read('omar', $q$SELECT concat_ws('/', statement_balance, ledger_balance, holds) FROM bank.reconciliation('5141', '2026-01-03')$q$),
                 '1708.00/1708.00/t', 'step 9: the bank reconciles while the opening entries wait');
  an := (SELECT d.id FROM core.draft_entry d WHERE d.journal_code = 'AN' AND d.status = 'submitted');
  RETURN NEXT is(t.read('kenza', format('SELECT concat_ws(''/'', d.entry_date, u.role) FROM core.draft_entry d JOIN core.user_directory u ON u.id = d.created_by WHERE d.id = %L', an)),
                 '2026-01-01/system', 'step 9: the opening entries are the system''s, dated 01/01/2026');
  an_e := t.must('kenza', t.approve(an))::bigint;
  RETURN NEXT bag_eq(format($q$SELECT l.account_no, p.name, l.debit, l.credit FROM core.entry_line l LEFT JOIN core.party p ON p.id = l.party_id
                              WHERE l.entry_id = %s$q$, an_e),
                       $q$VALUES ('2340', NULL, 60000.00, 0.00), ('3111', NULL, 14000.00, 0.00), ('5161', NULL, 2000.00, 0.00),
                                 ('5141', NULL, 1708.00, 0.00), ('3421', 'Acme', 2400.00, 0.00), ('4411', 'Atlas', 0.00, 1200.00),
                                 ('34552', NULL, 200.00, 0.00), ('4455', NULL, 0.00, 400.00), ('3456', NULL, 2.00, 0.00),
                                 ('1111', NULL, 0.00, 76000.00), ('1181', NULL, 0.00, 2710.00)$q$,
                       'step 9: the opening entries carry every class 1–5 balance, per party, and the result of 2 710,00 on 1181');
  RETURN NEXT is(t.read('omar', $q$SELECT string_agg(concat_ws(' ', party_name, over_120, total), ', ' ORDER BY party_name) FROM inv.aged_balance('2026-01-01', 'customers')$q$)
                 || ' | ' || t.read('omar', $q$SELECT string_agg(concat_ws(' ', party_name, total), ', ' ORDER BY party_name) FROM inv.aged_balance('2026-01-01', 'suppliers')$q$),
                 aged, 'step 9: the aged balance of 01/01/2026 is the same after the opening entries');
  RETURN NEXT is(t.read('salma', format($q$SELECT string_agg(reference, ', ') FROM cmd.payment_candidates('customer_payment', %L, '2400')$q$,
                                        t.party('Acme'))),
                 'FAC-2025-0001', 'step 9: the bar still offers the 2025 invoice');
  acme_e := t.post_draft(t.must('salma', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-0103'', NULL, NULL, ''2026-01-03'', ''BQ'')',
              t.party('Acme'), jsonb_build_array(jsonb_build_object('invoice_id', sale))))::uuid);
  RETURN NEXT is(t.read('salma', format('SELECT concat_ws(''/'', status, open_amount) FROM inv.v_invoice WHERE id = %L', sale)),
                 'paid/0.00', 'step 9: paid in 2026, matched across the years');
  k := t.read('salma', 'SELECT home.kpis()')::jsonb;
  RETURN NEXT is(k ->> 'cash',
                 t.read('salma', format('SELECT closing FROM rep.trial_balance(%s, ''2026-01-01'', ''2026-01-05'', ''2'') WHERE account_no = ''51''', y26)),
                 'step 9: home cash = class 51 of 2026, opening entries included');
  RETURN NEXT is(t.read('omar', format('SELECT bool_and(valid) FROM rep.bilan(%s)', y25)), 'true', 'step 9: the closed year''s bilan still balances');
  RETURN NEXT is(t.read('omar', 'SELECT string_agg(chain || '' '' || ok, '', '' ORDER BY chain) FROM core.verify_integrity()'),
                 'audit true, ledger true', 'step 9: both chains still check');
END $$;
