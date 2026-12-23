CREATE FUNCTION t.add_account(number text, label text DEFAULT 'x') RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('INSERT INTO core.account (number, label) VALUES (%L, %L)', number, label);

CREATE FUNCTION test."C3-1 a wrong account number is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n text;
BEGIN
  FOREACH n IN ARRAY ARRAY['9123', '612', '61A1', '612512345', ''] LOOP
    RETURN NEXT is((t.run('aya', t.add_account(n))).code, 'SYNC-REF-01', n);
  END LOOP;
  RETURN NEXT is((t.run('aya', t.add_account('71991'))).code, 'SYNC-REF-10', '71991 without its parent');
  RETURN NEXT is((t.run('aya', t.add_account('61251'))).code, NULL, '61251');
END $$;

CREATE FUNCTION test."C3-2 a number exists once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('aya', t.add_account('6125'))).code, 'SYNC-REF-02', 'refused');
END $$;

CREATE FUNCTION test."C3-3 only postable accounts take lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  late uuid := t.submitted('2025-06-10', 'aya', 100, '6125');
  x    record;
BEGIN
  PERFORM t.must('aya', $q$UPDATE core.account SET active = false WHERE number = '6125'$q$);
  FOR x IN SELECT * FROM (VALUES ('6125', 'inactive'), ('3455', 'has sub-accounts')) v(account, why) LOOP
    RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft('2025-06-10', 'aya', 100, 'x', x.account)))).code,
                   'SYNC-ECR-03', x.why || ': submit');
  END LOOP;
  RETURN NEXT is((t.run('ilyas', t.approve(late))).code, 'SYNC-ECR-03', 'deactivated after submit: validation');
  RETURN NEXT is((t.run('sync_engine', format('INSERT INTO core.entry_line (entry_id, line_no, account_no, debit) VALUES (%s, 3, ''3455'', 1)',
                   t.posted('2025-06-10')))).code, 'SYNC-ECR-03', 'the ledger itself');
END $$;

CREATE FUNCTION test."C3-4 a line on 3421 names its customer"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10', 'aya', 100, 'x', '3421');
  r t.result := t.run('aya', format('SELECT core.draft_submit(%L)', d));
BEGIN
  RETURN NEXT is(r.code, 'SYNC-ECR-04', 'refused');
  RETURN NEXT is(r.message, 'Account 3421 needs a customer or supplier', 'names the account');
END $$;

CREATE FUNCTION test."C3-5 an account in use stays active"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  off text := 'UPDATE core.account SET active = false WHERE number = %L';
  r   t.result;
BEGIN
  PERFORM t.must('ilyas', $q$SELECT core.journal_create('BQB', 'Second bank', 'bank', '5161')$q$);
  PERFORM t.posted('2025-06-10', 1250);
  r := t.run('aya', format(off, '6131'));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REF-04 Account still has a balance of 1 250,00', 'a balance');
  r := t.run('aya', format(off, '34552'));
  RETURN NEXT matches(r.code || ' ' || r.message, '^SYNC-REF-04 Account is in use by template [A-Z_]+$', 'a template');
  r := t.run('aya', format(off, '5161'));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REF-04 Account is in use by journal BQB', 'a journal');
  RETURN NEXT is((t.run('aya', format(off, '1111'))).code, NULL, 'a free account');
END $$;

CREATE FUNCTION test."C3-6 a sub-account of a party account needs a party"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('PUR_ASSET')$q$);
  PERFORM t.must('aya', t.add_account('44811'));
  RETURN NEXT results_eq($q$SELECT parent, needs_party FROM core.account WHERE number = '44811'$q$, $q$VALUES ('4481', true)$q$, 'inherited');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft('2025-06-10', 'aya', 100, 'x', '44811')))).code, 'SYNC-ECR-04', 'asked');
END $$;

CREATE FUNCTION test."C3-12 a sub-account never takes a template's account"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.purchased('Atlas');
  r t.result;
BEGIN
  r := t.run('aya', t.add_account('44111'));
  RETURN NEXT is(r.code || ' ' || r.message,
    'SYNC-REF-11 Account 4411 is in use by template PUR_CREDIT, PUR_EXP, SUPP_PAY, SUPP_PAY_CASH', 'under 4411');
  RETURN NEXT is((t.run('youssef', t.add_account('34211'))).code, 'SYNC-REF-11', 'under 3421');
  RETURN NEXT is(core.is_postable('4411'), true, '4411 still takes entries');
  RETURN NEXT ok(t.purchased('Atlas') IS NOT NULL, 'a purchase still validates');
  RETURN NEXT ok(t.reversed(e) IS NOT NULL, 'and an older one still reverses');
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('SALE')$q$);
  RETURN NEXT is((t.run('aya', t.add_account('44551'))).message, 'Account 4455 is in use by template SALE_CREDIT', 'each active template counts');
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('SALE_CREDIT')$q$);
  RETURN NEXT is((t.run('aya', t.add_account('44551'))).code, NULL, 'once no active template uses it');
  RETURN NEXT is((t.run('aya', t.add_account('61311'))).code, NULL, 'any other account takes sub-accounts');
END $$;

CREATE FUNCTION test."C3-7 a sub-account added under used lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q text := $q$SELECT closing FROM core.account_balance('6125', '2025-01-01', '2025-12-31')$q$;
  e bigint := t.posted('2025-06-10', 400, '6125');
BEGIN
  RETURN NEXT is(t.must('omar', q), '400.00', 'total before');
  PERFORM t.must('aya', t.add_account('61251'));
  RETURN NEXT is((SELECT account_no FROM core.entry_line WHERE entry_id = e AND line_no = 1), '6125', 'the old line stays');
  RETURN NEXT is(t.must('omar', q), '400.00', 'same total');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft('2025-06-10', 'aya', 1, 'x', '6125')))).code, 'SYNC-ECR-03', 'no new line on 6125');
  PERFORM t.posted('2025-06-11', 50, '61251');
  RETURN NEXT is(t.must('omar', q), '450.00', 'lines of 61251 count in 6125');
END $$;

CREATE FUNCTION test."C3-8 a deactivated account stays in reports"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.reversed(t.posted('2025-03-10', 400, '6125'));
  PERFORM t.must('aya', $q$UPDATE core.account SET active = false WHERE number = '6125'$q$);
  RETURN NEXT is(t.must('omar', $q$SELECT debit FROM core.trial_balance('2025-03-01', '2025-03-31') WHERE account_no = '6125'$q$), '400.00', 'the month it was used');
END $$;

CREATE FUNCTION test."C3-14 the accounts listed, one added under another, a name changed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.must('aya', $q$SELECT core.account_create(' 61259 ', ' Encre ')$q$);
  RETURN NEXT is((SELECT concat_ws('|', a ->> 'label', a ->> 'parent', a ->> 'postable') FROM json_array_elements(t.must('omar', 'SELECT core.account_list()')::json) a WHERE a ->> 'number' = '61259'), 'Encre|6125|true', 'under 6125');
  RETURN NEXT is((SELECT a ->> 'postable' FROM json_array_elements(t.must('omar', 'SELECT core.account_list()')::json) a WHERE a ->> 'number' = '6125'), 'false', 'which takes entries no more');
  PERFORM t.must('ilyas', $q$SELECT core.account_update('61259', NULL, false)$q$);
  PERFORM t.must('ilyas', $q$SELECT core.account_update('61259', 'Encre et papier')$q$);
  RETURN NEXT is((SELECT concat_ws('|', a.label, a.active) FROM core.account a WHERE a.number = '61259'), 'Encre et papier|f', 'one at a time, the other stays');
  RETURN NEXT is(concat_ws(' ', (t.run('aya', $q$SELECT core.account_create('61259', 'x')$q$)).code, (t.run('aya', $q$SELECT core.account_create('99', 'x')$q$)).code, (t.run('aya', $q$SELECT core.account_create('61258', ' ')$q$)).code,
                           (t.run('aya', $q$SELECT core.account_update('61250', 'x')$q$)).code, (t.run('omar', $q$SELECT core.account_create('61257', 'x')$q$)).code), 'SYNC-REF-02 SYNC-REF-01 22023 P0002 42501', 'refused as C3 says');
END $$;
