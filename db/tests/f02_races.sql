-- Dismiss and restore at the same moment (F2.18). It commits, so it has a file of its own.

CREATE FUNCTION test."F2-15 a dismiss and a restore of one item take turns; only the uploader acts"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d       uuid;
  r       record;
  dismiss text;
  restore text;
BEGIN
  PERFORM t.connect('s');
  d := btrim((t.on('s', 'salma', t.upload($q$'%PDF-1.4 race'::bytea$q$))).value, '"');
  dismiss := format('SELECT inbox.dismiss(%L, ''Duplicate'')', d);
  restore := format('SELECT inbox.restore(%L)', d);
  PERFORM t.on('s', 'salma', dismiss);

  -- The restore first: the dismiss waits, then finds the item new and dismisses it.
  r := t.race('salma', restore, 'salma', dismiss);
  RETURN NEXT ok(r.blocked, 'the dismiss waits for the restore');
  RETURN NEXT is((r.first).value || ' ' || (r.second).value, 'new dismissed', 'restored, then dismissed');
  RETURN NEXT is((SELECT string_agg(kind, ' ' ORDER BY id) FROM inbox.item_event WHERE document_id = d), 'dismiss restore dismiss',
                 'three events');
  RETURN NEXT is((t.on('s', 'omar', format('SELECT state FROM inbox.v_item WHERE document_id = %L', d))).value, 'dismissed',
                 'the state is the last event''s');

  -- Two restores: the second waits, then finds nothing to restore.
  r := t.race('salma', restore, 'salma', restore);
  RETURN NEXT ok(r.blocked, 'the second restore waits');
  RETURN NEXT is((r.first).value || ' ' || (r.second).value, 'new new', 'both see the item new');
  RETURN NEXT is((SELECT count(*) FROM inbox.item_event WHERE document_id = d), 4::bigint, 'one event, not two');

  -- R.4: the uploader only, unless the uploader is inactive.
  RETURN NEXT is((t.on('s', 'youssef', dismiss)).code, 'SYNC-PERM-01', 'another accountant');
  RETURN NEXT is((t.on('s', 'kenza', dismiss)).code, '42501', 'a finance manager has no grant');
  PERFORM t.on('s', 'ilyas', format('SELECT core.user_set_active(%L, false, ''Left the company'')', t.uid('salma')));
  RETURN NEXT is((t.on('s', 'youssef', dismiss)).value, 'dismissed', 'another accountant once the uploader is inactive');

  -- The uploader comes back while another accountant waits for the item: checked once the lock is held.
  PERFORM t.connect('a', 'b');
  PERFORM dblink_exec('a', 'BEGIN');
  PERFORM t.on('a', 'youssef', dismiss);  -- already dismissed: holds the item's lock, writes nothing
  PERFORM dblink_send_query('b', t.call('youssef', restore));
  RETURN NEXT ok(t.waits('b', 'youssef'), 'the restore waits');
  PERFORM t.on('s', 'ilyas', format('SELECT core.user_set_active(%L, true, ''Back'')', t.uid('salma')));
  PERFORM dblink_exec('a', 'COMMIT');
  RETURN NEXT is((t.result_of('b')).code, 'SYNC-PERM-01', 'then is refused: the uploader is active again');
  PERFORM t.disconnect('a', 'b', 's');
END $$;
