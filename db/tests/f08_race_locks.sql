-- The annual close takes the audit lock last (F8.8). It commits, so it has a file of its own.

-- Connection b's session holds the audit lock (C12.8: advisory key 1, 2).
CREATE FUNCTION t.holds_audit(who text) RETURNS boolean
  LANGUAGE sql
  RETURN EXISTS (SELECT 1 FROM pg_locks l JOIN pg_stat_activity a ON a.pid = l.pid
                  WHERE a.application_name = 'u:' || t.uid(who) AND l.locktype = 'advisory' AND l.granted
                    AND l.classid = 1 AND l.objid = 2 AND l.objsubid = 2);

CREATE FUNCTION test."F8-21 an annual close waiting for a check's lock holds no audit lock"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  w1 boolean;
  a1 boolean;
  w2 boolean;
  a2 boolean;
  r  t.result;
BEGIN
  PERFORM t.connect('s', 'b', 'h');
  PERFORM dblink_exec('s', $q$UPDATE core.company SET demo_today = '2026-01-10'$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.close_upto('2025-12-31')$q$);
  -- h holds what a TVA prepare and an item edit hold while they work.
  PERFORM * FROM dblink('h', $q$SELECT pg_advisory_lock(hashtext('tva_return'))::text || pg_advisory_lock(hashtext('close_items'))::text$q$) AS x(v text);
  PERFORM dblink_send_query('b', t.call('ilyas', format('SELECT close.year_close(%s)', (SELECT id FROM core.fiscal_year WHERE label = '2025'))));
  w1 := t.waits('b', 'ilyas');
  a1 := t.holds_audit('ilyas');
  PERFORM * FROM dblink('h', $q$SELECT pg_advisory_unlock(hashtext('tva_return'))::text$q$) AS x(v text);
  PERFORM pg_sleep(0.2);
  w2 := t.waits('b', 'ilyas');
  a2 := t.holds_audit('ilyas');
  PERFORM * FROM dblink('h', $q$SELECT pg_advisory_unlock(hashtext('close_items'))::text$q$) AS x(v text);
  r := t.result_of('b');
  PERFORM t.disconnect('s', 'b', 'h');
  RETURN NEXT ok(w1 AND NOT a1, 'waiting for the TVA return lock, without the audit lock');
  RETURN NEXT ok(w2 AND NOT a2, 'waiting for the item list, without the audit lock');
  RETURN NEXT is(r.code, NULL, 'then the year closes');
END $$;
