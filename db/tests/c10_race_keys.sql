-- A close starting while a validation holds its month, before the validation numbers its entry (C10.9). It commits, so
-- it has a file of its own.

-- Holds a validation just before it numbers its entry, while connection h holds the lock 'hold'.
CREATE FUNCTION public.hold_counter() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  PERFORM pg_advisory_lock_shared(hashtext('hold'));
  PERFORM pg_advisory_unlock_shared(hashtext('hold'));
  RETURN NEW;
END
$$;
CREATE TRIGGER a_hold BEFORE INSERT ON core.journal_counter FOR EACH ROW EXECUTE FUNCTION public.hold_counter();

CREATE FUNCTION test."C10-7 a close and a validation holding its month never deadlock"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d   uuid;
  ok1 boolean;
  ok2 boolean;
  ra  t.result;
  rb  t.result;
BEGIN
  PERFORM t.connect('s', 'a', 'b', 'h');
  d := (t.on('s', 'postgres', $q$SELECT t.draft('2025-01-10')$q$)).value::uuid;
  PERFORM t.on('s', 'salma', format('SELECT core.draft_submit(%L)', d));
  PERFORM * FROM dblink('h', $q$SELECT pg_advisory_lock(hashtext('hold'))::text$q$) AS x(v text);
  PERFORM dblink_send_query('a', t.call('hicham', t.approve(d)));
  ok1 := t.waits('a', 'hicham');
  PERFORM dblink_send_query('b', t.call('kenza', t.close('2025-01-01')));
  ok2 := t.waits('b', 'kenza');
  PERFORM * FROM dblink('h', $q$SELECT pg_advisory_unlock(hashtext('hold'))::text$q$) AS x(v text);
  ra := t.result_of('a');
  rb := t.result_of('b');
  PERFORM t.disconnect('s', 'a', 'b', 'h');
  RETURN NEXT ok(ok1 AND ok2, 'the validation holds January before numbering; the close waits for it');
  RETURN NEXT is(ra.code, NULL, 'the validation succeeds: ' || coalesce(ra.message, ''));
  RETURN NEXT is(rb.code, NULL, 'then the close: ' || coalesce(rb.message, ''));
  RETURN NEXT is((SELECT status FROM core.period WHERE id = t.month('2025-01-01')), 'closed', 'January closed, its entry posted');
END $$;
