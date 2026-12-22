CREATE FUNCTION test."C6-1 a purchase gives base, tax and total"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(2250))))).value,
                 '6131 T20 D 2250.00 | 34552 T20 D 450.00 | 4411 C 2700.00', 'lines');
END $$;

-- Dated 2023: T14 is a rate of old periods (C6.4).
CREATE FUNCTION test."C6-2 tax rounds half up"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(0.25, 'T14')), '{"date": "2023-06-10"}'))).value,
                 '6131 T14 D 0.25 | 34552 T14 D 0.04 | 4411 C 0.29', '0,035 gives 0,04');
END $$;

CREATE FUNCTION test."C6-3 the document date picks the rate"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  items jsonb := jsonb_build_array(t.item(100));
  d     uuid;
BEGIN
  PERFORM t.must('ilyas', $q$SELECT core.tva_rate_add('T20', 0.22, '2025-07-01', 'New rate')$q$);
  UPDATE core.company SET demo_today = '2025-07-03';
  d := t.must('aya', format('SELECT core.draft_from_template(''PUR_EXP'', %L)', t.purchase(items, '{"date": "2025-06-30"}')));
  RETURN NEXT is((SELECT debit FROM core.draft_line WHERE draft_id = d AND account_no = '34552'), 20.00, 'a June draft built in July');
  d := t.must('aya', format('SELECT core.draft_from_template(''PUR_EXP'', %L)', t.purchase(items, '{"date": "2025-07-01"}')));
  RETURN NEXT is((SELECT debit FROM core.draft_line WHERE draft_id = d AND account_no = '34552'), 22.00, 'a July draft');
END $$;

CREATE FUNCTION test."C6-4 an account outside the prefix is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result := t.preview(t.purchase(jsonb_build_array(t.item(100, 'T20', '7111'))));
BEGIN
  RETURN NEXT is(r.code, 'SYNC-RULE-02', 'refused');
  RETURN NEXT is(r.message, 'Account 7111 not allowed here (expects 6…)', 'names the account and the prefix');
END $$;

CREATE FUNCTION test."C6-5 every rule change writes one audit row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  lines jsonb := jsonb_build_array(t.line('D', '6131', 'amount'), t.line('C', '5141', 'amount'));
  last  bigint;
  s     text;
BEGIN
  FOREACH s IN ARRAY ARRAY[
    $q$INSERT INTO core.tva_code (code, label, treatment) VALUES ('TNEW', 'New', 'taxable')$q$,
    $q$UPDATE core.tva_code SET label = 'Renamed' WHERE code = 'TNEW'$q$,
    $q$UPDATE core.tva_code SET active = false WHERE code = 'TNEW'$q$,
    $q$SELECT core.tva_rate_add('TNEW', 0.12, '2025-01-01', 'New')$q$,
    t.publish('TPL', lines),
    t.publish('TPL', lines),
    $q$SELECT core.template_retire('TPL')$q$] LOOP
    SELECT max(id) INTO last FROM core.audit_log;
    PERFORM t.must('ilyas', s);
    RETURN NEXT results_eq(format('SELECT category, user_id FROM core.audit_log WHERE id > %s', last),
                           format('VALUES (''rule'', %L::uuid)', t.uid('ilyas')), left(s, 60));
  END LOOP;
END $$;

CREATE FUNCTION test."C6-6 one tax line per code, one base line per account"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(100), t.item(50), t.item(30, 'T10'))))).value,
    '6131 T10 D 30.00 | 6131 T20 D 150.00 | 34552 T10 D 3.00 | 34552 T20 D 30.00 | 4411 C 213.00', 'same account');
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(100), t.item(50, 'T20', '6125'), t.item(30, 'T10'))))).value,
    '6125 T20 D 50.00 | 6131 T10 D 30.00 | 6131 T20 D 100.00 | 34552 T10 D 3.00 | 34552 T20 D 30.00 | 4411 C 213.00', 'two accounts');
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(100, 'EXO'))))).value,
    '6131 EXO D 100.00 | 4411 C 100.00', 'a 0 % code has no tax line');
END $$;

CREATE FUNCTION test."C6-7 printed tax within a cent per item is accepted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  one jsonb := jsonb_build_array(t.item(2250));
  two jsonb := jsonb_build_array(t.item(1250), t.item(1000));
BEGIN
  RETURN NEXT is((t.preview(t.purchase(one, '{"tax_override": {"T20": 450.01}}'))).value,
                 '6131 T20 D 2250.00 | 34552 T20 D 450.01 | 4411 C 2700.01', 'one item, one cent');
  RETURN NEXT is((t.preview(t.purchase(one, '{"tax_override": {"T20": 450.02}}'))).code, 'SYNC-RULE-05', 'one item, two cents');
  RETURN NEXT is((t.preview(t.purchase(two, '{"tax_override": {"T20": 449.98}}'))).code, NULL, 'two items, two cents below');
  RETURN NEXT is((t.preview(t.purchase(two, '{"tax_override": {"T20": 449.97}}'))).code, 'SYNC-RULE-05', 'two items, three cents below');
END $$;

CREATE FUNCTION test."C6-8 a rate cannot start in a closed month"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.close_upto('2025-01-31');
  RETURN NEXT is((t.run('ilyas', $q$SELECT core.tva_rate_add('T20', 0.21, '2025-01-31', 'x')$q$)).code, 'SYNC-RULE-03', 'its last day');
  RETURN NEXT is((t.run('ilyas', $q$SELECT core.tva_rate_add('T20', 0.21, '2025-02-01', 'x')$q$)).code, NULL, 'the day after');
END $$;

CREATE FUNCTION test."C6-9 an unbalanced template is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(t.line('D', '{expense:6}', 'ht'), t.line('C', '4411', 'ttc', true))))).code,
                 'SYNC-RULE-04', 'the tax is missing');
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(t.line('D', '6131', 'amount'))))).code, 'SYNC-RULE-04', 'one side only');
  RETURN NEXT is((SELECT count(*) FROM core.template WHERE code = 'TPL'), 0::bigint, 'nothing is kept');
END $$;

CREATE FUNCTION test."C6-10 non-deductible tax goes into the expense"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  items jsonb := jsonb_build_array(t.item(100));
  want  text := '6131 T20 D 120.00 | 4411 C 120.00';
BEGIN
  RETURN NEXT is((t.preview(t.purchase(items, '{"deductible": false}'))).value, want, 'deductible = false');
  RETURN NEXT is((t.preview(t.purchase(items, jsonb_build_object('party_id', t.party('Hassan'))))).value, want, 'a supplier without ICE');
END $$;

CREATE FUNCTION test."C6-11 a preview writes nothing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p      jsonb := t.purchase(jsonb_build_array(t.item(100)));
  before text;
BEGIN
  PERFORM t.preview(p);  -- opens the session of the caller
  before := t.counts();
  RETURN NEXT isnt((t.preview(p)).value, NULL, 'the preview has lines');
  RETURN NEXT is(t.counts(), before, 'same row counts in every table');
END $$;

-- 500,00 at T20 is 100,00; the printed 100,01 is within tolerance (C6.38).
CREATE FUNCTION test."C6-12 the odd cent of split tax is placed once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.must('aya', format('SELECT core.draft_from_template(''PUR_EXP'', %L)',
              t.purchase(jsonb_build_array(t.item(250), t.item(250, 'T20', '6125')),
                         '{"deductible": false, "tax_override": {"T20": 100.01}}')));
BEGIN
  -- C6.40: each share rounds to 50,01; the −0,01 left over goes to the first line by order on a tie (6125)
  RETURN NEXT is((SELECT string_agg(account_no || ' ' || (debit - 250), ' | ' ORDER BY line_no) FROM core.draft_line WHERE draft_id = d AND debit > 0),
                 '6125 50.00 | 6131 50.01', 'shares, and which line takes the cent');
  RETURN NEXT is((SELECT sum(debit) - sum(credit) FROM core.draft_line WHERE draft_id = d), 0.00, 'balanced');
END $$;

CREATE FUNCTION test."C6-13 each invoice gets the rate of its date"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y record;
BEGIN
  INSERT INTO core.tva_code (code, label, treatment) VALUES ('TSTEP', 'Steps', 'taxable');
  INSERT INTO core.tva_rate (code, rate, valid_from, label)
  VALUES ('TSTEP', 0.14, '2023-01-01', 'a'), ('TSTEP', 0.16, '2024-01-01', 'b'), ('TSTEP', 0.18, '2025-01-01', 'c'), ('TSTEP', 0.20, '2026-01-01', 'd');
  FOR y IN SELECT * FROM (VALUES ('2023-01-01', 14), ('2023-12-31', 14), ('2024-01-01', 16), ('2025-12-31', 18), ('2026-01-01', 20)) v(d, tax) LOOP
    RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(100, 'TSTEP')), jsonb_build_object('date', y.d)))).value,
                   format('6131 TSTEP D 100.00 | 34552 TSTEP D %s.00 | 4411 C %s.00', y.tax, 100 + y.tax), y.d);
  END LOOP;
END $$;

CREATE FUNCTION test."C6-14 no rate for the date is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result := t.preview(t.purchase(jsonb_build_array(t.item(100)), '{"date": "2019-12-31"}'));
BEGIN
  RETURN NEXT is(r.code, 'SYNC-RULE-01', 'refused');
  RETURN NEXT is(r.message, 'No TVA rate T20 on date 31/12/2019', 'names the code and the date');
END $$;

CREATE FUNCTION test."C6-15 a draft keeps its template version"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb := t.purchase(jsonb_build_array(t.item(100)));
  v int := (SELECT version FROM core.template WHERE code = 'PUR_EXP' AND active);
  d uuid := t.must('aya', format('SELECT core.draft_from_template(''PUR_EXP'', %L)', p));
  e bigint;
BEGIN
  -- The new version takes another expense account, so a rebuild would show which one was used.
  PERFORM t.must('ilyas', t.publish('PUR_EXP', jsonb_build_array(
    t.line('D', '6125', 'ht'), t.line('D', '34552', 'tva'), t.line('C', '4411', 'ttc', true))));
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('PUR_EXP')$q$);
  PERFORM t.must('aya', format('SELECT core.draft_regenerate(id, version, %L) FROM core.draft_entry WHERE id = %L', p, d));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  e := t.must('ilyas', t.approve(d));
  RETURN NEXT is((SELECT template_version FROM core.entry WHERE id = e), v, 'version');
  RETURN NEXT is((SELECT account_no FROM core.entry_line WHERE entry_id = e AND line_no = 1), '6131', 'lines of that version');
END $$;

CREATE FUNCTION test."C6-16 a template has one line per side and kind"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(t.line('D', '6131', 'ht'), t.line('D', '6125', 'ht'),
                   t.line('D', '34552', 'tva'), t.line('C', '4411', 'ttc', true))))).code, 'SYNC-RULE-07', 'two ht lines on one side');
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(t.line('D', '6131', 'ht'), t.line('C', '6125', 'ht'),
                   t.line('D', '6131', 'amount'), t.line('C', '5141', 'amount'))))).code, 'SYNC-RULE-07', 'ht and amount');
END $$;

CREATE FUNCTION test."C6-17 a chosen tax account is still a purchase"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb := t.purchase(jsonb_build_array(t.item(100)), '{"accounts": {"tax": "34552"}}');
BEGIN
  PERFORM t.must('ilyas', t.publish('TPL', jsonb_build_array(
    t.line('D', '{expense:6}', 'ht'), t.line('D', '{tax:3455}', 'tva'), t.line('C', '4411', 'ttc', true))));
  RETURN NEXT is((t.preview(p, 'TPL')).value, '6131 T20 D 100.00 | 34552 T20 D 20.00 | 4411 C 120.00', 'deductible');
  RETURN NEXT is((t.preview(p || '{"deductible": false}', 'TPL')).value, '6131 T20 D 120.00 | 4411 C 120.00', 'not deductible');
END $$;

CREATE FUNCTION test."C6-21 a template on an unknown account is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(t.line('D', '6999', 'amount'), t.line('C', '5141', 'amount'))))).code,
                 'SYNC-ECR-03', 'no such account');
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(t.line('D', '3455', 'amount'), t.line('C', '5141', 'amount'))))).code,
                 'SYNC-ECR-03', 'an account with sub-accounts');
END $$;

CREATE FUNCTION test."C6-22 a template's tva line sits on 4455 for sales, under 3455 otherwise"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(
    t.line('D', '{expense:6}', 'ht'), t.line('D', '4455', 'tva'), t.line('C', '4411', 'ttc', true))))).code, 'SYNC-RULE-02', 'a purchase on 4455');
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(
    t.line('D', '3421', 'ttc', true), t.line('C', '{revenue:71}', 'ht'), t.line('C', '34552', 'tva'))))).code, 'SYNC-RULE-02', 'a sale on 34552');
  RETURN NEXT is((t.run('ilyas', t.publish('TPL', jsonb_build_array(
    t.line('D', '{asset:2}', 'ht'), t.line('D', '34551', 'tva'), t.line('C', '4481', 'ttc', true))))).code, NULL, 'an asset purchase on 34551');
  RETURN NEXT is((t.run('ilyas', t.publish('TPL2', jsonb_build_array(
    t.line('D', '{customer:3421}', 'ttc', true), t.line('C', '{revenue:71}', 'ht'), t.line('C', '34552', 'tva')), 'VTE'))).code, 'SYNC-RULE-02', 'a sale by prefix 3421 on 34552');
END $$;

CREATE FUNCTION test."C6-23 a 0 % code takes no printed tax"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(100, 'EXO')), '{"tax_override": {"EXO": 0.01}}'))).code, 'SYNC-RULE-05', 'EXO with 0,01 printed');
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(100, 'EXO')), '{"tax_override": {"EXO": 0}}'))).value, '6131 EXO D 100.00 | 4411 C 100.00', 'EXO with 0 printed');
END $$;

CREATE FUNCTION test."C6-24 an advance carries its TVA code"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb := jsonb_build_object('date', '2025-06-10', 'party_id', t.party('Atlas'), 'piece_ref', 'A-1', 'amount', 1200);
BEGIN
  RETURN NEXT is((t.preview(p, 'CUST_ADVANCE')).code, '22023', 'without a code');
  RETURN NEXT is((t.preview(p || '{"tva_code": "T20"}', 'CUST_ADVANCE')).value, '5141 D 1200.00 | 4421 T20 C 1200.00', 'with T20');
END $$;

CREATE FUNCTION test."C6-25 a template's lines before a draft is made: those the draft then gets, their sums, nothing written"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb := t.purchase(jsonb_build_array(t.item(100), t.item(50.5, 'T10', '6125')));
  a jsonb;
  d uuid;
  before text;
BEGIN
  PERFORM t.run('aya', 'SELECT 1');
  before := t.counts();
  a := t.must('aya', format('SELECT core.template_check(''PUR_EXP'', %L)', p))::jsonb;
  RETURN NEXT is(t.counts(), before, 'no row written');
  RETURN NEXT is(a - 'lines', '{"debit": "175.55", "credit": "175.55", "balanced": true}'::jsonb, 'its sums');
  RETURN NEXT is(a #> '{lines,1}', jsonb_build_object('account_no', '6131', 'account', (SELECT label FROM core.account WHERE number = '6131'), 'label', NULL,
                                                      'tax_code', 'T20', 'debit', '100.00', 'credit', '0.00'), 'a line, with its account''s name');
  d := t.must('aya', format('SELECT core.draft_from_template(''PUR_EXP'', %L)', p))::uuid;
  RETURN NEXT is(ARRAY(SELECT concat_ws(' ', l ->> 'account_no', l ->> 'tax_code', l ->> 'debit', l ->> 'credit') FROM jsonb_array_elements(a -> 'lines') WITH ORDINALITY x(l, n) ORDER BY n),
                 ARRAY(SELECT concat_ws(' ', l.account_no, l.tax_code, l.debit, l.credit) FROM core.draft_line l WHERE l.draft_id = d ORDER BY l.line_no), 'the lines the draft gets');
  RETURN NEXT is((t.run('aya', format('SELECT core.template_check(''PUR_EXP'', %L)', p || '{"items": []}'))).code, '22023', 'it refuses what the draft would');
  RETURN NEXT is((t.run('aya', format('SELECT core.template_check(''NONE'', %L)', p))).code, 'P0002', 'no such template');
  RETURN NEXT is((t.run('ilyas', format('SELECT core.template_check(''PUR_EXP'', %L)', p))).code, '42501', 'a finance manager does not call it');
END
$$;
