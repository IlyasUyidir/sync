-- Bank tests where two users act at the same moment (P4.1). They commit, so this file has its own data.

UPDATE core.company SET demo_today = '2025-08-10';

SELECT t.must('kenza', format('SELECT bank.account_set(''5141'', ''BQ'', ''BMCE'', %L)',
                              '0117800000123456789012' || lpad((97 - ('0117800000123456789012'::numeric * 100) % 97)::text, 2, '0')));
SELECT t.must('kenza', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object(
  'account_no', '5141', 'name', 'BMCE CSV', 'delimiter', ';', 'encoding', 'utf-8', 'date_format', 'dd/mm/yyyy',
  'decimal_sep', ',', 'col_date', 1, 'col_label', 2, 'col_amount', 3)));

-- A posted receipt of `amount` on 5141 (BQ), dated `on_date`; returns its bank line.
CREATE FUNCTION t.receipt(on_date date, amount numeric) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (''BQ'', %L, ''Receipt'', ''R-1'') RETURNING id', on_date));
  e bigint;
BEGIN
  PERFORM t.must('salma', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%1$L, 1, ''5141'', %2$s, 0), (%1$L, 2, ''7111'', 0, %2$s)',
    d, amount));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  e := t.must('kenza', t.approve(d))::bigint;
  RETURN (SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = '5141');
END
$$;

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
