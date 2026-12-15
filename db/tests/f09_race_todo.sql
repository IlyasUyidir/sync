-- Home's to-do against a tick and a draft committing at the same moment (F9.8, F9.3). It commits, so it has a file of its own.

-- Starts a call on connection `con` the way the API starts it: in a transaction at the level the function asks for
-- (its default_transaction_isolation, else read committed).
CREATE FUNCTION t.api_send(con text, who text, fn regprocedure, statement text) RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM dblink_exec(con, 'BEGIN ISOLATION LEVEL ' || coalesce(
    (SELECT split_part(c, '=', 2) FROM pg_proc p, unnest(p.proconfig) c WHERE p.oid = fn AND c LIKE 'default_transaction_isolation=%'),
    'read committed'));
  PERFORM dblink_send_query(con, t.call(who, statement));
END
$$;

CREATE FUNCTION test."F9-13 the to-do reads one moment, close checks included"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
  b boolean;
BEGIN
  -- January to April closed; May's only blocker is the unticked "Cash counted"
  PERFORM t.connect('s', 'a', 'b');
  PERFORM t.on('s', 'kenza', t.close('2025-01-01'));
  PERFORM t.on('s', 'kenza', t.close('2025-02-01'));
  PERFORM t.on('s', 'kenza', t.close('2025-03-01'));
  PERFORM t.on('s', 'kenza', t.close('2025-04-01'));
  PERFORM dblink_exec('s', $q$UPDATE close.checklist_item SET active = true WHERE code = 'cash_counted'$q$);
  RETURN NEXT is((t.on('s', 'kenza', $q$SELECT coalesce(string_agg(to_char(starts_on, 'MM'), ' '), '') FROM home.todo() WHERE list = 'to_close'$q$)).value,
                 '', 'May is blocked by its checklist');

  -- Salma ticks May and saves a draft dated in it, not yet committed; Kenza opens Home
  PERFORM dblink_exec('a', 'BEGIN');
  PERFORM t.on('a', 'salma', $q$SELECT close.tick_set('cash_counted', (SELECT id FROM core.period WHERE starts_on = '2025-05-01'), true)$q$);
  PERFORM t.on('a', 'salma', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-05-20', 'Rent', 'M-1') RETURNING id$q$);
  PERFORM t.api_send('b', 'kenza', 'home.todo()'::regprocedure,
                     $q$SELECT coalesce(string_agg(to_char(starts_on, 'MM'), ' '), '') FROM home.todo() WHERE list = 'to_close'$q$);
  b := t.waits('b', 'kenza');
  PERFORM dblink_exec('a', 'COMMIT');
  r := t.result_of('b');
  PERFORM * FROM dblink_get_result('b') x(value text, code text, message text, detail text);
  PERFORM dblink_exec('b', 'COMMIT');
  RETURN NEXT ok(b, 'the checklist check waits for the tick');
  RETURN NEXT is(r.value, '', 'May is not listed: no moment had it ready (unticked before, a draft after)');
  RETURN NEXT is((t.on('s', 'kenza', t.close('2025-05-01'))).code, 'SYNC-PER-01', 'and the close refuses it for the draft');
  PERFORM t.disconnect('s', 'a', 'b');
END $$;
