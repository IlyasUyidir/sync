-- Ticks against closes (F8.25, F8.26). It commits, so it has a file of its own.

CREATE FUNCTION t.tick(day date, state boolean, item text DEFAULT 'cash_counted') RETURNS text
  LANGUAGE sql STABLE
  RETURN format('SELECT close.tick_set(%L, %s, %L)', item, t.month(day), state);

CREATE FUNCTION test."F8-18 ticks only on open months and active items, never past a close"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r record;
BEGIN
  PERFORM t.connect('s');
  PERFORM dblink_exec('s', $q$UPDATE close.checklist_item SET active = true WHERE code = 'cash_counted'$q$);
  PERFORM t.on('s', 'salma', t.tick('2025-01-01', true));
  PERFORM t.on('s', 'kenza', t.close('2025-01-01'));
  RETURN NEXT is((t.on('s', 'salma', t.tick('2025-01-01', false))).code, 'SYNC-CLO-04', 'a closed month takes no tick');
  RETURN NEXT is((t.on('s', 'salma', t.tick('2025-02-01', true, 'payroll_booked'))).code, 'SYNC-CLO-04', 'nor an inactive item');
  RETURN NEXT is((t.on('s', 'kenza', $q$SELECT close.item_set('cash_counted', 'Cash counted', 'year', true)$q$)).code, 'SYNC-CLO-03',
                 'a ticked item keeps its scope');

  -- The close first: the untick waits, then finds the month closed.
  PERFORM t.on('s', 'salma', t.tick('2025-02-01', true));
  r := t.race('kenza', t.close('2025-02-01'), 'salma', t.tick('2025-02-01', false));
  RETURN NEXT ok(r.blocked, 'the untick waits for the close');
  RETURN NEXT is((r.first).code, NULL, 'the close succeeds');
  RETURN NEXT is((r.second).code, 'SYNC-CLO-04', 'then the untick is refused');

  -- The untick first: the close waits, then sees it.
  PERFORM t.on('s', 'salma', t.tick('2025-03-01', true));
  r := t.race('salma', t.tick('2025-03-01', false), 'kenza', t.close('2025-03-01'));
  RETURN NEXT ok(r.blocked, 'the close waits for the untick');
  RETURN NEXT is((r.first).code, NULL, 'the untick is recorded');
  RETURN NEXT is((r.second).code || ' ' || (r.second).message, 'SYNC-PER-05 Blocked by: Checklist: Cash counted is not ticked',
                 'then the close is refused');

  -- A scope change and a first tick at the same moment: the tick waits, then follows the item's new scope (F8.26).
  PERFORM t.on('s', 'kenza', $q$SELECT close.item_set('review', 'Review', 'month', true)$q$);
  r := t.race('kenza', $q$SELECT close.item_set('review', 'Review', 'year', true)$q$,
              'salma', format('SELECT close.tick_set(%L, %s, true)', 'review', (SELECT id FROM core.fiscal_year WHERE label = '2025')));
  RETURN NEXT ok(r.blocked, 'the tick waits for the edit');
  RETURN NEXT is(coalesce((r.first).code, 'ok') || '/' || coalesce((r.second).code, 'ok'), 'ok/ok', 'both succeed');
  RETURN NEXT is((SELECT count(*) FROM close.tick t JOIN close.checklist_item i ON i.code = t.item_code
                   WHERE (i.scope = 'month') <> (t.period_id IS NOT NULL)), 0::bigint, 'no tick names a target of another scope');
  RETURN NEXT is((SELECT fiscal_year_id FROM close.tick WHERE item_code = 'review'), (SELECT id FROM core.fiscal_year WHERE label = '2025'),
                 'it ticks the year');
  PERFORM t.disconnect('s');
END $$;
