CREATE FUNCTION test."C10-1 a closed month takes no entry, even from the engine"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  ins text := 'INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
               SELECT y.id, ''OD'', 9999, %L, ''x'', ''x'', %L, %L, %L, now() FROM core.fiscal_year y WHERE y.label = ''2025'' RETURNING number';
  d   uuid := t.draft('2025-06-10');
BEGIN
  PERFORM t.close_upto('2025-01-31');
  RETURN NEXT is((t.run('sync_engine', format(ins, '2025-01-15', d, t.uid('salma'), t.uid('kenza')))).code, 'SYNC-ECR-06', 'closed month');
  RETURN NEXT is((t.run('sync_engine', format(ins, '2025-02-15', d, t.uid('salma'), t.uid('kenza')))).value, '9999', 'the same row in an open month');
END $$;

CREATE FUNCTION test."C10-2 a close lists the drafts still in the month"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
BEGIN
  PERFORM t.draft('2025-01-10', 'salma', 100, 'Water');
  PERFORM t.draft('2025-01-20', 'youssef', 100, 'Phone');
  PERFORM t.draft('2025-02-01', 'salma', 100, 'February');
  r := t.run('kenza', t.close('2025-01-31'));
  RETURN NEXT is(r.code, 'SYNC-PER-01', 'refused');
  RETURN NEXT is(r.message, 'Drafts still dated in this month: Water (10/01), Phone (20/01)', 'the drafts of that month');
END $$;

CREATE FUNCTION test."C10-3 a reopen needs a reason and the latest closed month"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  re text := 'SELECT core.period_reopen(%s, %L)';
BEGIN
  PERFORM t.close_upto('2025-04-30');
  RETURN NEXT is((t.run('kenza', format(re, t.month('2025-04-01'), '  '))).code, 'SYNC-PER-04', 'no reason');
  RETURN NEXT is((t.run('kenza', format(re, t.month('2025-03-01'), 'Late invoice'))).code, 'SYNC-PER-03', 'March while April is closed');
  RETURN NEXT is((t.run('kenza', format(re, t.month('2025-04-01'), 'Late invoice'))).code, NULL, 'April');
  RETURN NEXT is((SELECT reason FROM core.audit_log WHERE action = 'period_reopen' ORDER BY id DESC LIMIT 1), 'Late invoice', 'the reason is audited');
END $$;

CREATE FUNCTION test."C10-4 a close lists every plugin blocker"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
BEGIN
  CREATE FUNCTION t.blockers(period_id int) RETURNS SETOF text LANGUAGE sql AS
    $f$VALUES ('Bank statement missing'), ('TVA return not validated')$f$;
  GRANT USAGE ON SCHEMA t TO sync_engine;
  INSERT INTO core.plugin (code, db_role, meta_key) VALUES ('stub', 'stub', 'stub');
  INSERT INTO core.close_check (code, plugin, fn, label) VALUES ('stub', 'stub', 't.blockers(int)', 'Stub');
  r := t.run('kenza', t.close('2025-01-31'));
  RETURN NEXT is(r.code, 'SYNC-PER-05', 'refused');
  RETURN NEXT is(r.message, 'Blocked by: Bank statement missing; TVA return not validated', 'both blockers');
END $$;

CREATE FUNCTION test."C10-5 the current month cannot close before it ends"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.close_upto('2025-05-31');
  RETURN NEXT is((t.run('kenza', t.close('2025-06-30'))).code, 'SYNC-PER-06', 'on the 29th');
  UPDATE core.company SET demo_today = '2025-06-30';
  RETURN NEXT is((t.run('kenza', t.close('2025-06-30'))).code, 'SYNC-PER-06', 'on its last day');
  UPDATE core.company SET demo_today = '2025-07-01';
  RETURN NEXT is((t.run('kenza', t.close('2025-06-30'))).code, NULL, 'the day after');
END $$;
