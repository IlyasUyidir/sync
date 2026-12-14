-- A rebuild of the opening entries while their draft is being validated (F8.13). It commits, so it has a file of its own.

CREATE FUNCTION t.call_as(who text, statement text, db_role name) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('SELECT * FROM t.run(%L, %L, %L)', who, statement, db_role);

CREATE FUNCTION test."F8-17 a rebuild waiting for the approval of the AN draft is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y25     int := (SELECT id FROM core.fiscal_year WHERE label = '2025');
  an      uuid;
  late    t.result;
  blocked boolean;
BEGIN
  PERFORM t.connect('s', 'a', 'b');
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-06-10')$q$);
  PERFORM dblink_exec('s', $q$UPDATE core.company SET demo_today = '2026-01-10'$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.close_upto('2025-12-31')$q$);
  an := (t.on('s', 'kenza', format('SELECT close.year_close(%s)', y25))).value::json ->> 'an_draft_id';
  -- Hicham validates the AN draft and has not committed; a build of the same year starts.
  PERFORM dblink_exec('a', 'BEGIN');
  PERFORM t.on('a', 'hicham', t.approve(an));
  PERFORM dblink_send_query('b', t.call_as('kenza', format('SELECT core.draft_create_system(%s)', y25), 'sync_close'));
  blocked := t.waits('b', 'kenza');
  PERFORM dblink_exec('a', 'COMMIT');
  late := t.result_of('b');
  RETURN NEXT ok(blocked, 'the build waits for the validation');
  RETURN NEXT is(late.code, 'SYNC-REF-02', 'then is refused: the AN entry is posted');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE journal_code = 'AN'), 1::bigint, 'one AN entry');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry WHERE journal_code = 'AN' AND status IN ('draft', 'submitted', 'rejected')), 0::bigint, 'no second draft');
  RETURN NEXT is((t.on('s', 'kenza', format('SELECT close.an_rebuild(%s)', y25))).code, 'SYNC-ECR-10', 'a rebuild now is refused');
  PERFORM t.disconnect('s', 'a', 'b');
END $$;
