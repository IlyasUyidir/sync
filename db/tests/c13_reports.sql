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
  -- one successor per seal (C12.19)
  INSERT INTO core.entry_seal (entry_id, prev_hash, hash) SELECT id, sha256(convert_to(id::text, 'UTF8')), sha256('x') FROM core.entry ORDER BY id;
  SET LOCAL session_replication_role = origin;
  ANALYZE core.entry, core.entry_line, core.entry_seal;
  RETURN NEXT is((SELECT count(*) FROM core.entry_line), 50000::bigint, '50 000 lines');
  start := clock_timestamp();
  total := t.must('omar', $q$SELECT debit || ' ' || credit FROM core.trial_balance('2025-01-01', '2025-12-31') WHERE account_no IS NULL$q$);
  RETURN NEXT cmp_ok(clock_timestamp() - start, '<', interval '1 second', 'under a second');
  RETURN NEXT is(total, '2250000.00 2250000.00', 'right total');
END $$;

CREATE FUNCTION test."C13-4 the views show what the screens list"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
  r bigint := t.reversed(e);
  d uuid := t.draft('2025-06-12', 'salma', 1000, 'Unbalanced');
  v text;
BEGIN
  PERFORM t.must('salma', format('UPDATE core.draft_line SET debit = 1234.5 WHERE draft_id = %L AND line_no = 1', d));
  RETURN NEXT is(t.must('omar', format($q$SELECT concat_ws(' ', status, reversed_by_ref, total_debit, maker, checker, sealed) FROM core.v_entry WHERE id = %s$q$, e)),
                 (SELECT concat_ws(' ', 'reversed', ref, '1000.00 Salma Kenza t') FROM core.entry WHERE id = r), 'the entry');
  RETURN NEXT is(t.must('omar', format($q$SELECT concat_ws(' ', status, reverses_ref) FROM core.v_entry WHERE id = %s$q$, r)),
                 (SELECT 'validated ' || ref FROM core.entry WHERE id = e), 'its reversal');
  RETURN NEXT is(t.must('omar', format($q$SELECT string_agg(concat_ws(' ', entry_id = %1$s, is_reversed, is_reversal, maker, seal_id IS NOT NULL), ', ' ORDER BY entry_id, line_no)
                                           FROM core.v_ledger_line WHERE entry_id IN (%1$s, %2$s)$q$, e, r)),
                 't t f Salma t, t t f Salma t, f f t Salma t, f f t Salma t', 'their lines');
  RETURN NEXT is(t.must('kenza', format($q$SELECT concat_ws(' | ', total_debit, total_credit, difference, line_count, maker, array_to_string(problems, '; ')) FROM core.v_draft WHERE id = %L$q$, d)),
                 '1234.50 | 1000.00 | 234.50 | 2 | Salma | Debit and credit differ by 234,50', 'a draft');
  PERFORM t.must('salma', $q$INSERT INTO core.account (number, label) VALUES ('61251', 'Paper')$q$);
  RETURN NEXT is(t.must('salma', $q$SELECT string_agg(concat_ws(' ', number, parent, is_postable, has_lines), ', ' ORDER BY number) FROM core.v_account_tree WHERE number IN ('6125', '61251', '6131')$q$),
                 '6125 f f, 61251 6125 t f, 6131 t t', 'the account tree');
  PERFORM t.close_upto('2025-01-31');
  CREATE FUNCTION t.blockers(period_id int) RETURNS SETOF text LANGUAGE sql AS $f$VALUES ('Bank statement missing')$f$;
  GRANT USAGE ON SCHEMA t TO sync_engine;
  INSERT INTO core.plugin (code, db_role, meta_key) VALUES ('stub', 'stub', 'stub');
  INSERT INTO core.close_check (code, plugin, fn, label) VALUES ('stub', 'stub', 't.blockers(int)', 'Stub');
  RETURN NEXT is(t.must('omar', $q$SELECT string_agg(concat_ws(' ', to_char(starts_on, 'MM'), status, live_drafts, closed_by, nullif(array_to_string(blockers, '; '), '')), ', ' ORDER BY starts_on)
                                    FROM core.v_period_status WHERE starts_on IN ('2025-01-01', '2025-06-01')$q$),
                 '01 closed 0 Kenza, 06 open 1 Bank statement missing', 'the periods');
  FOREACH v IN ARRAY ARRAY['v_ledger_line', 'v_entry', 'v_draft', 'v_account_tree', 'v_period_status'] LOOP
    RETURN NEXT is((t.run('ilyas', format('SELECT count(*) FROM core.%I', v))).code, '42501', 'the sysadmin: ' || v);
  END LOOP;
END $$;

CREATE FUNCTION test."C13-5 the core trial balance takes both dates, and drafts only without a seal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.draft('2025-05-12', 'salma', 1000);
  RETURN NEXT is((t.run('salma', $q$SELECT * FROM core.trial_balance('2025-01-01', '2025-06-30', true, 0)$q$)).code, 'SYNC-REP-05',
                 'drafts with a seal');
  RETURN NEXT is((t.run('salma', $q$SELECT * FROM core.trial_balance('2025-01-01', NULL)$q$)).code, 'SYNC-REP-01', 'no end date');
  RETURN NEXT is(t.must('salma', $q$SELECT debit FROM core.trial_balance('2025-01-01', '2025-06-30', true) WHERE account_no IS NULL$q$),
                 '1000.00', 'a preview without a seal');
END $$;
