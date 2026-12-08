CREATE FUNCTION test."C9-1 a reversal draft swaps the lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
  d uuid := t.must('salma', format('SELECT core.entry_reverse(%s)', e));
BEGIN
  RETURN NEXT set_eq(
    format('SELECT line_no, account_no, party_id, tax_code, debit, credit FROM core.draft_line WHERE draft_id = %L', d),
    format('SELECT line_no, account_no, party_id, tax_code, credit, debit FROM core.entry_line WHERE entry_id = %s', e), 'swapped lines');
  RETURN NEXT is((SELECT sum(debit) FROM core.draft_line WHERE draft_id = d),
                 (SELECT sum(debit) FROM core.entry_line WHERE entry_id = e), 'same total');
  RETURN NEXT results_eq(
    format('SELECT journal_code, entry_date, label, reverses_entry_id FROM core.draft_entry WHERE id = %L', d),
    format('SELECT journal_code, ''2025-06-29''::date, ''Reversal of '' || ref, id FROM core.entry WHERE id = %s', e),
    'same journal, dated today, named after the original');
END $$;

CREATE FUNCTION test."C9-2 an entry is reversed at most once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  pending bigint := t.posted('2025-06-10');
  done    bigint := t.posted('2025-06-11');
BEGIN
  PERFORM t.must('salma', format('SELECT core.entry_reverse(%s)', pending));
  PERFORM t.reversed(done);
  RETURN NEXT is((t.run('youssef', format('SELECT core.entry_reverse(%s)', pending))).code, 'SYNC-ECR-11', 'reversal pending');
  RETURN NEXT is((t.run('youssef', format('SELECT core.entry_reverse(%s)', done))).code, 'SYNC-ECR-11', 'reversal posted');
END $$;

CREATE FUNCTION test."C9-3 a reversal restores the trial balance"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q      text := $q$SELECT string_agg(account_no || '=' || closing, ' ' ORDER BY account_no)
                      FROM core.trial_balance('2025-01-01', '2025-12-31') WHERE closing <> 0$q$;
  before text;
  e      bigint;
BEGIN
  PERFORM t.posted('2025-06-09', 300);
  before := t.must('omar', q);
  e := t.posted('2025-06-10', 1234.56);
  RETURN NEXT isnt(t.must('omar', q), before, 'the entry changes the balances');
  PERFORM t.reversed(e);
  RETURN NEXT is(t.must('omar', q), before, 'the reversal puts them back');
END $$;

CREATE FUNCTION test."C9-5 a reversal cannot be reversed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('salma', format('SELECT core.entry_reverse(%s)', t.reversed(t.posted('2025-06-10'))))).code,
                 'SYNC-ECR-12', 'refused');
END $$;

CREATE FUNCTION test."C9-6 an opening entry cannot be reversed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
BEGIN
  PERFORM t.posted('2025-06-10');
  e := t.must('kenza', t.approve(t.opening_draft()));
  RETURN NEXT is((t.run('salma', format('SELECT core.entry_reverse(%s)', e))).code, 'SYNC-ECR-12', 'refused');
END $$;

CREATE FUNCTION test."C9-7 an entry of a closed month reverses today"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-05-10');
  r bigint;
BEGIN
  PERFORM t.close_upto('2025-05-31');
  r := t.reversed(e);
  RETURN NEXT is((SELECT (entry_date, reverses_entry_id)::text FROM core.entry WHERE id = r), format('(2025-06-29,%s)', e), 'posted today');
END $$;
