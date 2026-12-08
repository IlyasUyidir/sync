-- 12 500 entries of 4 lines. They are written with the triggers off: only the reading is timed.
CREATE FUNCTION test."C13-2 a year of 50 000 lines reports within a second"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  start timestamptz;
  total text;
BEGIN
  SET LOCAL session_replication_role = replica;
  INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
  SELECT y.id, 'OD', n, date '2025-01-01' + n % 180, 'x', 'x', gen_random_uuid(), t.uid('salma'), t.uid('kenza'), now()
    FROM core.fiscal_year y, generate_series(1, 12500) n;
  INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit)
  SELECT e.id, v.n, v.a, v.d, v.c FROM core.entry e,
         (VALUES (1, '6131', 100, 0), (2, '6125', 50, 0), (3, '34552', 30, 0), (4, '5141', 0, 180)) v(n, a, d, c);
  INSERT INTO core.entry_seal (entry_id, hash) SELECT id, sha256('x') FROM core.entry ORDER BY id;
  SET LOCAL session_replication_role = origin;
  ANALYZE core.entry, core.entry_line, core.entry_seal;
  RETURN NEXT is((SELECT count(*) FROM core.entry_line), 50000::bigint, '50 000 lines');
  start := clock_timestamp();
  total := t.must('omar', $q$SELECT debit || ' ' || credit FROM core.trial_balance('2025-01-01', '2025-12-31') WHERE account_no IS NULL$q$);
  RETURN NEXT cmp_ok(clock_timestamp() - start, '<', interval '1 second', 'under a second');
  RETURN NEXT is(total, '2250000.00 2250000.00', 'right total');
END $$;
