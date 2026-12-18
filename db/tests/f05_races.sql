-- Bank tests where two users act at the same moment (P4.1). They commit, so this file has its own data.

UPDATE core.company SET demo_today = '2025-08-10';

SELECT t.must('kenza', format('SELECT bank.account_set(''5141'', ''BQ'', ''BMCE'', %L)',
                              '0117800000123456789012' || lpad((97 - ('0117800000123456789012'::numeric * 100) % 97)::text, 2, '0')));
SELECT t.must('kenza', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object(
  'account_no', '5141', 'name', 'BMCE CSV', 'delimiter', ';', 'encoding', 'utf-8', 'date_format', 'dd/mm/yyyy',
  'decimal_sep', ',', 'col_date', 1, 'col_label', 2, 'col_amount', 3)));

-- A posted receipt of `amount` on `acc` (in `journal`), dated `on_date`; returns its bank line.
CREATE FUNCTION t.receipt(on_date date, amount numeric, journal text DEFAULT 'BQ', acc text DEFAULT '5141') RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''Receipt'', ''R-1'') RETURNING id', journal, on_date));
  e bigint;
BEGIN
  PERFORM t.must('salma', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%1$L, 1, %3$L, %2$s, 0), (%1$L, 2, ''7111'', 0, %2$s)',
    d, amount, acc));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  e := t.must('kenza', t.approve(d))::bigint;
  RETURN (SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = acc);
END
$$;

-- Another bank account under 5141, with its bank journal and an import profile.
CREATE FUNCTION t.bank(acc text, journal text) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  first22 text := rpad('011780' || acc, 22, '0');
BEGIN
  PERFORM t.must('salma', format('INSERT INTO core.account (number, label) VALUES (%L, %L)', acc, 'Bank ' || acc));
  PERFORM t.must('kenza', format('SELECT core.journal_create(%L, %L, ''bank'', %L)', journal, 'Bank ' || acc, acc));
  PERFORM t.must('kenza', format('SELECT bank.account_set(%L, %L, ''CIH'', %L)', acc, journal,
                                 first22 || lpad((97 - (first22::numeric * 100) % 97)::text, 2, '0')));
  PERFORM t.must('kenza', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object(
    'account_no', acc, 'name', 'CSV ' || acc, 'delimiter', ';', 'encoding', 'utf-8', 'date_format', 'dd/mm/yyyy',
    'decimal_sep', ',', 'col_date', 1, 'col_label', 2, 'col_amount', 3)));
END
$$;

-- Imports a statement of `acc` as Salma; returns its id.
CREATE FUNCTION t.stmt_of(acc text, date_from date, date_to date, opening numeric, closing numeric, lines jsonb) RETURNS bigint
  LANGUAGE sql
  RETURN (t.must('salma', format('SELECT bank.statement_import(%L, %s, %L, sha256(convert_to(%L, ''UTF8'')), %L, %L, %s, %s, %L) ->> ''statement_id''',
            acc, (SELECT min(id) FROM bank.import_profile WHERE account_no = acc), acc || '-' || date_from || '.csv', lines::text,
            date_from, date_to, opening, closing, lines)))::bigint;

-- Two receipts of 500,00 and one bank line of 500,00 that either could match.
SELECT t.receipt('2025-06-02', 500);
SELECT t.receipt('2025-06-03', 500);
SELECT t.must('salma', format('SELECT bank.statement_import(''5141'', %s, ''releve-juin.csv'', sha256(''juin''::bytea), %L, %L, 0, 500, %L)',
                              (SELECT min(id) FROM bank.import_profile), '2025-06-01', '2025-06-30',
                              '[{"op_date": "2025-06-04", "label": "VIREMENT", "amount": 500}]'));

CREATE FUNCTION test."F5-25 two matches of one bank line at once: one group"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  sl bigint := (SELECT min(id) FROM bank.statement_line);
  e1 bigint := (SELECT min(id) FROM core.entry_line WHERE account_no = '5141');
  e2 bigint := (SELECT max(id) FROM core.entry_line WHERE account_no = '5141');
  r  record;
BEGIN
  r := t.race('salma', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', sl, e1),
              'youssef', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', sl, e2));
  RETURN NEXT ok(r.blocked, 'the second match waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first matches');
  RETURN NEXT is((r.second).code, 'SYNC-BNK-06', 'the second is refused');
  RETURN NEXT is((SELECT count(*) FROM bank.match_member WHERE statement_line_id = sl), 1::bigint, 'the line is in one group');
END $$;

CREATE FUNCTION test."F5-35 a draft from a line, or a second void, while its statement is voided: refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  bigint;
  sl bigint;
  r  record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.bank('51413', 'BQC')$q$);
  s := (t.on('s', 'postgres', $q$SELECT t.stmt_of('51413', '2025-06-01', '2025-06-30', 0, -22, '[{"op_date": "2025-06-04", "label": "FRAIS", "amount": -22}]')$q$)).value::bigint;
  PERFORM t.disconnect('s');
  sl := (SELECT id FROM bank.statement_line WHERE statement_id = s);
  r := t.race('salma', format('SELECT bank.statement_void(%s, ''wrong file'')', s),
              'youssef', format($q$SELECT bank.draft_from_line(%s, 'BANK_FEE', '{"items": [{"ht": 20, "tva_code": "T10"}]}')$q$, sl));
  RETURN NEXT ok(r.blocked, 'the draft waits for the void');
  RETURN NEXT is((r.first).code, NULL, 'voided');
  RETURN NEXT is((r.second).code, 'SYNC-BNK-12', 'the draft then finds the statement voided');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry WHERE meta -> 'bank' ->> 'statement_line_id' = sl::text), 0::bigint, 'no draft');
  PERFORM t.connect('s');
  s := (t.on('s', 'postgres', $q$SELECT t.stmt_of('51413', '2025-06-01', '2025-06-30', 0, -22, '[{"op_date": "2025-06-04", "label": "FRAIS", "amount": -22}]')$q$)).value::bigint;
  PERFORM t.disconnect('s');
  r := t.race('salma', format('SELECT bank.statement_void(%s, ''duplicate'')', s), 'youssef', format('SELECT bank.statement_void(%s, ''wrong'')', s));
  RETURN NEXT ok(r.blocked, 'the second void waits for the first');
  RETURN NEXT is((r.second).code, 'SYNC-ECR-10', 'then finds it voided');
END $$;

CREATE FUNCTION test."F5-36 a reversal request and a match of its entry at once: the match waits and is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  bigint;
  bl bigint;
  e  bigint;
  r  record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.bank('51414', 'BQD')$q$);
  s := (t.on('s', 'postgres', $q$SELECT t.stmt_of('51414', '2025-07-01', '2025-07-31', 0, 500, '[{"op_date": "2025-07-04", "label": "VIREMENT", "amount": 500}]')$q$)).value::bigint;
  bl := (t.on('s', 'postgres', $q$SELECT t.receipt('2025-07-02', 500, 'BQD', '51414')$q$)).value::bigint;
  PERFORM t.disconnect('s');
  e := (SELECT entry_id FROM core.entry_line WHERE id = bl);
  r := t.race('salma', format('SELECT core.entry_reverse(%s)', e),
              'youssef', format('SELECT bank.match(ARRAY[%s], ARRAY[%s], NULL)', (SELECT id FROM bank.statement_line WHERE statement_id = s), bl));
  RETURN NEXT ok(r.blocked, 'the match waits for the reversal request');
  RETURN NEXT is((r.first).code, NULL, 'the reversal is requested');
  RETURN NEXT is((r.second).code, 'SYNC-BNK-18', 'the match then sees it');
  RETURN NEXT is(bank.group_of_entry_line(bl), NULL, 'no group');
END $$;

CREATE FUNCTION test."F5-37 two managers edit one setting at once: each audit row shows what it replaced"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p   int := (SELECT min(id) FROM bank.import_profile WHERE account_no = '5141');
  rid int;
  r   record;
BEGIN
  r := t.race('kenza', format($q$SELECT bank.profile_set(%s, '{"name": "June CSV"}')$q$, p),
              'hicham', format($q$SELECT bank.profile_set(%s, '{"header_rows": 2}')$q$, p));
  RETURN NEXT ok(r.blocked, 'the second edit waits for the first');
  RETURN NEXT is((SELECT concat_ws(' ', name, header_rows) FROM bank.import_profile WHERE id = p), 'June CSV 2', 'both edits are kept');
  RETURN NEXT is((SELECT before ->> 'name' FROM core.audit_log WHERE action = 'bank_profile_set' AND object_id = p::text ORDER BY id DESC LIMIT 1),
                 'June CSV', 'the second row shows the first edit as what it replaced');
  PERFORM t.connect('s');
  rid := (t.on('s', 'kenza', $q$SELECT bank.rule_set(NULL, 'fee', 'BANK_FEE', NULL, 100, true)$q$)).value::int;
  PERFORM t.disconnect('s');
  r := t.race('kenza', format($q$SELECT bank.rule_set(%s, 'fee', 'BANK_FEE', NULL, 10, true)$q$, rid),
              'hicham', format($q$SELECT bank.rule_set(%s, 'fee', 'BANK_FEE', NULL, 20, true)$q$, rid));
  RETURN NEXT ok(r.blocked, 'the second rule edit waits');
  RETURN NEXT is((SELECT concat_ws(' → ', before ->> 'priority', after ->> 'priority') FROM core.audit_log
                   WHERE action = 'bank_rule_set' AND object_id = rid::text ORDER BY id DESC LIMIT 1), '10 → 20', 'its row reads 10 → 20');
END $$;

CREATE FUNCTION test."F5-38 the close check waits for a void under way and sees its result"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s bigint;
  r record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.bank('51415', 'BQE')$q$);
  s := (t.on('s', 'postgres', $q$SELECT t.stmt_of('51415', '2025-06-01', '2025-06-30', 0, 100, '[{"op_date": "2025-06-03", "label": "VIREMENT", "amount": 100}]')$q$)).value::bigint;
  PERFORM t.on('s', 'postgres', $q$SELECT t.receipt('2025-06-02', 100, 'BQE', '51415')$q$);
  PERFORM t.disconnect('s');
  r := t.race('salma', format('SELECT bank.statement_void(%s, ''wrong file'')', s),
              'kenza', format('SELECT array_to_string(core.period_blockers(%s), '' | '')', t.month('2025-06-15')));
  RETURN NEXT ok(r.blocked, 'the check waits for the void');
  RETURN NEXT is((r.second).value, 'Bank statement of CIH (51415) missing up to 30/06/2025', 'then sees June uncovered, not its voided line');
END $$;

-- A submitted draft of a receipt of `amount` on `acc` in `journal`; returns its id.
CREATE FUNCTION t.receipt_draft(on_date date, amount numeric, journal text, acc text) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''Receipt'', ''R-1'') RETURNING id', journal, on_date));
BEGIN
  PERFORM t.must('salma', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%1$L, 1, %3$L, %2$s, 0), (%1$L, 2, ''7111'', 0, %2$s)',
    d, amount, acc));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN d;
END
$$;

-- The statement that registers `acc` as a bank account with its journal.
CREATE FUNCTION t.register(acc text, journal text) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('SELECT bank.account_set(%L, %L, ''CIH'', %L)', acc, journal,
                rpad('011780' || acc, 22, '0') || lpad((97 - (rpad('011780' || acc, 22, '0')::numeric * 100) % 97)::text, 2, '0'));

CREATE FUNCTION test."F5-40 a sub-account registered while its first entry posts"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d  uuid;
  r  record;
  v  text;
  st text := $q$SELECT string_agg(account_no || ' ' || coalesce(bank.account_of(account_no), '-'), ', ' ORDER BY account_no)
                  FROM core.entry_line WHERE account_no LIKE '5141_1'$q$;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.bank('51415', 'BQE')$q$);
  PERFORM t.on('s', 'salma', $q$INSERT INTO core.account (number, label) VALUES ('514151', 'Agence'), ('514161', 'Agence')$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.bank('51416', 'BQG')$q$);
  PERFORM t.on('s', 'kenza', $q$SELECT core.journal_create('BQF', 'Branch', 'bank', '514151')$q$);
  PERFORM t.on('s', 'kenza', $q$SELECT core.journal_create('BQH', 'Branch', 'bank', '514161')$q$);
  d := (t.on('s', 'postgres', $q$SELECT t.receipt_draft('2025-06-06', 50, 'BQE', '514151')$q$)).value::uuid;
  PERFORM t.disconnect('s');
  r := t.race('kenza', t.approve(d), 'hicham', t.register('514151', 'BQF'));
  RETURN NEXT ok(r.blocked, 'the registration waits for the validation');
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,SYNC-BNK-19)', 'validation first: the registration is refused');
  EXECUTE st INTO v;
  RETURN NEXT is(v, '514151 51415', 'the 50,00 stays with 51415');
  PERFORM t.connect('s');
  d := (t.on('s', 'postgres', $q$SELECT t.receipt_draft('2025-06-06', 50, 'BQG', '514161')$q$)).value::uuid;
  PERFORM t.disconnect('s');
  r := t.race('hicham', t.register('514161', 'BQH'), 'kenza', t.approve(d));
  RETURN NEXT ok(r.blocked, 'the validation waits for the registration');
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,)', 'registration first: both go through');
  EXECUTE st INTO v;
  RETURN NEXT is(v, '514151 51415, 514161 514161', 'and the new 50,00 belongs to 514161 once');
END $$;
