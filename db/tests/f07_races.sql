-- Reports read while other sessions commit (F7.20, F7.6). They commit, so they have a file of their own.

CREATE FUNCTION test."F7-17 a live bilan reads its flags and its lines in one snapshot"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y int := (SELECT id FROM core.fiscal_year WHERE label = '2025');
  q text := $q$SELECT string_agg(line_code || ' ' || net || ' ' || valid, ' | ' ORDER BY line_code) FROM rep.bilan(%s) WHERE line_code IN ('A_TG', 'P_TG')$q$;
  r t.result;
BEGIN
  PERFORM t.connect('s', 'l', 'a');
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-03-10')$q$);
  -- read on its own connection: this one must not hold draft_entry
  RETURN NEXT is((t.on('s', 'salma', format(q, y))).value, 'A_TG 0.00 true | P_TG 0.00 true', 'before');
  -- The bilan first reads draft_entry for its pending flag, after its valid flag: a lock there holds it in between.
  PERFORM dblink_exec('l', 'BEGIN');
  PERFORM dblink_exec('l', 'LOCK TABLE core.draft_entry IN ACCESS EXCLUSIVE MODE');
  PERFORM dblink_send_query('a', t.call('salma', format(q, y)));
  RETURN NEXT ok(t.waits('a', 'salma'), 'the bilan waits between its valid flag and its lines');
  -- a change committed meanwhile, as a migration would: a bank overdraft read as a deduction
  PERFORM dblink_exec('s', $q$UPDATE rep.layout_map SET column_kind = 'amort' WHERE layout_code = 'bilan' AND account_prefix = '514'$q$);
  PERFORM dblink_exec('l', 'COMMIT');
  r := t.result_of('a');
  PERFORM dblink_exec('s', $q$UPDATE rep.layout_map SET column_kind = 'gross' WHERE layout_code = 'bilan' AND account_prefix = '514'$q$);
  PERFORM t.disconnect('s', 'l', 'a');
  RETURN NEXT is(r.value, 'A_TG 0.00 true | P_TG 0.00 true', 'the flag and the totals of one snapshot');
END $$;

CREATE FUNCTION test."F7-18 a year closed with a later seal during an inventory book export is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y  int := (SELECT id FROM core.fiscal_year WHERE label = '2025');
  ex bigint;
  q  text;
  r  t.result;
BEGIN
  q := format('SELECT core.export_log(''inventory_book'', %L)', jsonb_build_object('year_id', y));
  PERFORM t.connect('s', 'a');
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-03-11')$q$);
  -- a check that runs before the reports' one and waits for lock 4346
  PERFORM dblink_exec('s', $q$
    GRANT USAGE ON SCHEMA t TO sync_engine;
    CREATE FUNCTION t.hold_check(kind text, params jsonb, upto_seal bigint) RETURNS void LANGUAGE plpgsql AS
      $f$BEGIN PERFORM pg_advisory_xact_lock(4346); END$f$;
    GRANT EXECUTE ON FUNCTION t.hold_check(text, jsonb, bigint) TO sync_engine;
    INSERT INTO core.export_check (code, plugin, fn) VALUES ('a_hold', 'rep', 't.hold_check(text, jsonb, bigint)')$q$);
  ex := (SELECT count(*) FROM core.export_log);
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_lock(4346)');
  PERFORM dblink_send_query('a', t.call('kenza', q));
  RETURN NEXT ok(t.waits('a', 'kenza'), 'the export has its seal and waits');
  -- meanwhile one more entry of the year is sealed and the year closes
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-06-20')$q$);
  PERFORM dblink_exec('s', format($q$UPDATE core.period SET status = 'closed', closed_at = now(), closed_by = %L WHERE fiscal_year_id = %s$q$, t.uid('kenza'), y));
  PERFORM dblink_exec('s', format($q$UPDATE core.fiscal_year SET status = 'closed', closed_at = now(), closed_by = %L WHERE id = %s$q$, t.uid('kenza'), y));
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_unlock(4346)');
  r := t.result_of('a');
  PERFORM dblink_exec('s', $q$DELETE FROM core.export_check WHERE code = 'a_hold'$q$);
  PERFORM t.disconnect('s', 'a');
  RETURN NEXT is(r.code, 'SYNC-REP-04', 'the year is closed, but past the stamp''s seal: refused');
  RETURN NEXT is((SELECT count(*) FROM core.export_log), ex, 'no export row');
  RETURN NEXT is((t.run('kenza', q)).code, NULL, 'exported again: at the new seal');
END $$;
