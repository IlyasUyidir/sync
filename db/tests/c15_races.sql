-- An export whose check is held between the stamp's seal and its end (C15.12). It commits, so it has a file of its own.

CREATE FUNCTION test."C15-10 an entry sealed during the export checks leaves the stamp's seal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s0 bigint;
  r  t.result;
BEGIN
  PERFORM t.connect('s', 'a');
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-06-10')$q$);
  s0 := (SELECT max(id) FROM core.entry_seal);
  -- a check that records its seal, then waits for lock 4345
  PERFORM dblink_exec('s', $q$
    CREATE TABLE t.seen (seal bigint);
    GRANT USAGE ON SCHEMA t TO sync_engine;
    CREATE FUNCTION t.hold_check(kind text, params jsonb, upto_seal bigint) RETURNS void LANGUAGE plpgsql SECURITY DEFINER AS
      $f$BEGIN INSERT INTO t.seen VALUES (upto_seal); PERFORM pg_advisory_xact_lock(4345); END$f$;
    GRANT EXECUTE ON FUNCTION t.hold_check(text, jsonb, bigint) TO sync_engine;
    INSERT INTO core.export_check (code, plugin, fn) VALUES ('a_hold', 'rep', 't.hold_check(text, jsonb, bigint)')$q$);
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_lock(4345)');
  PERFORM dblink_send_query('a', t.call('omar', $q$SELECT core.export_log('trial_balance', '{"date_from": "2025-01-01", "date_to": "2025-06-30"}')$q$));
  RETURN NEXT ok(t.waits('a', 'omar'), 'the export has its seal and waits in a check');
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-06-11')$q$);
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_unlock(4345)');
  r := t.result_of('a');
  PERFORM dblink_exec('s', $q$DELETE FROM core.export_check WHERE code = 'a_hold'$q$);
  PERFORM t.disconnect('s', 'a');
  RETURN NEXT is(r.code, NULL, 'the export succeeds');
  RETURN NEXT is((r.value::json ->> 'upto_seal')::bigint, s0, 'stamped at the seal taken before the check');
  RETURN NEXT is((SELECT array_agg(seal) FROM t.seen), ARRAY[s0], 'the check got that seal');
  RETURN NEXT ok((SELECT max(id) FROM core.entry_seal) > s0, 'below the live head');
END $$;
