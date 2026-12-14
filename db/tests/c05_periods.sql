CREATE FUNCTION t.open_year(label text, starts date, ends date) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('SELECT core.fiscal_year_open(%L, %L, %L)', label, starts, ends);

CREATE FUNCTION t.periods() RETURNS text[]
  LANGUAGE sql
  RETURN (SELECT array_agg(to_char(starts_on, 'DD/MM/YY-') || to_char(ends_on, 'DD/MM/YY') ORDER BY starts_on) FROM core.period WHERE status = 'open');

CREATE FUNCTION test."C5-1 a 12-month year has 12 open periods"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.no_year();
  RETURN NEXT is((t.run('salma', t.open_year('2024', '2024-01-01', '2024-12-31'))).code, '42501', 'not by an accountant');
  PERFORM t.must('kenza', t.open_year('2024', '2024-01-01', '2024-12-31'));
  -- Back to deferred by hand: the end of a test does not undo this setting.
  SET CONSTRAINTS ALL IMMEDIATE;
  SET CONSTRAINTS ALL DEFERRED;
  RETURN NEXT is(cardinality(t.periods()), 12, '12');
  RETURN NEXT is((t.periods())[1:2], ARRAY['01/01/24-31/01/24', '01/02/24-29/02/24'], 'calendar months');
END $$;

CREATE FUNCTION test."C5-2 one fiscal year is open at a time"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('kenza', t.open_year('2026', '2026-01-01', '2026-12-31'))).code, 'SYNC-REF-02', 'through the function');
  RETURN NEXT throws_ok($q$INSERT INTO core.fiscal_year (label, starts_on, ends_on) VALUES ('2026', '2026-01-01', '2026-12-31')$q$,
                        '23505', NULL, 'in the table');
END $$;

CREATE FUNCTION test."C5-3 fiscal years follow each other"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d date;
BEGIN
  FOREACH d IN ARRAY ARRAY['2025-12-01', '2026-01-02', '2024-01-01']::date[] LOOP
    RETURN NEXT is((t.run('postgres', format('INSERT INTO core.fiscal_year (label, starts_on, ends_on) VALUES (''x'', %L, %L)',
                     d, d + 364))).code, 'SYNC-REF-07', 'from ' || d);
  END LOOP;
END $$;

CREATE FUNCTION test."C5-4 a bank entry uses the bank account"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
BEGIN
  PERFORM t.must('salma', format('UPDATE core.draft_entry SET journal_code = ''BQ'' WHERE id = %L', d));
  PERFORM t.must('salma', format('UPDATE core.draft_line SET account_no = ''5161'' WHERE draft_id = %L AND line_no = 2', d));
  RETURN NEXT is((t.run('salma', format('SELECT core.draft_submit(%L)', d))).code, 'SYNC-ECR-13', 'without it');
  PERFORM t.must('salma', $q$INSERT INTO core.account (number, label) VALUES ('51411', 'Main bank')$q$);
  PERFORM t.must('salma', format('UPDATE core.draft_line SET account_no = ''51411'' WHERE draft_id = %L AND line_no = 2', d));
  RETURN NEXT is((t.run('salma', format('SELECT core.draft_submit(%L)', d))).code, NULL, 'with a sub-account of it');
END $$;

CREATE FUNCTION test."C5-5 the demo date exists only in demo mode"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  UPDATE core.company SET demo_today = NULL, mode = 'live';
  RETURN NEXT is((t.run('sync_owner', $q$UPDATE core.company SET demo_today = '2025-06-29'$q$)).code, 'SYNC-REF-08', 'live mode');
  RETURN NEXT is((t.run('kenza', $q$SELECT core.company_update('{"demo_today": "2025-06-29"}')$q$)).code, 'SYNC-PERM-01', 'never by a user');
  RETURN NEXT is((t.run('kenza', $q$SELECT core.company_update('{"mode": "demo"}')$q$)).code, 'SYNC-PERM-01', 'nor the mode');
  RETURN NEXT is(core.today(), (now() AT TIME ZONE 'Africa/Casablanca')::date, 'today is the real day');
END $$;

CREATE FUNCTION test."C5-6 periods are months cut at the year's edges"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y int;
BEGIN
  PERFORM t.no_year();
  y := t.must('kenza', t.open_year('A', '2025-03-15', '2026-03-14'));
  SET CONSTRAINTS ALL IMMEDIATE;
  RETURN NEXT is((t.periods())[1], '15/03/25-31/03/25', 'first');
  RETURN NEXT is((t.periods())[13], '01/03/26-14/03/26', 'last');
  RETURN NEXT is(cardinality(t.periods()), 13, 'thirteen');
  RETURN NEXT throws_ok(format('INSERT INTO core.period (fiscal_year_id, starts_on, ends_on) VALUES (%s, ''2025-04-10'', ''2025-04-20'')', y),
                        '23P01', NULL, 'an overlap');
  RETURN NEXT throws_ok(format('UPDATE core.period SET ends_on = ''2025-04-29'' WHERE fiscal_year_id = %s AND starts_on = ''2025-04-01''', y),
                        'P0001', NULL, 'a gap');
  SET CONSTRAINTS ALL DEFERRED;
END $$;

CREATE FUNCTION test."C5-7 a first year may last 18 months, not 25"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.no_year();
  RETURN NEXT is((t.run('kenza', t.open_year('A', '2025-01-01', '2027-01-31'))).code, '23514', '25 months');
  RETURN NEXT is((t.run('kenza', t.open_year('A', '2025-01-01', '2025-01-30'))).code, '23514', 'under a month');
  RETURN NEXT is((t.run('kenza', t.open_year('A', '2025-07-01', '2026-12-31'))).code, NULL, '18 months');
  RETURN NEXT is(cardinality(t.periods()), 18, '18 periods');
END $$;

CREATE FUNCTION test."C5-8 only the first year is opened by hand"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  UPDATE core.period SET status = 'closed', closed_at = now();
  UPDATE core.fiscal_year SET status = 'closed', closed_at = now();
  RETURN NEXT is((t.run('kenza', t.open_year('2026', '2026-01-01', '2026-12-31'))).code, 'SYNC-REF-02', 'even when the first is closed');
END $$;

CREATE FUNCTION test."C5-9 the migrations create the company row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((SELECT after ->> 'company' FROM core.audit_log WHERE action = 'seed' AND object_id = 'ref_rules'), '1', 'seeded with the reference data');
  RETURN NEXT is((SELECT count(*) FROM core.company), 1::bigint, 'one row');
  RETURN NEXT is((t.run('kenza', $q$SELECT core.company_update('{"name": "Atlas SARL"}')$q$)).code, NULL, 'the Finance manager names it');
END $$;

CREATE FUNCTION test."C5-10 AN is the only opening journal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('kenza', $q$SELECT core.journal_create('OP', 'Other opening', 'opening')$q$)).code, '22023', 'a second opening journal: refused');
  RETURN NEXT throws_ok($q$INSERT INTO core.journal (code, label, kind) VALUES ('OP', 'Other opening', 'opening')$q$, '23505', NULL,
                        'the unique index is the backstop');
  RETURN NEXT is((t.run('kenza', $q$SELECT core.journal_create('ODX', 'Other general', 'general')$q$)).code, NULL, 'other kinds: as before');
END $$;
