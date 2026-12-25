-- Bank (features/bank.md). [F5-13] is a Vitest test of the CSV parser.

-- Today is after July.
UPDATE core.company SET demo_today = '2025-08-10';

-- ---------------------------------------------------------------- helpers of this file

-- A RIB with its right key (F5.2).
CREATE FUNCTION t.rib(first22 text) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN first22 || lpad((97 - (first22::numeric * 100) % 97)::text, 2, '0');

CREATE FUNCTION t.account_set(acc text, journal text, rib text, active boolean DEFAULT true) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('SELECT bank.account_set(%L, %L, %L, %L, %L)', acc, journal, 'BMCE', rib, active);

-- One statement line.
CREATE FUNCTION t.ln(on_date date, amount numeric, label text DEFAULT 'VIREMENT', ref text DEFAULT NULL) RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  RETURN jsonb_strip_nulls(jsonb_build_object('op_date', on_date, 'amount', amount, 'label', label, 'ref', ref));

CREATE FUNCTION t.profile(acc text DEFAULT '5141') RETURNS int
  LANGUAGE sql STABLE
  RETURN (SELECT min(id) FROM bank.import_profile WHERE account_no = acc);

-- Imports a statement as Aya (the profile of the account unless `profile`).
CREATE FUNCTION t.imp(date_from date, date_to date, opening numeric, closing numeric, lines jsonb, acc text DEFAULT '5141',
                      profile int DEFAULT NULL) RETURNS t.result
  LANGUAGE sql
  RETURN t.run('aya', format('SELECT bank.statement_import(%L, %s, %L, sha256(convert_to(%L, ''UTF8'')), %L, %L, %s, %s, %L)',
           acc, coalesce(profile, t.profile(acc)), 'releve-' || date_from || '.csv', lines::text || date_from, date_from, date_to,
           opening, coalesce(closing::text, 'NULL'), lines));

-- The same, accepted; returns the statement id.
CREATE FUNCTION t.stmt(date_from date, date_to date, opening numeric, closing numeric, lines jsonb) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  r t.result := t.imp(date_from, date_to, opening, closing, lines);
BEGIN
  IF r.code IS NOT NULL THEN
    RAISE EXCEPTION 'import refused: % %', r.code, r.message;
  END IF;
  RETURN (r.value::json ->> 'statement_id')::bigint;
END
$$;

-- Line n of a statement.
CREATE FUNCTION t.sl(stmt bigint, n int DEFAULT 1) RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT id FROM bank.statement_line WHERE statement_id = stmt AND line_no = n);

-- A posted bank entry in BQ: money in (amount > 0) from a sale, or out (amount < 0) for rent.
CREATE FUNCTION t.bq(on_date date, amount numeric, journal text DEFAULT 'BQ', bank_acc text DEFAULT '5141') RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''By hand'', ''H-1'') RETURNING id', journal, on_date));
BEGIN
  PERFORM t.must('aya', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%1$L, 1, %2$L, %3$s, 0), (%1$L, 2, %4$L, 0, %3$s)',
    d, CASE WHEN amount > 0 THEN bank_acc ELSE '6131' END, abs(amount), CASE WHEN amount > 0 THEN '7111' ELSE bank_acc END));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d))::bigint;
END
$$;

-- The bank line of an entry.
CREATE FUNCTION t.bl(e bigint, acc text DEFAULT '5141') RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = acc);

CREATE FUNCTION t.m(statement_lines bigint[], entry_lines bigint[]) RETURNS t.result
  LANGUAGE sql
  RETURN t.run('aya', format('SELECT bank.match(%L::bigint[], %L::bigint[], NULL)', statement_lines, entry_lines));

-- The reconciliation as JSON, read as Omar (auditor); null when it has no row.
CREATE FUNCTION t.rec(as_of date, upto bigint DEFAULT NULL) RETURNS json
  LANGUAGE sql
  RETURN t.must('omar', format('SELECT row_to_json(r)::text FROM bank.reconciliation(''5141'', %L, %s) r', as_of, coalesce(upto::text, 'NULL')))::json;

CREATE FUNCTION t.blockers(day date) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT array_to_string(core.period_blockers(%s), '' | '')', t.month(day)));

-- Submits a draft as Aya and validates it as Ilyas; the result of the validation.
CREATE FUNCTION t.validate(d uuid) RETURNS t.result
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.run('ilyas', t.approve(d));
END
$$;

CREATE FUNCTION t.fee_draft(line bigint, ht numeric DEFAULT 20) RETURNS uuid
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT bank.draft_from_line(%s, ''BANK_FEE'', %L)', line,
                                jsonb_build_object('items', jsonb_build_array(jsonb_build_object('ht', ht, 'tva_code', 'T10')))))::uuid;

-- ---------------------------------------------------------------- data of this file

SELECT t.must('ilyas', t.account_set('5141', 'BQ', t.rib('0117800000123456789012')));
SELECT t.must('ilyas', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object(
  'account_no', '5141', 'name', 'BMCE CSV', 'delimiter', ';', 'encoding', 'windows-1252', 'date_format', 'dd/mm/yyyy',
  'decimal_sep', ',', 'header_rows', 1, 'col_date', 1, 'col_label', 2, 'col_ref', 3, 'col_debit', 4, 'col_credit', 5)));

-- ---------------------------------------------------------------- tests

CREATE FUNCTION test."F5-1 a RIB with a wrong key is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  good text := t.rib('0117800000123456789012');
  bad  text := left(good, 22) || lpad(((right(good, 2)::int % 97) + 1)::text, 2, '0');
BEGIN
  RETURN NEXT ok(bank.rib_key_ok(good), 'the key of the RIB checks');
  RETURN NEXT is((t.run('ilyas', t.account_set('5141', 'BQ', bad))).code, 'SYNC-BNK-01', 'wrong key: refused');
  RETURN NEXT is((t.run('ilyas', t.account_set('5141', 'BQ', left(good, 23)))).code, 'SYNC-BNK-01', '23 digits: refused');
  RETURN NEXT is((t.run('ilyas', t.account_set('5141', 'BQ', good))).code, NULL, 'right key: accepted');
  RETURN NEXT is((t.run('aya', t.account_set('5141', 'BQ', good))).code, '42501', 'finance manager only');
  RETURN NEXT is((t.run('ilyas', t.account_set('5141', 'CAI', good))).code, '22023', 'its journal is a bank journal on this account');
END $$;

CREATE FUNCTION test."F5-2 an import whose lines don't lead from opening to closing is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  lines jsonb := jsonb_build_array(t.ln('2025-06-03', 1500), t.ln('2025-06-20', -400.50));
  r t.result;
BEGIN
  r := t.imp('2025-06-01', '2025-06-30', 10000, 11000, lines);
  RETURN NEXT is(r.code, 'SYNC-BNK-02', 'refused');
  RETURN NEXT is(r.message, 'Opening + lines ≠ closing (difference −99,50)', 'with the difference');
  r := t.imp('2025-06-01', '2025-06-30', 10000, 11099.50, lines);
  RETURN NEXT is(r.code, NULL, 'balanced: accepted');
  RETURN NEXT is((r.value::json ->> 'closing')::numeric, 11099.50, 'returns its closing');
  RETURN NEXT is((SELECT count(*) FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id WHERE s.account_no = '5141'),
                 2::bigint, 'its lines stored');
  RETURN NEXT is((t.run('ilyas', format('SELECT bank.statement_import(''5141'', %s, ''a.csv'', sha256(''a''), ''2025-07-01'', ''2025-07-31'', 11099.50, 11099.50, ''[]'')', t.profile()))).code,
                 '42501', 'accountant only');
END $$;

CREATE FUNCTION test."F5-3 overlapping statement dates on one account are refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, 100, jsonb_build_array(t.ln('2025-06-10', 100)));
  r t.result;
BEGIN
  r := t.imp('2025-06-15', '2025-07-15', 100, 100, '[]');
  RETURN NEXT is(r.code, 'SYNC-BNK-03', 'refused');
  RETURN NEXT is(r.message, 'Statements go in date order: this one must start after 30/06/2025', 'says from when');
  RETURN NEXT throws_ok(format($q$INSERT INTO bank.statement (account_no, date_from, date_to, opening_balance, closing_balance, filename, file_sha256)
                                VALUES ('5141', '2025-06-30', '2025-07-10', 100, 100, 'b.csv', sha256('b'))$q$),
                        '23P01', NULL, 'the exclusion constraint is the backstop');
  RETURN NEXT is((t.imp('2025-07-01', '2025-07-31', 100, 100, '[]')).code, NULL, 'the next day: accepted');
END $$;

CREATE FUNCTION test."F5-4 a match group with unequal sums is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, -1000, jsonb_build_array(t.ln('2025-06-05', -1000, 'CHQ 1')));
  e bigint := t.bq('2025-06-04', -990);
  r t.result;
BEGIN
  r := t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e)]);
  RETURN NEXT is(r.code, 'SYNC-BNK-05', 'refused');
  RETURN NEXT is(r.message, 'Group doesn''t balance (difference −10,00)', 'with the difference');
  RETURN NEXT is((SELECT count(*) FROM bank.match_group), 0::bigint, 'no group');
END $$;

CREATE FUNCTION test."F5-5 a line already in an active group cannot join another"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, -1000, jsonb_build_array(t.ln('2025-06-05', -1000, 'CHQ 1')));
  e1 bigint := t.bq('2025-06-04', -1000);
  e2 bigint := t.bq('2025-06-05', -1000);
  g  bigint;
  r  t.result;
BEGIN
  g := t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], ''cheque 1'')', t.sl(s), t.bl(e1)))::bigint;
  r := t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e2)]);
  RETURN NEXT is(r.code, 'SYNC-BNK-06', 'the statement line: refused');
  RETURN NEXT is(r.message, format('Line already matched in group %s', g), 'names the group');
  RETURN NEXT is((t.run('aya', format('SELECT bank.match(NULL, ARRAY[%s, %s], NULL)', t.bl(e1), t.bl(e2)))).code, 'SYNC-BNK-06',
                 'the entry line too');
  RETURN NEXT is((t.run('aya', format('SELECT bank.unmatch(%s, '' '')', g))).code, '22023', 'unmatching needs a reason');
  PERFORM t.must('aya', format('SELECT bank.unmatch(%s, ''wrong cheque'')', g));
  RETURN NEXT is((t.run('aya', format('SELECT bank.unmatch(%s, ''again'')', g))).code, 'SYNC-ECR-10', 'once');
  RETURN NEXT is((t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e2)])).code, NULL, 'once unmatched it joins another group');
  RETURN NEXT is((SELECT count(*) FROM bank.match_member WHERE statement_line_id = t.sl(s)), 2::bigint, 'the old group is kept');
END $$;

CREATE FUNCTION test."F5-6 a draft made from a statement line is matched when validated"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, -22, jsonb_build_array(t.ln('2025-06-30', -22, 'FRAIS TENUE DE COMPTE', 'F-06')));
  d uuid;
  e bigint;
BEGIN
  PERFORM t.must('ilyas', 'SELECT bank.rule_set(NULL, ''frais tenue'', ''BANK_FEE'')');
  d := t.must('aya', format('SELECT bank.draft_from_line(%s, NULL, %L)', t.sl(s),
                              '{"items": [{"ht": 20, "tva_code": "T10"}]}'))::uuid;
  RETURN NEXT is((SELECT concat_ws(' ', template_code, journal_code, entry_date, label, piece_ref, meta) FROM core.draft_entry WHERE id = d),
                 format('BANK_FEE BQ 2025-06-30 FRAIS TENUE DE COMPTE F-06 {"bank": {"statement_line_id": %s}}', t.sl(s)),
                 'prefilled from the rule and the line, the line in meta');
  RETURN NEXT is((t.run('aya', format('SELECT bank.draft_from_line(%s, ''BANK_FEE'', ''{}'')', t.sl(s)))).code, 'SYNC-BNK-06',
                 'one live draft per line');
  -- C7.26: a draft made from a line is there to be completed: saved half done, though the TVA check would refuse its submit
  RETURN NEXT is((t.reopen(d, '{"lines": [{"account_no": "6147", "debit": 20}, {"account_no": "34552", "debit": 2}, {"account_no": "5141", "credit": 22}]}')).code, NULL,
                 'its TVA code not typed yet: saved');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', d))).code, 'SYNC-ECR-15', 'and not submitted');
  RETURN NEXT is((t.reopen(d, '{"lines": [{"account_no": "6147", "tax_code": "T10", "debit": 20}, {"account_no": "34552", "tax_code": "T10", "debit": 2}, {"account_no": "5141", "credit": 22}]}')).code, NULL, 'completed');
  e := (t.validate(d)).value::bigint;
  RETURN NEXT ok(e IS NOT NULL, 'validated');
  RETURN NEXT is((SELECT string_agg(coalesce(m.statement_line_id, m.entry_line_id)::text, ',' ORDER BY m.statement_line_id NULLS LAST)
                    FROM bank.match_member m WHERE bank.is_active(m.group_id)),
                 t.sl(s) || ',' || t.bl(e), 'the line and the bank line of the entry, in one group');
END $$;

CREATE FUNCTION test."F5-7 the reconciliation equation holds"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1 bigint := t.bq('2025-06-02', 5000);
  e2 bigint := t.bq('2025-06-10', -1200);
  e3 bigint := t.bq('2025-06-25', -300);
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, 3755,
                      jsonb_build_array(t.ln('2025-06-03', 5000), t.ln('2025-06-12', -1200, 'CHQ 7'), t.ln('2025-06-30', -45, 'FRAIS')));
  r  json;
BEGIN
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s, 1), t.bl(e1)));
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s, 2), t.bl(e2)));
  r := t.rec('2025-06-30');
  RETURN NEXT is(r ->> 'statement_balance', '3755.00', 'statement balance');
  RETURN NEXT is(r ->> 'ledger_balance', '3500.00', 'ledger balance');
  RETURN NEXT is(r ->> 'start_difference', '0.00', 'no start difference');
  RETURN NEXT is(concat_ws(' ', r -> 'unmatched_statement' -> 0 ->> 'amount', r -> 'unmatched_ledger' -> 0 ->> 'amount',
                           json_array_length(r -> 'unmatched_statement'), json_array_length(r -> 'unmatched_ledger')),
                 '-45.00 -300.00 1 1', 'the fee and the uncashed payment are unmatched');
  RETURN NEXT is(r ->> 'holds', 'true', '3 500,00 − 0 − 45,00 + 300,00 = 3 755,00');
  RETURN NEXT is(t.rec('2025-05-31')::text, NULL, 'before the first statement: empty');
  RETURN NEXT is((t.run('admin', 'SELECT bank.reconciliation(''5141'', ''2025-06-30'')')).code, '42501', 'books readers only');
END $$;

CREATE FUNCTION test."F5-8 an unmatched statement line in the month blocks its close"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, -45, jsonb_build_array(t.ln('2025-06-30', -45, 'FRAIS', 'F-06')));
  r t.result;
BEGIN
  PERFORM t.bq('2025-06-02', 100);
  PERFORM t.close_upto('2025-05-01');
  RETURN NEXT is(t.blockers('2025-06-15'), '1 bank line(s) of BMCE (5141) up to 30/06/2025 not matched', 'listed');
  r := t.run('ilyas', t.close('2025-06-15'));
  RETURN NEXT is(r.message, 'Blocked by: 1 bank line(s) of BMCE (5141) up to 30/06/2025 not matched', 'the close is refused');
  PERFORM t.fee_draft(t.sl(s), 40.91);
  RETURN NEXT is((t.validate((SELECT id FROM core.draft_entry WHERE meta -> 'bank' ->> 'statement_line_id' = t.sl(s)::text))).code, NULL,
                 'the fee booked from its line');
  RETURN NEXT is((t.run('ilyas', t.close('2025-06-15'))).code, NULL, 'then June closes');
END $$;

CREATE FUNCTION test."F5-9 voiding a statement with a matched line is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, -1000, jsonb_build_array(t.ln('2025-06-05', -1000, 'CHQ 1')));
  e bigint := t.bq('2025-06-04', -1000);
  g bigint;
BEGIN
  g := (t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e)])).value::bigint;
  RETURN NEXT is((t.run('aya', format('SELECT bank.statement_void(%s, ''wrong file'')', s))).code, 'SYNC-BNK-07', 'refused');
  RETURN NEXT throws_ok(format($q$UPDATE bank.statement SET closing_balance = 0, voided_at = now(), voided_by = %L, void_reason = 'x' WHERE id = %s$q$,
                                t.uid('aya'), s), 'PT403', NULL, 'voiding changes nothing else');
  PERFORM t.must('aya', format('SELECT bank.unmatch(%s, ''redo'')', g));
  RETURN NEXT is((t.run('aya', format('SELECT bank.statement_void(%s, '''')', s))).code, '22023', 'a reason is needed');
  RETURN NEXT is((t.run('aya', format('SELECT bank.statement_void(%s, ''wrong file'')', s))).code, NULL, 'once unmatched: voided');
  RETURN NEXT is((SELECT concat_ws(' ', voided_by = t.uid('aya'), void_reason) FROM bank.statement WHERE id = s), 't wrong file', 'who and why');
  RETURN NEXT is((t.run('aya', format('SELECT bank.statement_void(%s, ''again'')', s))).code, 'SYNC-ECR-10', 'once');
  RETURN NEXT throws_ok(format('UPDATE bank.statement SET closing_balance = 0 WHERE id = %s', s), 'PT403', NULL, 'its figures never change');
  RETURN NEXT is((SELECT count(*) FROM bank.statement_line WHERE statement_id = s), 1::bigint, 'its lines are kept');
END $$;

CREATE FUNCTION test."F5-10 a profile with a debit column and no credit column is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb := jsonb_build_object('account_no', '5141', 'name', 'Other', 'delimiter', ',', 'encoding', 'utf-8', 'date_format', 'yyyy-mm-dd',
                                'decimal_sep', '.', 'col_date', 0, 'col_label', 1);
  pid int;
BEGIN
  RETURN NEXT is((t.run('ilyas', format('SELECT bank.profile_set(NULL, %L)', p || '{"col_debit": 2}'))).code, '22023', 'debit alone: refused');
  RETURN NEXT is((t.run('ilyas', format('SELECT bank.profile_set(NULL, %L)', p || '{"col_debit": 2, "col_credit": 3, "col_amount": 4}'))).code,
                 '22023', 'debit and credit with an amount column: refused');
  RETURN NEXT is((t.run('ilyas', format('SELECT bank.profile_set(NULL, %L)', p))).code, '22023', 'no amount column: refused');
  pid := t.must('ilyas', format('SELECT bank.profile_set(NULL, %L)', p || '{"col_amount": 2}'))::int;
  RETURN NEXT ok(pid IS NOT NULL, 'one signed amount column: accepted');
  PERFORM t.must('ilyas', format('SELECT bank.profile_set(%s, %L)', pid, '{"col_amount": null, "col_debit": 2, "col_credit": 3}'));
  RETURN NEXT is((SELECT concat_ws(' ', col_amount, col_debit, col_credit, delimiter) FROM bank.import_profile WHERE id = pid),
                 '2 3 ,', 'changed in place to two columns');
  RETURN NEXT is((t.run('aya', format('SELECT bank.profile_set(NULL, %L)', p || '{"col_amount": 2}'))).code, '42501', 'finance manager only');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE action = 'bank_profile_set' AND object_id = pid::text), 2::bigint, 'audited');
END $$;

CREATE FUNCTION test."F5-11 a June cheque cashed in July: June closes and lists it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1 bigint := t.bq('2025-06-02', 5000);
  ch bigint := t.bq('2025-06-28', -800);
  jun bigint := t.stmt('2025-06-01', '2025-06-30', 0, 5000, jsonb_build_array(t.ln('2025-06-03', 5000)));
  jul bigint := t.stmt('2025-07-01', '2025-07-31', 5000, 4200, jsonb_build_array(t.ln('2025-07-03', -800, 'CHQ 1234567')));
  r json;
BEGIN
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(jun), t.bl(e1)));
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(jul), t.bl(ch)));
  PERFORM t.close_upto('2025-05-01');
  RETURN NEXT is((t.run('ilyas', t.close('2025-06-15'))).code, NULL, 'June closes');
  r := t.rec('2025-06-30');
  RETURN NEXT is(r -> 'unmatched_ledger' -> 0 ->> 'entry_line_id', t.bl(ch)::text, 'the cheque is an unmatched ledger line in June');
  RETURN NEXT is(json_array_length(r -> 'unmatched_statement'), 0, 'nothing unmatched on the bank side');
  RETURN NEXT is(concat_ws(' ', r ->> 'ledger_balance', r ->> 'statement_balance', r ->> 'holds'), '4200.00 5000.00 true', 'June adds up');
  r := t.rec('2025-07-31');
  RETURN NEXT is(concat_ws(' ', json_array_length(r -> 'unmatched_ledger'), r ->> 'statement_balance', r ->> 'holds'), '0 4200.00 true',
                 'in July it is matched');
END $$;

CREATE FUNCTION test."F5-12 a statement from 15/06 to 15/07 covers June"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.bq('2025-05-20', 100);
  PERFORM t.stmt('2025-05-15', '2025-06-14', 0, 0, '[]');
  RETURN NEXT is(t.blockers('2025-06-15'), 'Bank statement of BMCE (5141) missing up to 30/06/2025', 'up to 14/06: missing');
  PERFORM t.stmt('2025-06-15', '2025-07-15', 0, 0, '[]');
  RETURN NEXT is(t.blockers('2025-06-15'), '', 'up to 15/07: June is covered');
  RETURN NEXT is(t.blockers('2025-07-15'), 'Bank statement of BMCE (5141) missing up to 31/07/2025', 'July is not');
END $$;

CREATE FUNCTION test."F5-14 an import out of the chain of statements is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s1 bigint := t.stmt('2025-05-01', '2025-05-31', 0, 100, jsonb_build_array(t.ln('2025-05-10', 100)));
  s2 bigint;
  r  t.result;
BEGIN
  r := t.imp('2025-06-01', '2025-06-30', 90, 90, '[]');
  RETURN NEXT is(r.code, 'SYNC-BNK-04', 'opening ≠ the latest closing: refused');
  RETURN NEXT is(r.message, 'Opening differs from the latest statement''s closing by −10,00', 'by how much');
  RETURN NEXT is((t.imp('2025-05-31', '2025-06-30', 100, 100, '[]')).code, 'SYNC-BNK-03', 'starting before the latest ends: refused');
  s2 := t.stmt('2025-06-01', '2025-06-30', 100, 150, jsonb_build_array(t.ln('2025-06-10', 50)));
  PERFORM t.must('aya', format('SELECT bank.statement_void(%s, ''duplicate'')', s2));
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 150, 150, '[]')).code, 'SYNC-BNK-04', 'a voided statement leaves the chain');
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 100, 150, jsonb_build_array(t.ln('2025-06-10', 50)))).code, NULL,
                 'its period is imported again');
END $$;

CREATE FUNCTION test."F5-15 a split file: a part of 1 000 lines gets its computed closing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  part1 jsonb := (SELECT jsonb_agg(t.ln('2025-06-01'::date + (i / 100), 1.25, 'VIR ' || i) ORDER BY i) FROM generate_series(0, 999) i);
  r t.result;
BEGIN
  r := t.imp('2025-06-01', '2025-06-10', 1000, NULL, part1);
  RETURN NEXT is(r.code, NULL, '1 000 lines with no closing: accepted');
  RETURN NEXT is((r.value::json ->> 'closing')::numeric, 2250.00, 'closing = opening + Σ lines');
  RETURN NEXT is((t.imp('2025-06-11', '2025-06-30', 2250, NULL, jsonb_build_array(t.ln('2025-06-12', 10)))).code, 'SYNC-BNK-17',
                 'a shorter part with no closing: refused');
  RETURN NEXT is((t.imp('2025-06-11', '2025-06-30', 2250, 2260, jsonb_build_array(t.ln('2025-06-12', 10)))).code, NULL,
                 'the last part carries the typed closing');
  r := t.imp('2025-07-01', '2025-07-31', 2260, NULL, part1 || jsonb_build_array(t.ln('2025-07-01', 1)));
  RETURN NEXT is(r.code, 'SYNC-BNK-08', '1 001 lines: refused');
  RETURN NEXT is(r.message, 'At most 1 000 lines per import (this one has 1001)', 'says how many');
END $$;

CREATE FUNCTION test."F5-16 a line out of dates, a zero amount or another account's profile is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
  other int;
BEGIN
  r := t.imp('2025-06-01', '2025-06-30', 0, 10, jsonb_build_array(t.ln('2025-06-01', 5), t.ln('2025-07-01', 5)));
  RETURN NEXT is(r.code, 'SYNC-BNK-09', 'a line dated after the statement: refused');
  RETURN NEXT is(r.message, 'Line 2 is dated outside the statement''s dates', 'names the line');
  r := t.imp('2025-06-01', '2025-06-30', 0, 10, jsonb_build_array(t.ln('2025-06-01', 10), t.ln('2025-06-02', 0)));
  RETURN NEXT is(r.code, 'SYNC-BNK-11', 'a zero amount: refused');
  RETURN NEXT is(r.message, 'Line 2 has a zero amount', 'names the line');
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 0, 10, jsonb_build_array(t.ln('2025-06-01', 10.001)))).code, '22023',
                 'three decimals: refused');
  -- a second bank account, under 5141
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('51412', 'Banque 2')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.journal_create('BQB', 'Second bank', 'bank', '51412')$q$);
  PERFORM t.must('ilyas', t.account_set('51412', 'BQB', t.rib('0117800000999999999999')));
  other := t.must('ilyas', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object('account_no', '51412', 'name', 'CIH', 'delimiter', ',',
             'encoding', 'utf-8', 'date_format', 'yyyy-mm-dd', 'decimal_sep', '.', 'col_date', 0, 'col_label', 1, 'col_amount', 2)))::int;
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 0, 10, jsonb_build_array(t.ln('2025-06-01', 10)), '5141', other)).code, 'SYNC-BNK-10',
                 'the profile of another account: refused');
  RETURN NEXT is((t.run('ilyas', t.account_set('51412', 'BQ', t.rib('0117800000999999999999')))).code, 'SYNC-REF-02', 'one bank account per journal');
END $$;

CREATE FUNCTION test."F5-17 matching lines that cannot be matched is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  early bigint := t.bq('2025-05-20', -100);
  e1 bigint := t.bq('2025-06-04', -100);
  e2 bigint := t.bq('2025-06-05', -100);
  e3 bigint := t.bq('2025-06-06', 200);
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, 0, jsonb_build_array(t.ln('2025-06-05', -100), t.ln('2025-06-06', -100), t.ln('2025-06-07', 200)));
  v  bigint := t.stmt('2025-07-01', '2025-07-31', 0, -100, jsonb_build_array(t.ln('2025-07-01', -100)));
  e4 bigint := t.bq('2025-06-07', -200);
BEGIN
  PERFORM t.must('aya', format('SELECT bank.statement_void(%s, ''wrong account'')', v));
  RETURN NEXT is((t.m(ARRAY[t.sl(v)], ARRAY[t.bl(e1)])).code, 'SYNC-BNK-12', 'a voided statement''s line');
  RETURN NEXT is((t.m(ARRAY[t.sl(s)], ARRAY[(SELECT id FROM core.entry_line WHERE entry_id = e1 AND account_no = '6131')])).code, 'SYNC-BNK-13',
                 'an entry line on another account');
  RETURN NEXT is((t.m(ARRAY[t.sl(s)], ARRAY[t.bl(early)])).code, 'SYNC-BNK-13', 'an entry line before the first statement');
  RETURN NEXT is((t.m(ARRAY[t.sl(s, 3)], ARRAY[t.bl(e1), t.bl(e1)])).code, '22023', 'a duplicate id in one call');
  RETURN NEXT is((t.m(ARRAY[t.sl(s, 1), t.sl(s, 2), t.sl(s, 3)], ARRAY[t.bl(e1), t.bl(e2), t.bl(e3)])).code, 'SYNC-BNK-14', 'many-to-many');
  RETURN NEXT is((t.m(ARRAY[t.sl(s)], NULL)).code, 'SYNC-BNK-14', 'one-sided');
  RETURN NEXT is((t.m(ARRAY[t.sl(s, 1), t.sl(s, 2)], ARRAY[t.bl(e4)])).code, NULL, 'many-to-one: accepted');
END $$;

CREATE FUNCTION test."F5-18 an entry and its reversal form a group with no statement line"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, 0, '[]');
  e  bigint := t.bq('2025-06-10', -700);
  rv bigint := t.reversed(e);
  e2 bigint := t.bq('2025-06-11', 700);
  e3 bigint := t.bq('2025-06-12', -700);
  r  json;
BEGIN
  RETURN NEXT is((t.m(NULL, ARRAY[t.bl(e2), t.bl(e3)])).code, 'SYNC-BNK-05', 'two entries that are not a reversal pair: refused');
  RETURN NEXT is((t.m(NULL, ARRAY[t.bl(e)])).code, 'SYNC-BNK-05', 'one line alone: refused');
  RETURN NEXT is((t.m(NULL, ARRAY[t.bl(e), t.bl(rv)])).code, NULL, 'the entry and its reversal: accepted');
  r := t.rec('2025-08-10');
  RETURN NEXT is(concat_ws(' ', json_array_length(r -> 'unmatched_ledger'), r ->> 'holds'), '2 true', 'they cancel out; the others stay listed');
END $$;

CREATE FUNCTION test."F5-19 validating a draft whose line is matched or does not equal it is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, -44,
                      jsonb_build_array(t.ln('2025-06-29', -22, 'FRAIS', 'F-1'), t.ln('2025-06-30', -22, 'FRAIS', 'F-2')));
  d1 uuid := t.fee_draft(t.sl(s, 1), 30);
  d2 uuid := t.fee_draft(t.sl(s, 2));
  e  bigint := t.bq('2025-06-30', -22);
  r  t.result;
BEGIN
  r := t.validate(d1);
  RETURN NEXT is(r.code, 'SYNC-BNK-05', 'bank lines of 33,00 for a line of 22,00: refused');
  RETURN NEXT is(r.message, 'Group doesn''t balance (difference 11,00)', 'with the difference');
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s, 2), t.bl(e)));
  r := t.validate(d2);
  RETURN NEXT is(r.code, 'SYNC-BNK-06', 'a line matched meanwhile: refused');
  RETURN NEXT is((SELECT status::text FROM core.draft_entry WHERE id = d2), 'submitted', 'the draft is not posted');
  PERFORM t.must('aya', format('SELECT core.draft_withdraw(%L)', d1));
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', d1));
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('51412', 'Banque 2')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.journal_create('BQB', 'Second bank', 'bank', '51412')$q$);
  PERFORM t.must('ilyas', t.account_set('51412', 'BQB', t.rib('0117800000999999999999')));
  r := t.validate(t.must('aya', format('SELECT bank.draft_from_line(%s, ''BANK_FEE'', %L)', t.sl(s, 1),
                                         '{"journal": "BQB", "items": [{"ht": 20, "tva_code": "T10"}]}'))::uuid);
  RETURN NEXT is(r.code, 'SYNC-BNK-05', 'its lines on a bank account of their own: refused');
END $$;

CREATE FUNCTION test."F5-20 reversing an entry with a line in an active group is blocked"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, -1000, jsonb_build_array(t.ln('2025-06-05', -1000, 'CHQ 1')));
  e bigint := t.bq('2025-06-04', -1000);
  g bigint := (t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e)])).value::bigint;
  r t.result;
BEGIN
  r := t.run('aya', format('SELECT core.entry_reverse(%s)', e));
  RETURN NEXT is(r.code, 'SYNC-INV-10', 'refused');
  RETURN NEXT is(r.message, format('Line is matched (bank group %s); unmatch it first', g), 'naming the group');
  PERFORM t.must('aya', format('SELECT bank.unmatch(%s, ''reverse it'')', g));
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_reverse(%s)', e))).code, NULL, 'once unmatched it reverses');
END $$;

CREATE FUNCTION test."F5-21 an unmatched line of an earlier month blocks the close; an account with no ledger line yet is exempt"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.stmt('2025-05-01', '2025-05-31', 0, -45, jsonb_build_array(t.ln('2025-05-31', -45, 'FRAIS')));
  PERFORM t.stmt('2025-06-01', '2025-06-30', -45, -45, '[]');
  PERFORM t.bq('2025-06-10', -50, 'OD', '7111');
  RETURN NEXT is(t.blockers('2025-06-15'), '1 bank line(s) of BMCE (5141) up to 30/06/2025 not matched',
                 'no ledger line on the account yet, but its statements: May''s line blocks June');
  RETURN NEXT is(t.blockers('2025-07-15'), 'Bank statement of BMCE (5141) missing up to 31/07/2025 | 1 bank line(s) of BMCE (5141) up to 31/07/2025 not matched',
                 'July is checked');
  RETURN NEXT is(t.blockers('2025-04-15'), '', 'not April: no ledger line, no statement starting by its end');
  UPDATE bank.account SET active = false;
  RETURN NEXT is(t.blockers('2025-06-15'), '', 'an inactive account: exempt');
END $$;

CREATE FUNCTION test."F5-22 rule priority 10 wins over priority 100"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, -30, jsonb_build_array(t.ln('2025-06-30', -30, 'Prlv Frais SMS')));
  r1 int := t.must('ilyas', 'SELECT bank.rule_set(NULL, ''FRAIS'', ''BANK_FEE'', NULL, 100)')::int;
  r2 int := t.must('ilyas', 'SELECT bank.rule_set(NULL, ''frais sms'', ''SUPP_PAY'', NULL, 10)')::int;
  r3 int := t.must('ilyas', 'SELECT bank.rule_set(NULL, ''sms'', ''BANK_FEE'', NULL, 10)')::int;
  sug text := format('SELECT bank.suggest(%s) ->> ''rule''', t.sl(s));
BEGIN
  RETURN NEXT is((t.must('aya', sug)::json ->> 'id')::int, r2, 'lowest priority first, then lowest id; case ignored');
  PERFORM t.must('ilyas', format('SELECT bank.rule_set(%s, ''frais sms'', ''SUPP_PAY'', NULL, 10, false)', r2));
  RETURN NEXT is((t.must('aya', sug)::json ->> 'id')::int, r3, 'an inactive rule is skipped');
  RETURN NEXT is((t.run('aya', 'SELECT bank.rule_set(NULL, ''x'', ''BANK_FEE'')')).code, '42501', 'finance manager only');
  RETURN NEXT is((t.run('ilyas', 'SELECT bank.rule_set(NULL, ''x'', ''NOPE'')')).code, '22023', 'an existing template');
END $$;

CREATE FUNCTION test."F5-23 voiding a statement that is not the latest, or deactivating with an unmatched line, is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s1 bigint := t.stmt('2025-05-01', '2025-05-31', 0, 0, '[]');
  s2 bigint := t.stmt('2025-06-01', '2025-06-30', 0, 10, jsonb_build_array(t.ln('2025-06-10', 10)));
  e  bigint := t.bq('2025-06-10', 10);
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT bank.statement_void(%s, ''wrong'')', s1))).code, 'SYNC-BNK-15', 'not the latest: refused');
  RETURN NEXT is((t.run('ilyas', t.account_set('5141', 'BQ', t.rib('0117800000123456789012'), false))).code, 'SYNC-BNK-16',
                 'deactivating with an unmatched line: refused');
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s2), t.bl(e)));
  RETURN NEXT is((t.run('ilyas', t.account_set('5141', 'BQ', t.rib('0117800000123456789012'), false))).code, NULL, 'all matched: deactivated');
  RETURN NEXT is((SELECT active FROM bank.account WHERE account_no = '5141'), false, 'inactive');
END $$;

CREATE FUNCTION test."F5-24 with a start difference of 1 000,00 the reconciliation still holds"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e0 bigint := t.bq('2025-05-20', 6000);
  e1 bigint := t.bq('2025-06-03', -250);
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 5000, 4750, jsonb_build_array(t.ln('2025-06-04', -250)));
  r  json;
BEGIN
  RETURN NEXT is((t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e0)])).code, 'SYNC-BNK-13', 'a line before the first statement cannot join a group');
  r := t.rec('2025-06-30');
  RETURN NEXT is(r ->> 'start_difference', '1000.00', 'start difference');
  RETURN NEXT is(concat_ws(' ', r ->> 'ledger_balance', r ->> 'statement_balance', json_array_length(r -> 'unmatched_ledger')),
                 '5750.00 4750.00 1', 'the line before S0 is outside the reconciliation');
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s), t.bl(e1)));
  r := t.rec('2025-06-30');
  RETURN NEXT is(concat_ws(' ', json_array_length(r -> 'unmatched_ledger'), json_array_length(r -> 'unmatched_statement'), r ->> 'holds'),
                 '0 0 true', '5 750,00 − 1 000,00 = 4 750,00');
END $$;

CREATE FUNCTION test."F5-26 pinned before a matched cheque: bank line unmatched"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1  bigint := t.bq('2025-06-02', 5000);
  pin bigint := (SELECT id FROM core.entry_seal WHERE entry_id = e1);
  ch  bigint := t.bq('2025-06-03', -800);
  s   bigint := t.stmt('2025-06-01', '2025-06-30', 0, 4200, jsonb_build_array(t.ln('2025-06-04', 5000), t.ln('2025-06-05', -800, 'CHQ 1')));
  r   json;
BEGIN
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s, 1), t.bl(e1)));
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s, 2), t.bl(ch)));
  r := t.rec('2025-06-30', pin);
  RETURN NEXT is(concat_ws(' ', r ->> 'ledger_balance', r ->> 'statement_balance'), '5000.00 4200.00', 'the cheque is after the pin');
  RETURN NEXT is(concat_ws(' ', r -> 'unmatched_statement' -> 0 ->> 'statement_line_id', json_array_length(r -> 'unmatched_statement'),
                           json_array_length(r -> 'unmatched_ledger')),
                 t.sl(s, 2) || ' 1 0', 'its bank line is unmatched, the cheque is not listed');
  RETURN NEXT is(r ->> 'holds', 'true', '5 000,00 − 0 − 800,00 + 0 = 4 200,00');
  r := t.rec('2025-06-30');
  RETURN NEXT is(concat_ws(' ', json_array_length(r -> 'unmatched_statement'), json_array_length(r -> 'unmatched_ledger'), r ->> 'holds'),
                 '0 0 true', 'without a pin both groups are done');
END $$;

CREATE FUNCTION test."F5-27 an entry being reversed joins no group with a bank line"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e  bigint := t.bq('2025-06-02', 5000);
  e2 bigint := t.bq('2025-06-03', 700);
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, 5700, jsonb_build_array(t.ln('2025-06-03', 5000), t.ln('2025-06-04', 700)));
  d  uuid := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
BEGIN
  RETURN NEXT is((t.m(ARRAY[t.sl(s, 1)], ARRAY[t.bl(e)])).code, 'SYNC-BNK-18', 'reversal requested');
  RETURN NEXT is((SELECT count(*) FROM json_array_elements((t.must('aya', format('SELECT bank.suggest(%s)', t.sl(s, 1)))::json) -> 'ledger_lines')),
                 0::bigint, 'not suggested');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', t.approve(d));
  RETURN NEXT is((t.m(ARRAY[t.sl(s, 1)], ARRAY[t.bl(e)])).code, 'SYNC-BNK-18', 'reversed');
  RETURN NEXT is((t.m(ARRAY[t.sl(s, 2)], ARRAY[t.bl(e2)])).code, NULL, 'another entry matches');
END $$;

CREATE FUNCTION test."F5-28 a group that appears after a reversal request blocks its validation"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e  bigint := t.bq('2025-06-02', 5000);
  s  bigint := t.stmt('2025-06-01', '2025-06-30', 0, 5000, jsonb_build_array(t.ln('2025-06-03', 5000)));
  d  uuid := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  g  bigint;
BEGIN
  -- what a match slipping past F5.17 would leave
  INSERT INTO bank.match_group (account_no, created_by) VALUES ('5141', t.uid('aya')) RETURNING id INTO g;
  INSERT INTO bank.match_member (group_id, statement_line_id) VALUES (g, t.sl(s));
  INSERT INTO bank.match_member (group_id, entry_line_id) VALUES (g, t.bl(e));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, 'SYNC-INV-10', 'validation blocked');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE reverses_entry_id = e), 0::bigint, 'nothing reversed');
END $$;

CREATE FUNCTION test."F5-29 a bank account's sub-accounts are its own, unless registered themselves"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1 bigint;
  e2 bigint;
  s  bigint;
  r  json;
BEGIN
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('51411', 'BMCE courant')$q$);
  e1 := t.bq('2025-06-02', 300, 'BQ', '51411');
  s := t.stmt('2025-06-01', '2025-06-30', 0, 300, jsonb_build_array(t.ln('2025-06-03', 300)));
  RETURN NEXT is((t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e1, '51411')])).code, NULL, 'an entry on a sub-account matches the bank account');
  r := t.rec('2025-06-30');
  RETURN NEXT is(concat_ws(' ', r ->> 'ledger_balance', r ->> 'statement_balance', r ->> 'holds'), '300.00 300.00 true', 'and reconciles');
  -- a second bank account registered under 5141 keeps its own lines
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('51412', 'Banque 2')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.journal_create('BQB', 'Second bank', 'bank', '51412')$q$);
  PERFORM t.must('ilyas', t.account_set('51412', 'BQB', t.rib('0117800000999999999999')));
  e2 := t.bq('2025-06-05', 100, 'BQB', '51412');
  r := t.rec('2025-06-30');
  RETURN NEXT is(concat_ws(' ', r ->> 'ledger_balance', json_array_length(r -> 'unmatched_ledger'), r ->> 'holds'), '300.00 0 true',
                 'the second bank''s entry is not in the first one''s reconciliation');
  RETURN NEXT is((t.m(ARRAY[t.sl(s)], ARRAY[t.bl(e2, '51412')])).code, 'SYNC-BNK-13', 'nor in its groups');
  -- a sub-account that already has entries of 51412 is not registered on its own
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('514121', 'Agence')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.journal_create('BQC', 'Branch', 'bank', '514121')$q$);
  PERFORM t.bq('2025-06-06', 50, 'BQB', '514121');
  RETURN NEXT is((t.run('ilyas', t.account_set('514121', 'BQC', t.rib('0117800000888888888888')))).code, 'SYNC-BNK-19',
                 'its entries belong to 51412: refused');
  RETURN NEXT is((t.run('ilyas', t.account_set('51412', 'BQB', t.rib('0117800000999999999999'), false))).code, NULL,
                 'a bank account with a sub-account still deactivates');
END $$;

CREATE FUNCTION test."F5-30 a balance or line that is not money with 2 decimals is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 0, 2.70, '[{"op_date": "2025-06-10", "label": "VIR", "amount": "2.700"}]')).code, '22023',
                 'an amount written 2.700: refused (G2.4)');
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 0, 2.700, jsonb_build_array(t.ln('2025-06-10', 2.70)))).code, '22023',
                 'a closing written 2.700: refused');
  RETURN NEXT is((t.run('aya', format($q$SELECT bank.statement_import('5141', %s, 'june.csv', sha256('june'::bytea), '2025-06-01', '2025-06-30',
                                         'NaN'::numeric, 'NaN'::numeric, '[{"op_date": "2025-06-03", "label": "VIR", "amount": 50}]')$q$, t.profile()))).code,
                 '22023', 'NaN balances: refused');
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 1e12, 1e12, '[]')).code, '22023', 'a balance of 10^12: refused');
  RETURN NEXT is((SELECT count(*) FROM bank.statement), 0::bigint, 'nothing stored');
  RETURN NEXT is((t.imp('2025-06-01', '2025-06-30', 0, 2.7, jsonb_build_array(t.ln('2025-06-10', 2.70)))).code, NULL, '2,70: accepted');
END $$;

CREATE FUNCTION test."F5-31 a voided statement's line gets no suggestions"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, -22, jsonb_build_array(t.ln('2025-06-04', -22, 'FRAIS')));
BEGIN
  PERFORM t.bq('2025-06-04', -22);
  PERFORM t.must('ilyas', 'SELECT bank.rule_set(NULL, ''frais'', ''BANK_FEE'')');
  RETURN NEXT is(json_array_length((t.must('aya', format('SELECT bank.suggest(%s)', t.sl(s)))::json) -> 'ledger_lines'), 1, 'suggested while live');
  PERFORM t.must('aya', format('SELECT bank.statement_void(%s, ''duplicate'')', s));
  RETURN NEXT is((t.run('aya', format('SELECT bank.suggest(%s)', t.sl(s)))).code, 'SYNC-BNK-12', 'voided: refused');
END $$;

CREATE FUNCTION test."F5-32 replacing the first statement keeps an entry and its reversal adding up"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s   bigint := t.stmt('2025-06-01', '2025-06-30', 0, 0, '[]');
  e   bigint := t.bq('2025-06-10', -700);
  rv  bigint := t.reversed(e);
  r   json;
BEGIN
  PERFORM t.must('aya', format('SELECT bank.match(NULL, ARRAY[%s, %s], NULL)', t.bl(e), t.bl(rv)));
  PERFORM t.must('aya', format('SELECT bank.statement_void(%s, ''wrong start'')', s));
  PERFORM t.stmt('2025-07-01', '2025-07-31', -700, -700, '[]');
  r := t.rec('2025-08-10');
  RETURN NEXT is(concat_ws(' ', r ->> 'start_difference', r ->> 'unmatched_ledger_total', r -> 'unmatched_ledger' -> 0 ->> 'entry_line_id'),
                 '0.00 700.00 ' || t.bl(rv), 'the June entry is in the start difference, its August reversal is unmatched');
  RETURN NEXT is(r ->> 'holds', 'true', '0,00 − 0,00 + 0,00 − 700,00 = −700,00');
END $$;

CREATE FUNCTION test."F5-33 a reconciliation outside every fiscal year is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, 100, jsonb_build_array(t.ln('2025-06-03', 100)));
  e bigint := t.bq('2025-06-02', 100);
BEGIN
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s), t.bl(e)));
  RETURN NEXT is(t.rec('2025-12-31') ->> 'holds', 'true', 'the last day of 2025 adds up');
  RETURN NEXT is((t.run('omar', 'SELECT bank.reconciliation(''5141'', ''2026-01-01'')')).code, 'SYNC-REP-01', 'a day of no fiscal year: refused');
END $$;

CREATE FUNCTION test."F5-34 a draft made from a statement line writes one audit row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-06-01', '2025-06-30', 0, -22, jsonb_build_array(t.ln('2025-06-04', -22, 'FRAIS', 'F-1')));
  d uuid := t.fee_draft(t.sl(s));
BEGIN
  RETURN NEXT is((SELECT string_agg(action, ',') FROM core.audit_log WHERE object_type = 'draft_entry' AND object_id = d::text),
                 'draft_create', 'core''s creation row only');
  RETURN NEXT is((SELECT meta FROM core.draft_entry WHERE id = d), jsonb_build_object('bank', jsonb_build_object('statement_line_id', t.sl(s))),
                 'the line is in its meta');
END $$;

CREATE FUNCTION test."F5-39 the reconciliation holds while the opening entries wait"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e  bigint := t.bq('2025-06-10', 900);
  s  bigint := t.stmt('2025-06-01', '2025-12-31', 0, 900, jsonb_build_array(t.ln('2025-06-10', 900)));
  an uuid;
  rcpt bigint;
  seal_t bigint;
  y26 int;
BEGIN
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s]::bigint[], ARRAY[%s]::bigint[], NULL)', t.sl(s), t.bl(e)));
  an := t.opening_draft();
  RETURN NEXT is(t.rec('2026-01-03') ->> 'ledger_balance', '900.00', 'the 900,00 the opening entries will carry is counted');
  RETURN NEXT is(t.rec('2026-01-03') ->> 'holds', 'true', 'so the equation holds');
  -- A 100,00 receipt of 2026 posts before them: its seal is T.
  rcpt := t.bq('2026-01-02', 100);
  seal_t := (SELECT z.id FROM core.entry_seal z WHERE z.entry_id = rcpt);
  PERFORM t.must('ilyas', t.approve(an));
  RETURN NEXT is(t.rec('2026-01-03') ->> 'ledger_balance', '1000.00', 'once they are posted, the 900,00 is counted once');
  RETURN NEXT is(t.rec('2026-01-03') ->> 'holds', 'true', 'and the equation still holds');
  -- 2026 closed with its 100,00 left unmatched (F5.27); the opening entries of 2027 wait.
  PERFORM t.stmt('2026-01-01', '2026-12-31', 900, 900, '[]');
  y26 := (SELECT y.id FROM core.fiscal_year y WHERE y.label = '2026');
  UPDATE core.period SET status = 'closed', closed_at = now(), closed_by = t.uid('ilyas') WHERE fiscal_year_id = y26;
  UPDATE core.fiscal_year SET status = 'closed', closed_at = now(), closed_by = t.uid('ilyas') WHERE id = y26;
  INSERT INTO core.fiscal_year (label, starts_on, ends_on) VALUES ('2027', '2027-01-01', '2027-12-31');
  INSERT INTO core.period (fiscal_year_id, starts_on, ends_on)
  SELECT (SELECT y.id FROM core.fiscal_year y WHERE y.label = '2027'), m::date, (m + interval '1 month - 1 day')::date
    FROM generate_series('2027-01-01'::timestamp, '2027-12-01', '1 month') m;
  UPDATE core.company SET demo_today = '2027-01-05';
  PERFORM t.must('ilyas', format('SELECT core.draft_create_system(%s)', y26), 'sync_close');
  RETURN NEXT is(t.rec('2027-01-03') ->> 'ledger_balance', '1000.00', 'with 2027''s waiting, both years are carried');
  RETURN NEXT is(t.rec('2027-01-03') ->> 'holds', 'true', 'and the equation holds');
  -- At T neither opening entry was posted: 2026 carries 2025, and 2027 carries 2026.
  RETURN NEXT is(t.rec('2027-01-03', seal_t) ->> 'ledger_balance', '1000.00', 'at a seal before both opening entries, the same');
  RETURN NEXT is(t.rec('2027-01-03', seal_t) ->> 'holds', 'true', 'and the equation holds at that seal');
  RETURN NEXT is(t.rec('2026-01-03', seal_t) ->> 'ledger_balance', '1000.00', 'as it does for a day of 2026');
END $$;

-- ---------------------------------------------------------------- the screen

CREATE FUNCTION t.bank(who text DEFAULT 'aya', acc text DEFAULT '5141') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, format('SELECT bank.screen(%L)', acc))::jsonb;

-- What the lines of the screen are offered, by date: `kind reference`.
CREATE FUNCTION t.offers(s jsonb) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN (SELECT string_agg(CASE x ->> 'side' WHEN 'books' THEN 'books ' || (x ->> 'amount') ELSE coalesce((x #>> '{match,kind}') || ' ' || coalesce(x #>> '{match,ref}', x #>> '{match,account_no}'), 'nothing') END, ' | ' ORDER BY n)
            FROM jsonb_array_elements(s -> 'rows') WITH ORDINALITY y(x, n));

-- A draft made by hand on the bank account.
CREATE FUNCTION t.bank_draft(on_date date, amount numeric, piece text, who text DEFAULT 'aya') RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must(who, format('INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (''BQ'', %L, ''By hand'', %L) RETURNING id', on_date, piece));
BEGIN
  PERFORM t.must(who, format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 1, ''5141'', %s, %s), (%L, 2, ''6131'', %s, %s)',
    d, greatest(amount, 0), greatest(-amount, 0), d, greatest(-amount, 0), greatest(amount, 0)));
  RETURN d;
END
$$;

-- The way of the steps: true when each starts where the one before ended, and the last ends at the statement's balance.
CREATE FUNCTION t.leads(s jsonb) RETURNS boolean
  LANGUAGE sql IMMUTABLE
  RETURN (SELECT bool_and(CASE WHEN n = 1 THEN x ->> 'to' = s ->> 'ledger_balance' WHEN x ->> 'kind' = 'bank' THEN x ->> 'to' = before AND x ->> 'to' = s ->> 'statement_balance' ELSE x ->> 'from' = before END)
            FROM (SELECT x, n, lag(x ->> 'to') OVER (ORDER BY n) AS before FROM jsonb_array_elements(s -> 'steps') WITH ORDINALITY y(x, n)) z);

CREATE FUNCTION test."F5-41 the screen of a bank account"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  a bigint;
  k bigint;
BEGIN
  RETURN NEXT is((t.bank() -> 'statement') || jsonb_build_object('n', jsonb_array_length(t.bank() -> 'rows')), 'null'::jsonb || '{"n": 0}'::jsonb, 'no statement yet');
  k := t.stmt('2025-05-01', '2025-05-31', 1000, 1300, jsonb_build_array(t.ln('2025-05-10', 300, 'VIR ONE')));
  a := t.bq('2025-05-10', 300);
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s])', t.sl(k), t.bl(a)));
  k := t.stmt('2025-06-01', '2025-06-30', 1300, 1445, jsonb_build_array(t.ln('2025-06-05', 200, 'VIR TWO'), t.ln('2025-06-20', -55, 'FRAIS')));
  a := t.bq('2025-06-05', 200);
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s])', t.sl(k), t.bl(a)));
  PERFORM t.bq('2025-06-28', -70);
  s := t.bank('omar');
  RETURN NEXT is(concat_ws(' ', s ->> 'open', s ->> 'waits', s ->> 'reconciled', s #>> '{matched,lines}', s #>> '{matched,amount}', s ->> 'even'), '1 1 2025-05-31 1 200.00 false', 'the band, what waits, and up to when it is reconciled');
  RETURN NEXT is(t.offers(s), 'nothing | books -70.00', 'one line on each side');
  RETURN NEXT is(s ->> 'statement_balance' || ' ' || t.leads(s), '1445.00 true', 'the steps lead from the books to the statement');
  RETURN NEXT is((SELECT string_agg((x ->> 'kind') || ' ' || (x ->> 'amount'), ', ' ORDER BY n) FROM jsonb_array_elements(s -> 'steps') WITH ORDINALITY y(x, n)),
    'books 430.00, start 1000.00, statement -55.00, waits 70.00, bank 1445.00', 'the start difference, the line, the entry');
  a := t.bq('2025-06-20', -55);
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s])', t.sl(k, 2), t.bl(a)));
  s := t.bank();
  RETURN NEXT is(concat_ws(' ', s ->> 'open', s ->> 'even', s #>> '{matched,lines}'), '0 false 2', 'no line waits, but the two were apart from the start');
  PERFORM t.must('aya', format('SELECT bank.unmatch(%s, ''Wrong'')', bank.group_of_statement_line(t.sl(k, 2))));
  RETURN NEXT is(t.bank() #>> '{matched,amount}', '200.00', 'a group undone is no longer in the band');
  RETURN NEXT is((t.run('aya', 'SELECT bank.screen(''5999'')')).code || ' ' || (t.run('admin', 'SELECT bank.screen()')).code, 'P0002 42501', 'no such account; the administrator has none');
END $$;

CREATE FUNCTION test."F5-42 many lines waiting make one step a side"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
BEGIN
  PERFORM t.stmt('2025-06-01', '2025-06-30', 0, 15, (SELECT jsonb_agg(t.ln('2025-06-05', n, 'L' || n)) FROM generate_series(1, 5) n));
  PERFORM t.bq('2025-06-21', -10 * n) FROM generate_series(1, 4) n;
  s := t.bank();
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'kind', x ->> 'count', x ->> 'amount'), ', ' ORDER BY n) FROM jsonb_array_elements(s -> 'steps') WITH ORDINALITY y(x, n)),
    'books -100.00, statement 5 15.00, waits 4 100.00, bank 15.00', 'five lines, four entries');
  RETURN NEXT is(t.leads(s), true, 'and they lead there');
END $$;

CREATE FUNCTION test."F5-43 what a line is offered: an entry, a draft, an invoice, each to one line"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k bigint;
  e bigint;
  d uuid;
  i uuid;
  j uuid;
  s jsonb;
  sale text := 'SELECT inv.invoice_create(%L)';
BEGIN
  UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
  INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES ('customer', 'Souk Alimentation', true, '000000000000388', 'x', 'Rabat'), ('customer', 'Amine', false, NULL, 'x', 'Fes');
  k := t.stmt('2025-06-01', '2025-06-30', 0, 720, jsonb_build_array(t.ln('2025-06-10', 240, 'VIR SOUK'), t.ln('2025-06-12', 240, 'VIR INCONNU'), t.ln('2025-06-20', 240, 'VIR AUTRE')));
  i := t.must('aya', format(sale, jsonb_build_object('kind', 'sale', 'party_id', t.party('Souk Alimentation'), 'invoice_date', '2025-06-02', 'items', '[{"description": "x", "quantity": 1, "unit_price": 200, "tva_code": "T20", "account_no": "7111"}]'::jsonb)))::uuid;
  j := (SELECT draft_id FROM inv.invoice WHERE id = i);
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', j));
  PERFORM t.must('ilyas', t.approve(j));
  RETURN NEXT is(t.offers(t.bank()), 'invoice FAC-2025-0001 | nothing | nothing', 'the invoice, once: to the line that names its customer');
  d := t.bank_draft('2025-06-11', 240, 'D-1');
  RETURN NEXT is(t.offers(t.bank()), 'draft D-1 | invoice FAC-2025-0001 | nothing', 'the draft before the invoice; the invoice, the only one of its amount, to the next');
  e := t.bq('2025-06-13', 240);
  s := t.bank();
  RETURN NEXT is((s #>> '{rows,0,match,kind}') || ' ' || (s #>> '{rows,0,match,days}') || ' ' || jsonb_array_length(s -> 'rows'), 'entry 3 3', 'the entry before the draft, 3 days apart, and it is not listed again, though it comes after the line');
  RETURN NEXT is((s #>> '{rows,1,match,kind}') || ' ' || (s #>> '{rows,1,match,tied}') || ' ' || (s #>> '{rows,1,match,mine}') || ' ' || (t.bank('ilyas') #>> '{rows,1,match,mine}'), 'draft false true false', 'the draft to the next line, hers and not his');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', d));
  PERFORM t.must('aya', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''V'', date => ''2025-07-20'')', t.party('Souk Alimentation'), jsonb_build_array(jsonb_build_object('invoice_id', i))));
  RETURN NEXT is(t.bank() #>> '{rows,1,match}', NULL, 'an invoice with a payment on its way is not offered');
  RETURN NEXT is(t.bank() #>> '{rows,2,match}', NULL, 'an entry 7 days away is not either');
  PERFORM t.must('aya', format('SELECT core.entry_reverse(%s)', e));
  RETURN NEXT is(t.bank() #>> '{rows,0,match}', NULL, 'nor an entry being reversed');
  FOREACH j IN ARRAY ARRAY[t.party('Souk Alimentation'), t.party('Amine')] LOOP
    i := t.must('aya', format(sale, jsonb_build_object('kind', 'sale', 'party_id', j, 'invoice_date', '2025-06-03', 'items', '[{"description": "x", "quantity": 1, "unit_price": 200, "tva_code": "T20", "account_no": "7111"}]'::jsonb)))::uuid;
    d := (SELECT draft_id FROM inv.invoice WHERE id = i);
    PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
    PERFORM t.must('ilyas', t.approve(d));
  END LOOP;
  s := t.bank();
  RETURN NEXT is((s #>> '{rows,0,match,party}') || ' ' || coalesce(s #>> '{rows,1,match,party}', 'none'), 'Souk Alimentation none', 'two invoices of one amount: the one named, or none');
END $$;

CREATE FUNCTION test."F5-44 a line nothing explains is proposed what one like it went to"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k bigint;
  e bigint;
BEGIN
  k := t.stmt('2025-06-01', '2025-06-30', 0, -165, jsonb_build_array(t.ln('2025-06-05', -65, 'FRAIS TENUE 05/2025'), t.ln('2025-06-20', -70, 'Frais tenue 06/2025'), t.ln('2025-06-21', -30, 'COMMISSION X')));
  e := t.bq('2025-06-05', -65);
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s])', t.sl(k), t.bl(e)));
  RETURN NEXT is(t.offers(t.bank()), 'like 6131 | nothing', 'the account of the last line that reads alike');
  PERFORM t.must('ilyas', 'SELECT bank.rule_set(NULL, ''commission'', ''BANK_FEE'', ''6147'', 10, true)');
  RETURN NEXT is(t.offers(t.bank()), 'like 6131 | like 6147', 'the account of a bank rule');
  RETURN NEXT is(bank.label_key('  C.B. 12-06 n°77 Café ') || '|' || bank.label_key('2025/06'), 'c b n café|', 'letters alone');
END $$;

CREATE FUNCTION test."F5-45 an entry from a line, its TVA taken out of it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k   bigint;
  e   jsonb;
  bad text;
  n   bigint;
  r   t.result;
BEGIN
  k := t.stmt('2025-06-01', '2025-06-30', 0, -65, jsonb_build_array(t.ln('2025-06-05', -65, 'FRAIS', 'R-7')));
  n := (SELECT count(*) FROM core.draft_entry);
  e := t.must('aya', format('SELECT bank.line_entry(%s, ''6147'', NULL, ''T10'')', t.sl(k)))::jsonb;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'account_no', x ->> 'debit', x ->> 'credit'), ' | ' ORDER BY o) FROM jsonb_array_elements(e -> 'lines') WITH ORDINALITY y(x, o)), '6147 59.09 0.00 | 34552 5.91 0.00 | 5141 0.00 65.00', 'the expense, its TVA, the bank');
  RETURN NEXT is((e #>> '{draft,piece_ref}') || ' ' || (e #>> '{draft,label}') || ' ' || (SELECT count(*) - n FROM core.draft_entry), 'R-7 FRAIS 0', 'its reference and label; nothing written');
  RETURN NEXT is((t.run('aya', format('SELECT bank.line_entry(%s, ''5161'', NULL, ''T10'')', t.sl(k)))).code || ' ' || (t.run('ilyas', format('SELECT bank.line_entry(%s, ''6147'')', t.sl(k)))).code, '22023 42501', 'no TVA on a cash account; the accountant''s');
  RETURN NEXT is((t.must('aya', format('SELECT bank.line_entry(%s, ''4411'')', t.sl(k)))::jsonb ->> 'needs_party'), 'true', 'a supplier account asks whose');
  PERFORM t.must('ilyas', 'SELECT core.tva_rate_add(''T10'', 0.2, ''2025-06-20'', ''later'')');
  RETURN NEXT is(t.must('aya', format('SELECT bank.line_entry(%s, ''6147'', NULL, ''T10'')', t.sl(k)))::jsonb #>> '{lines,1,debit}', '5.91', 'the rate of its day');
  -- 200 amounts at each rate, saved then checked as the submit would
  k := t.stmt('2025-07-01', '2025-07-31', -65, -65 - 40200 * 0.37, (SELECT jsonb_agg(t.ln('2025-07-05', -round(g * 2 * 0.37, 2), 'L')) FROM generate_series(1, 200) g));
  SELECT string_agg(DISTINCT x.why, ', ') INTO bad FROM (
    SELECT c.code || ' ' || l.amount || ' ' || (p ->> 'code') || ' ' || (p ->> 'message') AS why
      FROM bank.statement_line l CROSS JOIN (VALUES ('T7'), ('T10'), ('T14'), ('T20')) c(code)
      CROSS JOIN LATERAL (SELECT t.must('aya', format('SELECT bank.line_entry(%s, ''6147'', NULL, %L)', l.id, c.code))::jsonb -> 'draft' AS d) v
      CROSS JOIN LATERAL jsonb_array_elements(t.must('aya', format('SELECT core.draft_check(%L)', v.d))::jsonb -> 'problems') p
     WHERE l.statement_id = k AND p ->> 'severity' = 'block') x;
  RETURN NEXT is(bad, NULL, 'no amount and no rate gives a draft that submit would stop');
END $$;

CREATE FUNCTION test."F5-46 a draft tied to the line it books"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k bigint := t.stmt('2025-06-01', '2025-06-30', 0, -200, jsonb_build_array(t.ln('2025-06-05', -100, 'A'), t.ln('2025-06-06', -100, 'B')));
  a uuid := t.bank_draft('2025-06-05', -100, 'A-1');
  b uuid := t.bank_draft('2025-06-05', -100, 'B-1');
  c uuid := t.bank_draft('2025-06-05', -99, 'C-1');
  y uuid := t.bank_draft('2025-06-05', -100, 'Y-1', 'youssef');
  tie text := 'SELECT bank.draft_link(%L, %s)';
  e bigint;
BEGIN
  RETURN NEXT is((t.run('aya', format(tie, c, t.sl(k)))).code, 'SYNC-BNK-05', 'another amount');
  RETURN NEXT is((t.run('aya', format(tie, y, t.sl(k)))).code, 'SYNC-PERM-01', 'another accountant''s');
  PERFORM t.must('aya', format(tie, a, t.sl(k)));
  RETURN NEXT is(t.bank() #>> '{rows,0,match,tied}', 'true', 'tied');
  RETURN NEXT is((t.run('aya', format(tie, b, t.sl(k)))).code || ' ' || (t.run('aya', format(tie, a, t.sl(k, 2)))).code, 'SYNC-BNK-06 SYNC-BNK-06', 'one draft a line, one line a draft');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', b));
  RETURN NEXT is((t.run('aya', format(tie, b, t.sl(k, 2)))).code, 'SYNC-ECR-10', 'a submitted draft');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', a));
  e := t.must('ilyas', t.approve(a))::bigint;
  RETURN NEXT is(bank.group_of_statement_line(t.sl(k)), bank.group_of_entry_line(t.bl(e)), 'validated: matched');
  RETURN NEXT is((t.run('ilyas', format(tie, b, t.sl(k, 2)))).code, '42501', 'the accountant''s');
  RETURN NEXT is((SELECT count(*)::int FROM core.audit_log WHERE action = 'bank_draft_link'), 1, 'one audit row for the one that went through');
END $$;

CREATE FUNCTION test."F5-47 a match by hand is added up before it is made"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k bigint := t.stmt('2025-06-01', '2025-06-30', 0, 900, jsonb_build_array(t.ln('2025-06-05', 500, 'A'), t.ln('2025-06-06', 400, 'B')));
  a bigint := t.bq('2025-06-05', 300);
  b bigint := t.bq('2025-06-05', 200);
  say text := 'SELECT bank.match_check(%L, %L)';
  c jsonb;
BEGIN
  a := t.bl(a);
  b := t.bl(b);
  c := t.must('aya', format(say, ARRAY[t.sl(k)], ARRAY[a, b]))::jsonb;
  RETURN NEXT is(concat_ws(' ', c ->> 'statement', c ->> 'books', c ->> 'apart', c ->> 'ready'), '500.00 500.00 0.00 true', 'one line, two entries');
  c := t.must('aya', format(say, ARRAY[t.sl(k, 2)], ARRAY[a, b]))::jsonb;
  RETURN NEXT is((c ->> 'apart') || ' ' || (c ->> 'ready'), '100.00 false', 'another line');
  c := t.must('aya', format(say, ARRAY[t.sl(k), t.sl(k, 2)], ARRAY[a, b]))::jsonb;
  RETURN NEXT is(c ->> 'ready', 'false', 'two against two');
  PERFORM t.bq('2025-06-05', 400);
  c := t.must('aya', format(say, ARRAY[t.sl(k), t.sl(k, 2)], ARRAY[a, b, (SELECT max(id) FROM core.entry_line WHERE account_no = '5141')]))::jsonb;
  RETURN NEXT is((c ->> 'apart') || ' ' || (c ->> 'ready'), '0.00 false', 'the same sums, many on both sides');
  c := t.must('aya', format(say, ARRAY[t.sl(k)], '{}'::bigint[]))::jsonb;
  RETURN NEXT is(c ->> 'ready', 'false', 'one side alone');
END $$;

CREATE FUNCTION test."F5-50 an invoice is offered by the party the label names best, and never one something waits on"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  buy constant text := 'SELECT inv.invoice_create(%L)';
  ids uuid[];
  i   uuid;
  p   text;
  s   jsonb;
BEGIN
  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('supplier', 'Garage Atlas', true, '000000000000291'), ('supplier', 'Garage Nour SARL', true, '000000000000388'), ('supplier', 'Garage Rif', false, NULL);
  PERFORM t.stmt('2025-06-01', '2025-06-30', 0, -4800, jsonb_build_array(t.ln('2025-06-10', -1200, 'VIR GARAGE NOUR'), t.ln('2025-06-11', -1200, 'VIR GARAGE'), t.ln('2025-06-12', -1200, 'VIR GARAGE RIF'), t.ln('2025-06-13', -1200, 'PRLV SARL')));
  FOREACH p IN ARRAY ARRAY['Garage Atlas', 'Garage Nour SARL'] LOOP
    i := t.must('aya', format(buy, jsonb_build_object('kind', 'purchase', 'party_id', t.party(p), 'supplier_number', 'G-' || p, 'invoice_date', CASE p WHEN 'Garage Atlas' THEN '2025-06-02' ELSE '2025-06-05' END,
      'items', '[{"description": "x", "quantity": 1, "unit_price": 1000, "tva_code": "T20", "account_no": "6111"}]'::jsonb)))::uuid;
    PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', (SELECT draft_id FROM inv.invoice WHERE id = i)));
    PERFORM t.must('ilyas', t.approve((SELECT draft_id FROM inv.invoice WHERE id = i)));
    ids := ids || i;
  END LOOP;
  s := t.bank();
  RETURN NEXT is(t.offers(s), 'invoice G-Garage Nour SARL | nothing | nothing | nothing', 'the whole name, not its first word; two parties named as well, another one named better, or a legal form alone: none');
  RETURN NEXT is(s #>> '{rows,0,match,named}', 'true', 'the label says who');
  -- one left: a reversal waits on the other
  PERFORM t.must('aya', format('SELECT core.entry_reverse(%s)', (SELECT entry_id FROM inv.v_invoice WHERE id = ids[2])));
  s := t.bank();
  RETURN NEXT is(t.offers(s), 'nothing | invoice G-Garage Atlas | nothing | nothing', 'one being reversed is not offered, nor another party in its place');
  RETURN NEXT is(s #>> '{rows,1,match,named}', 'false', 'the label does not say which garage: the screen does');
  PERFORM t.must('aya', format('SELECT inv.credit_note_create(%L, ''{"supplier_number": "AV-1", "items": [{"line_no": 1, "quantity": 1}]}'')', ids[1]));
  RETURN NEXT is(t.offers(t.bank()), 'nothing | nothing | nothing | nothing', 'nor one a credit note waits on');
END $$;

CREATE FUNCTION test."F5-53 between two years it reads the bank at the latest end"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
BEGIN
  UPDATE core.company SET demo_today = '2026-01-05';
  PERFORM t.bq('2025-12-29', 400);
  PERFORM t.stmt('2025-12-01', '2025-12-31', 0, 400, jsonb_build_array(t.ln('2025-12-30', 400, 'VIR CLIENT')));
  s := t.bank();
  RETURN NEXT is(concat_ws('/', s ->> 'as_of', s ->> 'statement_balance', s ->> 'ledger_balance', s ->> 'open'), '2026-01-05/400.00/400.00/1', 'the balances of 31/12/2025, and its line still waiting');
  RETURN NEXT is(s #>> '{rows,0,match,kind}', 'entry', 'with the entry it could be');
END $$;

CREATE FUNCTION test."F5-54 Settings reads the last lines of the statements, and which have their entry"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint := t.stmt('2025-05-01', '2025-05-31', 0, 70, jsonb_build_array(t.ln('2025-05-10', 100, 'VIR'), t.ln('2025-05-12', -30, 'FRAIS CARTE')));
  e bigint;
  g bigint;
  q constant text := $q$SELECT string_agg(concat_ws(' ', x ->> 'label', x ->> 'amount', x ->> 'matched'), ', ') FROM json_array_elements(bank.settings_lines()) x$q$;
BEGIN
  RETURN NEXT is(t.must('ilyas', q), 'FRAIS CARTE -30.00 false, VIR 100.00 false', 'the latest first, as text');
  e := t.bq('2025-05-10', 100);
  g := t.must('aya', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', t.sl(s), t.bl(e)))::bigint;
  RETURN NEXT is(t.must('ilyas', q), 'FRAIS CARTE -30.00 false, VIR 100.00 true', 'matched');
  PERFORM t.must('aya', format('SELECT bank.unmatch(%s, %L)', g, 'Wrong entry'));
  RETURN NEXT is(t.must('ilyas', q), 'FRAIS CARTE -30.00 false, VIR 100.00 false', 'and not any more');
  PERFORM t.must('aya', format('SELECT bank.statement_void(%s, %L)', s, 'Wrong file'));
  RETURN NEXT is(t.must('ilyas', q), NULL, 'a voided statement has none');
  RETURN NEXT is(concat_ws(' ', (t.run('aya', 'SELECT bank.settings_lines()')).code, (t.run('omar', 'SELECT bank.settings_lines()')).code), '42501 42501', 'the Finance manager''s alone');
END $$;

CREATE FUNCTION test."F5-55 the statements before a new one, and whether it adds up before it is sent"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q constant text := $q$SELECT string_agg(concat_ws(' ', x ->> 'date_from', x ->> 'closing', x ->> 'whole'), ', ') FROM json_array_elements(bank.statements('5141')) x$q$;
  s bigint;
BEGIN
  RETURN NEXT is(t.must('aya', q), NULL, 'none yet');
  PERFORM t.stmt('2025-05-02', '2025-05-31', 0, 70, jsonb_build_array(t.ln('2025-05-10', 70)));
  PERFORM t.stmt('2025-06-01', '2025-06-27', 70, 50, jsonb_build_array(t.ln('2025-06-10', -20)));
  s := t.stmt('2025-06-28', '2025-06-30', 50, 60, jsonb_build_array(t.ln('2025-06-29', 10)));
  RETURN NEXT is(t.must('aya', q), '2025-05-02 70.00 true, 2025-06-01 50.00 false, 2025-06-28 60.00 false', 'the oldest first; the first of an account may start after the 1st, the rest of a month is not the month');
  PERFORM t.must('aya', format('SELECT bank.statement_void(%s, %L)', s, 'Wrong file'));
  RETURN NEXT is(t.must('aya', q), '2025-05-02 70.00 true, 2025-06-01 50.00 false', 'a voided one is gone');
  RETURN NEXT is(t.must('aya', $q$SELECT bank.statement_check(130857.40, 130157.40, ARRAY[-5160, 4200, 320, -60])$q$)::jsonb, '{"total": "-700.00", "apart": "0.00", "even": true}'::jsonb, 'it adds up');
  RETURN NEXT is(t.must('aya', $q$SELECT bank.statement_check(100, 50, ARRAY[-20.5])$q$)::jsonb, '{"total": "-20.50", "apart": "29.50", "even": false}'::jsonb, 'or how far it is');
  RETURN NEXT is(concat_ws(' ', (t.run('ilyas', q)).code, (t.run('omar', 'SELECT bank.statement_check(0, 0, NULL)')).code), '42501 42501', 'the accountant''s alone');
END $$;
