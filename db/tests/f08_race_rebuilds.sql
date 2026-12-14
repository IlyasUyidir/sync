-- Two rebuilds of one rejected AN draft at the same moment (F8.15). It commits, so it has a file of its own.

CREATE FUNCTION test."F8-20 two rebuilds of one rejected AN draft give one replacement"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y25 int := (SELECT id FROM core.fiscal_year WHERE label = '2025');
  an  uuid;
  r   record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-06-10')$q$);
  PERFORM dblink_exec('s', $q$UPDATE core.company SET demo_today = '2026-01-10'$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.close_upto('2025-12-31')$q$);
  an := (t.on('s', 'kenza', format('SELECT close.year_close(%s)', y25))).value::json ->> 'an_draft_id';
  PERFORM t.on('s', 'kenza', format('SELECT core.draft_reject(%L, %s, ''Verify carry forward'')', an,
                                    (SELECT version FROM core.draft_entry WHERE id = an)));
  r := t.race('kenza', format('SELECT close.an_rebuild(%s)', y25), 'hicham', format('SELECT close.an_rebuild(%s)', y25));
  PERFORM t.disconnect('s');
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first rebuilds');
  RETURN NEXT is((r.second).code, 'SYNC-ECR-10', 'the second finds no rejected draft');
  RETURN NEXT is((SELECT string_agg(status::text, ',' ORDER BY created_at) FROM core.draft_entry WHERE journal_code = 'AN'),
                 'discarded,submitted', 'one replacement');
END $$;
