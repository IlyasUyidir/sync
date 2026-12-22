CREATE FUNCTION test."C9-1 a reversal draft swaps the lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
  d uuid := t.must('aya', format('SELECT core.entry_reverse(%s)', e));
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
  PERFORM t.must('aya', format('SELECT core.entry_reverse(%s)', pending));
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
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_reverse(%s)', t.reversed(t.posted('2025-06-10'))))).code,
                 'SYNC-ECR-12', 'refused');
END $$;

CREATE FUNCTION test."C9-6 an opening entry cannot be reversed"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
BEGIN
  PERFORM t.posted('2025-06-10');
  e := t.must('ilyas', t.approve(t.opening_draft()));
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_reverse(%s)', e))).code, 'SYNC-ECR-12', 'refused');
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

CREATE FUNCTION test."C9-10 a reversal whose lines or journal were changed is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e  bigint := t.posted('2025-06-10');
  d  uuid := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  r  t.result;
BEGIN
  PERFORM t.must('aya', format('UPDATE core.draft_line SET debit = CASE WHEN debit > 0 THEN 100 ELSE 0 END, credit = CASE WHEN credit > 0 THEN 100 ELSE 0 END WHERE draft_id = %L', d));
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-16 A reversal keeps its entry''s journal and lines, sides swapped', 'amounts changed: submit');
  PERFORM t.must('aya', format('UPDATE core.draft_line SET debit = CASE WHEN debit > 0 THEN 1000 ELSE 0 END, credit = CASE WHEN credit > 0 THEN 1000 ELSE 0 END WHERE draft_id = %L', d));
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET journal_code = ''BQ'' WHERE id = %L', d));
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', d))).code, 'SYNC-ECR-16', 'journal changed: submit');
  -- C7.26: the draft editor's save refuses it at once; the label and the piece are free
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', d));
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', (SELECT reverses_entry_id FROM core.draft_entry WHERE id = d)));
  RETURN NEXT is((t.reopen(d, '{}', '{"label": "Mirror"}')).code, NULL, 'a line''s label changed: saved');
  RETURN NEXT is((t.reopen(d, '{}', '{"account_no": "6125"}')).code, 'SYNC-ECR-16', 'an account changed: not saved');
  RETURN NEXT is((t.reopen(d, '{"journal": "ACH"}')).code, 'SYNC-ECR-16', 'nor the journal');
  RETURN NEXT is((t.reopen(d, '{"label": "Mistake of June", "piece_ref": "P-1b"}')).code, NULL, 'its own label and piece: saved');
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET journal_code = ''OD'', label = ''Wrong rent'' WHERE id = %L', d));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, NULL, 'mirrored again, a new label: validates');
  -- changed after submit, as only a superuser can (every trigger off)
  e := t.posted('2025-06-11');
  d := t.must('aya', format('SELECT core.entry_reverse(%s)', e))::uuid;
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  SET LOCAL session_replication_role = replica;
  UPDATE core.draft_line SET account_no = '6125' WHERE draft_id = d AND account_no = '6131';
  SET LOCAL session_replication_role = origin;
  RETURN NEXT is((t.run('ilyas', t.approve(d))).code, 'SYNC-ECR-16', 'validation checks it again');
END $$;
