-- A reopen and an annual close of its year at the same moment (F8.8). It commits, so it has a file of its own.

CREATE FUNCTION test."F8-16 a reopen and an annual close take turns"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  dec    int := t.month('2025-12-01');
  close  text := format('SELECT close.year_close(%s)', (SELECT id FROM core.fiscal_year WHERE label = '2025'));
  reopen text := format('SELECT core.period_reopen(%s, %L)', t.month('2025-12-01'), 'Correct payroll');
  r      record;
BEGIN
  PERFORM t.connect('s');
  PERFORM dblink_exec('s', $q$UPDATE core.company SET demo_today = '2026-01-10'$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.close_upto('2025-12-31')$q$);

  -- The reopen first: the annual close waits, then finds December open.
  r := t.race('hicham', reopen, 'kenza', close);
  RETURN NEXT ok(r.blocked, 'the annual close waits for the reopen');
  RETURN NEXT is((r.first).code, NULL, 'the reopen succeeds');
  RETURN NEXT is((r.second).code || ' ' || (r.second).message, 'SYNC-CLO-01 Year can''t close: months still open: 12/2025', 'then the close is refused');

  -- The annual close first: the reopen waits, then finds the year closed.
  PERFORM t.on('s', 'postgres', $q$SELECT t.close_upto('2025-12-31')$q$);
  r := t.race('kenza', close, 'hicham', reopen);
  RETURN NEXT ok(r.blocked, 'the reopen waits for the annual close');
  RETURN NEXT is((r.first).code, NULL, 'the annual close succeeds');
  RETURN NEXT is((r.second).code, 'SYNC-PER-03', 'then the reopen is refused');
  RETURN NEXT is((SELECT status FROM core.fiscal_year WHERE label = '2025') || ' ' || (SELECT string_agg(DISTINCT p.status, ',') FROM core.period p
                   JOIN core.fiscal_year y ON y.id = p.fiscal_year_id WHERE y.label = '2025'), 'closed closed', 'never a closed year with an open month');
  PERFORM t.disconnect('s');
END $$;
