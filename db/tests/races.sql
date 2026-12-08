-- Tests where two users act at the same moment (P4.1). They commit, so each uses its own months.

CREATE FUNCTION test."C8-8 two validations of one draft give one entry"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  r record;
BEGIN
  PERFORM t.connect('s');
  d := (t.on('s', 'postgres', $q$SELECT t.submitted('2025-06-10')$q$)).value;
  PERFORM t.disconnect('s');
  r := t.race('kenza', t.approve(d), 'hicham', t.approve(d));
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first validates');
  RETURN NEXT is((r.second).code, 'SYNC-ECR-10', 'the second is refused');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE draft_id = d), 1::bigint, 'one entry');
END $$;

CREATE FUNCTION test."C9-9 two reversals of one entry give one draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
  r record;
BEGIN
  PERFORM t.connect('s');
  e := (t.on('s', 'postgres', $q$SELECT t.posted('2025-06-11')$q$)).value;
  PERFORM t.disconnect('s');
  r := t.race('salma', format('SELECT core.entry_reverse(%s)', e), 'youssef', format('SELECT core.entry_reverse(%s)', e));
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first gets its draft');
  RETURN NEXT is((r.second).code, 'SYNC-ECR-11', 'the second is refused');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry WHERE reverses_entry_id = e), 1::bigint, 'one draft');
END $$;

CREATE FUNCTION test."C10-6 close and validation on one month take turns"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d      uuid;
  r      record;
  closed t.result;
  late   t.result;
BEGIN
  -- The validation starts first: the close waits, then succeeds with the entry posted.
  PERFORM t.connect('s');
  d := (t.on('s', 'postgres', $q$SELECT t.submitted('2025-01-10')$q$)).value;
  r := t.race('kenza', t.approve(d), 'hicham', t.close('2025-01-31'));
  RETURN NEXT ok(r.blocked, 'the close waits for the validation');
  RETURN NEXT is((r.first).code, NULL, 'the validation succeeds');
  RETURN NEXT is((r.second).code, NULL, 'then the close succeeds');
  RETURN NEXT is((SELECT status FROM core.period WHERE id = t.month('2025-01-10')), 'closed', 'the month is closed');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE draft_id = d), 1::bigint, 'with the entry posted');

  -- The close starts first. A stub close check holds it between its draft check and its end,
  -- the only moment when a draft can still enter the month.
  PERFORM dblink_exec('s', $q$
    CREATE FUNCTION t.hold(period_id int) RETURNS SETOF text LANGUAGE plpgsql AS
      'BEGIN PERFORM pg_advisory_xact_lock(4242); END';
    GRANT USAGE ON SCHEMA t TO sync_engine;
    INSERT INTO core.plugin (code, db_role, meta_key) VALUES ('stub', 'stub', 'stub');
    INSERT INTO core.close_check (code, plugin, fn, label) VALUES ('stub', 'stub', 't.hold(int)', 'Stub')$q$);
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_lock(4242)');
  PERFORM t.connect('a', 'b');
  PERFORM dblink_send_query('a', t.call('hicham', t.close('2025-02-28')));
  RETURN NEXT ok(t.waits('a', 'hicham'), 'the close is under way');
  d := (t.on('s', 'postgres', $q$SELECT t.submitted('2025-02-10')$q$)).value;
  PERFORM dblink_send_query('b', t.call('kenza', t.approve(d)));
  RETURN NEXT ok(t.waits('b', 'kenza'), 'the validation waits for the close');
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_unlock(4242)');
  closed := t.result_of('a');
  late := t.result_of('b');
  RETURN NEXT is(closed.code, NULL, 'the close succeeds');
  RETURN NEXT is(late.code, 'SYNC-ECR-06', 'then the validation is refused');
  PERFORM t.disconnect('s', 'a', 'b');
END $$;
