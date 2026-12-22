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
  r := t.race('ilyas', t.approve(d), 'hicham', t.approve(d));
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
  r := t.race('aya', format('SELECT core.entry_reverse(%s)', e), 'youssef', format('SELECT core.entry_reverse(%s)', e));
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
  r := t.race('ilyas', t.approve(d), 'hicham', t.close('2025-01-31'));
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
  PERFORM dblink_send_query('b', t.call('ilyas', t.approve(d)));
  RETURN NEXT ok(t.waits('b', 'ilyas'), 'the validation waits for the close');
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_unlock(4242)');
  closed := t.result_of('a');
  late := t.result_of('b');
  RETURN NEXT is(closed.code, NULL, 'the close succeeds');
  RETURN NEXT is(late.code, 'SYNC-ECR-06', 'then the validation is refused');
  PERFORM t.disconnect('s', 'a', 'b');
END $$;

CREATE FUNCTION test."C6-18 a rate waits for the close of its month"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  m date := (SELECT min(starts_on) FROM core.period WHERE status = 'open');
  r record;
BEGIN
  r := t.race('ilyas', t.close(m), 'hicham', format('SELECT core.tva_rate_add(''T20'', 0.21, %L, ''x'')', m + 14));
  RETURN NEXT ok(r.blocked, 'the rate waits for the close');
  RETURN NEXT is((r.first).code, NULL, 'the close succeeds');
  RETURN NEXT is((r.second).code, 'SYNC-RULE-03', 'then the rate is refused');
END $$;

CREATE FUNCTION test."C6-19 two managers add the same rate"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s text := $q$SELECT core.tva_rate_add('T10', 0.11, '2027-01-01', 'x')$q$;
  r record;
BEGIN
  r := t.race('ilyas', s, 'hicham', s);
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first adds it');
  RETURN NEXT is((r.second).code, 'SYNC-REF-02', 'the second is refused');
END $$;

CREATE FUNCTION test."C6-20 two first publishes give versions 1 and 2"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s text := t.publish('RACE', jsonb_build_array(t.line('D', '6131', 'amount'), t.line('C', '5141', 'amount')));
  r record;
BEGIN
  r := t.race('ilyas', s, 'hicham', s);
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is(ARRAY[(r.first).value, (r.second).value], ARRAY['1', '2'], 'versions');
  RETURN NEXT results_eq($q$SELECT version, active FROM core.template WHERE code = 'RACE' ORDER BY version$q$,
                         'VALUES (1, false), (2, true)', 'one active');
END $$;

CREATE FUNCTION test."C7-10 a line edit loses to a submit under way"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d      uuid;
  before record;
  r      record;
BEGIN
  PERFORM t.connect('s');
  d := (t.on('s', 'postgres', $q$SELECT t.draft('2025-06-12')$q$)).value;
  PERFORM t.disconnect('s');
  SELECT version, core.draft_json(d) -> 'lines' AS lines INTO before FROM core.draft_entry WHERE id = d;
  r := t.race('aya', format('SELECT core.draft_submit(%L)', d),
              'aya', format('UPDATE core.draft_line SET debit = debit * 2, credit = credit * 2 WHERE draft_id = %L', d));
  RETURN NEXT ok(r.blocked, 'the edit waits for the submit');
  RETURN NEXT is((r.first).code, NULL, 'the submit succeeds');
  RETURN NEXT is((r.second).code, 'SYNC-ECR-10', 'the edit is refused');
  RETURN NEXT is(core.draft_json(d) -> 'lines', before.lines, 'the submitted lines stay');
  RETURN NEXT is((SELECT (status, version)::text FROM core.draft_entry WHERE id = d), format('(submitted,%s)', before.version), 'and the version');
END $$;

CREATE FUNCTION test."C7-17 of two saves of one version, the second is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  one text := '{"journal": "OD", "date": "2025-06-12", "label": "One", "piece_ref": "P-A", "lines": [{"account_no": "6131", "label": "a", "tax_code": "T20", "debit": "1"}, {"account_no": "5141", "credit": "1"}]}';
  two text := '{"journal": "BQ", "date": "2025-06-13", "label": "Two", "piece_ref": "P-B", "lines": [{"account_no": "6125", "label": "b", "tax_code": "T10", "debit": "2"}, {"account_no": "5161", "credit": "2"}, {"account_no": "6147", "debit": "3"}]}';
  s text := 'SELECT core.draft_save(%L, %L, %s)';
  j jsonb;
  v int;
  r record;
BEGIN
  PERFORM t.connect('s');
  d := (t.on('s', 'postgres', $q$SELECT t.draft('2025-06-12')$q$)).value;
  PERFORM t.disconnect('s');
  v := (SELECT version FROM core.draft_entry WHERE id = d);
  r := t.race('aya', format(s, one, d, v), 'aya', format(s, two, d, v));
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first saves');
  RETURN NEXT is((r.second).code, 'SYNC-ECR-09', 'the second, on the version before, is refused');
  j := core.draft_json(d);
  RETURN NEXT is(((r.first).value::jsonb ->> 'version')::int, (SELECT e.version FROM core.draft_entry e WHERE e.id = d), 'at the version the first was given');
  RETURN NEXT is((SELECT concat_ws(' ', e.journal_code, e.entry_date, e.label, e.piece_ref) FROM core.draft_entry e WHERE e.id = d), 'OD 2025-06-12 One P-A', 'its whole header');
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', l.line_no, l.account_no, l.label, l.tax_code, l.debit, l.credit), ', ' ORDER BY l.line_no) FROM core.draft_line l WHERE l.draft_id = d),
                 '1 6131 a T20 1.00 0.00, 2 5141 0.00 1.00', 'and all its lines');
  RETURN NEXT is((SELECT a.after FROM core.audit_log a WHERE a.object_id = d::text ORDER BY a.id DESC LIMIT 1), j, 'as the audit has it');
END $$;

CREATE FUNCTION test."C7-20 a save, a check or a rebuild never waits for a line another call edits: it is told to reload"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  e uuid;
  x record;
  r record;
  h t.result;
  s text := '{"journal": "OD", "date": "2025-06-12", "label": "Whole", "lines": [{"account_no": "6131", "debit": "1"}]}';
BEGIN
  PERFORM t.connect('s');
  d := (t.on('s', 'postgres', $q$SELECT t.draft('2025-06-12')$q$)).value;
  e := btrim((t.on('s', 'aya', format('SELECT core.draft_from_template(''PUR_EXP'', %L)', t.purchase(jsonb_build_array(t.item(100)), '{"piece_ref": "RB-1"}')))).value, '"');
  -- a direct edit holds a line and has not reached the draft yet: what its trigger would wait for
  FOR x IN SELECT * FROM (VALUES ('a check', d, format('SELECT core.draft_check(%L, %L, %s)', s, d, (SELECT y.version FROM core.draft_entry y WHERE y.id = d))),
      ('a save', d, format('SELECT core.draft_save(%L, %L, %s)', s, d, (SELECT y.version FROM core.draft_entry y WHERE y.id = d))),
      ('a rebuild', e, format('SELECT core.draft_regenerate(%L, %s, %L)', e, (SELECT y.version FROM core.draft_entry y WHERE y.id = e), t.purchase(jsonb_build_array(t.item(200)))))) v(what, id, call) LOOP
    r := t.race('postgres', format('SELECT line_no FROM core.draft_line WHERE draft_id = %L AND line_no = 1 FOR UPDATE', x.id), 'aya', x.call);
    RETURN NEXT is(r.blocked, false, x.what || ' does not wait for the line');
    RETURN NEXT is((r.second).code, 'SYNC-ECR-09', 'and is told the draft changed');
  END LOOP;
  -- a line added by hand waits for the save, before it takes its number
  -- (the draft is held, the line's insert starts, then the save takes the same number)
  PERFORM t.connect('a', 'b');
  PERFORM dblink_exec('a', 'BEGIN');
  PERFORM t.on('a', 'postgres', format('SELECT id FROM core.draft_entry WHERE id = %L FOR UPDATE', d));
  PERFORM dblink_send_query('b', t.call('aya', format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 3, ''5141'', 0, 1)', d)));
  RETURN NEXT ok(t.waits('b', 'aya'), 'a line added by hand waits for the draft');
  h := t.on('a', 'aya', format('SELECT core.draft_save(%L, %L, %s)', jsonb_set(s::jsonb, '{lines}', (SELECT jsonb_agg('{"account_no": "6131", "debit": "1"}'::jsonb) FROM generate_series(1, 3))),
                               d, (SELECT y.version FROM core.draft_entry y WHERE y.id = d)));
  PERFORM dblink_exec('a', 'COMMIT');
  RETURN NEXT is(h.code, NULL, 'and never holds the save, which gives its number to another');
  RETURN NEXT is((t.result_of('b')).code, '23505', 'then finds it taken');
  PERFORM t.disconnect('a', 'b');
  r := t.race('aya', format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 4, ''5141'', 0, 1)', d),
              'aya', format('SELECT core.draft_save(%L, %L, %s)', s, d, (SELECT y.version FROM core.draft_entry y WHERE y.id = d)));
  RETURN NEXT is(concat_ws(' ', r.blocked, (r.first).code, (r.second).code), 't SYNC-ECR-09', 'and the save waits for a line added first, then is refused');
  -- a check leaves nothing held: what it did is undone, its call not ended yet
  PERFORM t.on('s', 'postgres', 'BEGIN');
  h := t.on('s', 'aya', format('SELECT core.draft_check(%L, %L, %s)', s, d, (SELECT y.version FROM core.draft_entry y WHERE y.id = d)));
  RETURN NEXT is(h.code, NULL, 'a check, in a call not ended yet');
  PERFORM t.connect('n');
  h := t.on('n', 'postgres', format('SELECT 1 FROM core.draft_entry e JOIN core.draft_line l ON l.draft_id = e.id WHERE e.id = %L FOR UPDATE NOWAIT', d));
  RETURN NEXT is(h.code, NULL, 'holds neither the draft nor its lines');
  PERFORM t.on('s', 'postgres', 'ROLLBACK');
  PERFORM t.disconnect('n', 's');
END $$;

CREATE FUNCTION test."C17-4 two uploads of one file give one document"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n bigint := (SELECT count(*) FROM core.document);
  r record;
BEGIN
  r := t.race('aya', t.upload($q$'%PDF-race'::bytea$q$), 'youssef', t.upload($q$'%PDF-race'::bytea$q$));
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT isnt((r.first).value, NULL, 'the first gets an id');
  RETURN NEXT is((r.second).value, (r.first).value, 'the second gets the same id');
  RETURN NEXT is((SELECT count(*) FROM core.document), n + 1, 'one row');
END $$;

CREATE FUNCTION test."C1-15 two refreshes of one token rotate once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s record;
  r record;
BEGIN
  PERFORM t.connect('s');
  SELECT * INTO s FROM dblink('s', $q$SELECT (x).sid, (x).cookie FROM (SELECT t.sign_in('youssef') x OFFSET 0) q$q$) q(sid uuid, cookie text);
  PERFORM t.disconnect('s');
  r := t.race('anon', t.refresh(s.cookie), 'anon', t.refresh(s.cookie));
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is((t.claims((r.first).value::json ->> 'access_token') ->> 'sid')::uuid, s.sid, 'the first gets a token');
  RETURN NEXT is((t.claims((r.second).value::json ->> 'access_token') ->> 'sid')::uuid, s.sid, 'so does the second, for the same session');
  RETURN NEXT is((SELECT (prev_refresh_hash = sha256(decode(translate(s.cookie, '-_', '+/') || '=', 'base64')), revoked_at)::text
                    FROM core.session WHERE id = s.sid), '(t,)', 'one rotation: the first token is the previous one');
END $$;

CREATE FUNCTION test."C1-19 a sign-in loses to a reset under way"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.password('omar', 'old password 1')$q$);
  PERFORM t.disconnect('s');
  r := t.race('admin', format('SELECT core.user_reset_password(%L, ''new password 2'')', t.uid('omar')), 'anon', t.login('omar', 'old password 1'));
  RETURN NEXT ok(r.blocked, 'the sign-in waits for the reset');
  RETURN NEXT is((r.first).code, NULL, 'the reset succeeds');
  RETURN NEXT is((r.second).code, 'SYNC-AUTH-01', 'the old password is refused');
  RETURN NEXT is((SELECT count(*) FROM core.session x WHERE x.user_id = t.uid('omar') AND core.session_active(x)), 0::bigint, 'no live session');
END $$;

CREATE FUNCTION test."C2-9 a reset during a validation cuts nothing in half"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d   uuid;
  tok text;
  r   record;
BEGIN
  PERFORM t.connect('s');
  d := (t.on('s', 'postgres', $q$SELECT t.submitted('2025-06-13')$q$)).value;
  tok := (t.on('s', 'postgres', $q$SELECT (t.sign_in('ilyas')).token$q$)).value;
  PERFORM t.disconnect('s');
  r := t.race('ilyas', t.approve(d), 'admin', format('SELECT core.user_reset_password(%L, ''new password 2'')', t.uid('ilyas')));
  RETURN NEXT is((r.first).code, NULL, 'the validation commits');
  RETURN NEXT is((SELECT count(*) FROM core.entry e JOIN core.entry_seal s ON s.entry_id = e.id WHERE e.draft_id = d), 1::bigint, 'whole, with its seal');
  RETURN NEXT is((r.second).code, NULL, 'so does the reset');
  RETURN NEXT is((t.whoami(tok)).code, 'SYNC-AUTH-03', 'the manager is out at the next request');
END $$;

CREATE FUNCTION test."C2-11 two sysadmins deactivate each other 300 times"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  cut    text := 'SELECT core.user_set_active(%L, false, ''x'')';
  a      t.result;
  b      t.result;
  n      int;
  none   int := 0;
  codes  text[] := '{}';
BEGIN
  PERFORM t.connect('s', 'a', 'b');
  PERFORM dblink_exec('s', $q$INSERT INTO core.app_user (email, full_name, role, password_hash, must_change_password)
                              VALUES ('nadia@sync.test', 'Nadia', 'sysadmin', '!', false)$q$);
  FOR i IN 1..300 LOOP
    -- Both are signed in before they act.
    PERFORM t.on('s', 'admin', 'SELECT 1'), t.on('s', 'nadia', 'SELECT 1');
    PERFORM dblink_send_query('a', t.call('admin', format(cut, t.uid('nadia'))));
    PERFORM dblink_send_query('b', t.call('nadia', format(cut, t.uid('admin'))));
    a := t.result_of('a');
    b := t.result_of('b');
    -- A connection is free again only once its result has been read to the end.
    PERFORM t.result_of('a'), t.result_of('b');
    codes := codes || coalesce(a.code, 'done') || coalesce(b.code, 'done');
    SELECT count(*) INTO n FROM core.app_user WHERE role = 'sysadmin' AND active;
    none := none + (n = 0)::int;
    PERFORM dblink_exec('s', $q$UPDATE core.app_user SET active = true WHERE role = 'sysadmin' AND NOT active$q$);
  END LOOP;
  PERFORM t.disconnect('s', 'a', 'b');
  RETURN NEXT is(none, 0, 'always one left');
  RETURN NEXT is((SELECT count(*) FROM unnest(codes) c WHERE c = 'done'), 300::bigint, 'exactly one wins each time');
  RETURN NEXT is((SELECT array_agg(DISTINCT c ORDER BY c) <@ ARRAY['SYNC-AUTH-03', 'SYNC-USR-02', 'done'] FROM unnest(codes) c), true,
                 'no deadlock: ' || (SELECT string_agg(DISTINCT c, ', ') FROM unnest(codes) c));
END $$;

CREATE FUNCTION test."C2-12 a password reset and its user's work never deadlock"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  reset text := 'SELECT core.user_reset_password(%L, ''new password 2'')';
  d     uuid;
  a     t.result;
  b     t.result;
BEGIN
  PERFORM t.connect('s', 'a', 'b');
  d := (t.on('s', 'postgres', $q$SELECT t.draft('2025-06-14')$q$)).value;
  -- The reset holds the user's row while it hashes the password; the edit then writes an audit row of that user.
  PERFORM dblink_send_query('a', t.call('admin', format(reset, t.uid('aya'))));
  PERFORM pg_sleep(0.05);
  PERFORM dblink_send_query('b', t.call('aya', format('UPDATE core.draft_entry SET label = ''Edited'' WHERE id = %L', d)));
  a := t.result_of('a');
  b := t.result_of('b');
  PERFORM t.result_of('a'), t.result_of('b');
  RETURN NEXT is(a.code, NULL, 'the reset succeeds');
  RETURN NEXT is(b.code, NULL, 'so does the edit that started before it ended');

  PERFORM dblink_exec('s', $q$INSERT INTO core.app_user (email, full_name, role, password_hash, must_change_password)
                              VALUES ('samir@sync.test', 'Samir', 'sysadmin', '!', false)$q$);
  PERFORM t.on('s', 'admin', 'SELECT 1'), t.on('s', 'samir', 'SELECT 1');
  PERFORM dblink_send_query('a', t.call('admin', format(reset, t.uid('samir'))));
  PERFORM dblink_send_query('b', t.call('samir', format(reset, t.uid('admin'))));
  a := t.result_of('a');
  b := t.result_of('b');
  PERFORM t.disconnect('s', 'a', 'b');
  RETURN NEXT is((a.code, b.code)::text, '(,)', 'two sysadmins reset each other');
END $$;

CREATE FUNCTION test."C3-9 two accounts added at once see each other"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  add text := 'INSERT INTO core.account (number, label) VALUES (%L, ''x'')';
  r   record;
BEGIN
  r := t.race('aya', format(add, '61261'), 'youssef', format(add, '612611'));
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is((SELECT parent FROM core.account WHERE number = '612611'), '61261', 'its parent is the first');
  RETURN NEXT is(core.is_postable('61261'), false, 'which is not postable any more');
  r := t.race('aya', format(add, '61262'), 'youssef', format(add, '61262'));
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,SYNC-REF-02)', 'the same number twice');
END $$;

CREATE FUNCTION test."C3-10 no posting on an account going inactive"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  off text := 'UPDATE core.account SET active = false WHERE number = %L';
  d   uuid;
  e   uuid;
  r   record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'aya', $q$INSERT INTO core.account (number, label) VALUES ('61251', 'a'), ('61252', 'b')$q$);
  d := (t.on('s', 'postgres', $q$SELECT t.submitted('2025-06-15', 'aya', 10, '61251')$q$)).value;
  e := (t.on('s', 'postgres', $q$SELECT t.submitted('2025-06-15', 'aya', 10, '61252')$q$)).value;
  PERFORM t.disconnect('s');
  r := t.race('ilyas', t.approve(d), 'youssef', format(off, '61251'));
  RETURN NEXT ok(r.blocked, 'the deactivation waits for the posting');
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,SYNC-REF-04)', 'then is refused');
  r := t.race('youssef', format(off, '61252'), 'ilyas', t.approve(e));
  RETURN NEXT ok(r.blocked, 'the posting waits for the deactivation');
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,SYNC-ECR-03)', 'then is refused');
END $$;

CREATE FUNCTION test."C4-7 two parties with one ICE added at once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  add text := 'INSERT INTO core.party (kind, name, ice, payment_terms_days, sector_decree_ref) VALUES (''both'', %L, ''000000000000388'', %s, %L)';
  r   record;
BEGIN
  r := t.race('aya', format(add, 'One', 60, NULL), 'youssef', format(add, 'Two', 60, NULL));
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is(((r.second).code, (r.second).message)::text, '(SYNC-REF-02,"Already exists: One has this ICE")', 'then is refused, naming it');
  RETURN NEXT is((t.run('aya', format(add, 'Three', 150, '  '))).code, 'SYNC-REF-06', '150 days with a blank decree');
END $$;

-- A reaction trigger holds one validation between its entry and its seal.
CREATE FUNCTION test."C13-3 a pinned report ignores a later seal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q    text := $q$SELECT coalesce(sum(debit), 0) FROM core.trial_balance('2025-06-16', '2025-06-16', false, %s) WHERE account_no = '6131'$q$;
  slow uuid;
  fast uuid;
  e1   bigint;
  e2   bigint;
  pin  bigint;
BEGIN
  PERFORM t.connect('s', 'a');
  slow := (t.on('s', 'postgres', $q$SELECT t.submitted('2025-06-16', 'aya', 5)$q$)).value;
  fast := (t.on('s', 'postgres', $q$SELECT t.draft('2025-06-16', 'aya', 3)$q$)).value;
  -- Another journal: two validations in one journal take turns on its counter.
  PERFORM t.on('s', 'aya', format('UPDATE core.draft_entry SET journal_code = ''BQ'' WHERE id = %L', fast));
  PERFORM t.on('s', 'aya', format('SELECT core.draft_submit(%L)', fast));
  PERFORM dblink_exec('s', format($q$
    CREATE FUNCTION t.hold_entry() RETURNS trigger LANGUAGE plpgsql AS
      $f$BEGIN IF NEW.draft_id = %L THEN PERFORM pg_advisory_xact_lock(4343); END IF; RETURN NULL; END$f$;
    GRANT USAGE ON SCHEMA t TO sync_engine;
    CREATE CONSTRAINT TRIGGER m_98_hold AFTER INSERT ON core.entry DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION t.hold_entry()$q$, slow));
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_lock(4343)');
  PERFORM dblink_send_query('a', t.call('ilyas', t.approve(slow)));
  RETURN NEXT ok(t.waits('a', 'ilyas'), 'the first validation has its entry, not its seal');
  e2 := (t.on('s', 'hicham', t.approve(fast))).value;
  pin := (SELECT id FROM core.entry_seal WHERE entry_id = e2);
  PERFORM t.on('s', 'postgres', 'SELECT pg_advisory_unlock(4343)');
  e1 := (t.result_of('a')).value;
  PERFORM dblink_exec('s', 'DROP TRIGGER m_98_hold ON core.entry');
  PERFORM t.disconnect('s', 'a');
  RETURN NEXT ok(e1 < e2, 'the first entry has the lower id');
  RETURN NEXT is(t.must('omar', format(q, pin)), '3.00', 'pinned at the second: it alone counts');
  RETURN NEXT is(t.must('omar', format(q, 'NULL')), '8.00', 'without a pin: both');
END $$;

CREATE FUNCTION test."C15-5 copies of an invoice are numbered once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  x text := $q$SELECT core.export_log('invoice', '{"invoice_id": "77"}')$q$;
  r record;
  b t.result;
BEGIN
  r := t.race('aya', x, 'youssef', x);
  RETURN NEXT ok(r.blocked, 'the second waits for the first');
  RETURN NEXT is(((r.first).value::json ->> 'copy_no') || ' ' || ((r.second).value::json ->> 'copy_no'), '1 2', 'copies 1 and 2');
  -- Two sessions that both read the table before either exports.
  PERFORM t.connect('s', 'a', 'b');
  PERFORM t.on('s', 'youssef', 'SELECT 1');
  PERFORM dblink_exec(c, 'BEGIN ISOLATION LEVEL REPEATABLE READ'), t.on(c, 'postgres', 'SELECT count(*) FROM core.export_log') FROM unnest(ARRAY['a', 'b']) c;
  PERFORM t.on('a', 'aya', x);
  PERFORM dblink_exec('a', 'COMMIT');
  b := t.on('b', 'youssef', x);
  PERFORM dblink_exec('b', 'COMMIT');
  PERFORM t.disconnect('s', 'a', 'b');
  RETURN NEXT is(b.code, '23505', 'the one on an old snapshot fails');
  RETURN NEXT results_eq($q$SELECT copy_no FROM core.export_log WHERE params ->> 'invoice_id' = '77' ORDER BY 1$q$, 'VALUES (1), (2), (3)', 'no number twice');
END $$;

CREATE FUNCTION test."C3-11 a publish and a deactivation of its account take turns"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'aya', $q$INSERT INTO core.account (number, label) VALUES ('61253', 'a'), ('61254', 'b')$q$);
  PERFORM t.disconnect('s');
  r := t.race('ilyas', t.publish('TPA', jsonb_build_array(t.line('D', '61253', 'amount'), t.line('C', '5141', 'amount')), 'OD'),
              'youssef', $q$UPDATE core.account SET active = false WHERE number = '61253'$q$);
  RETURN NEXT ok(r.blocked, 'the deactivation waits for the publish');
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,SYNC-REF-04)', 'then is refused');
  r := t.race('youssef', $q$UPDATE core.account SET active = false WHERE number = '61254'$q$,
              'ilyas', t.publish('TPB', jsonb_build_array(t.line('D', '61254', 'amount'), t.line('C', '5141', 'amount')), 'OD'));
  RETURN NEXT ok(r.blocked, 'the publish waits for the deactivation');
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,SYNC-ECR-03)', 'then is refused');
END $$;

CREATE FUNCTION test."C3-13 a publish and a sub-account of its account take turns"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  add text := 'INSERT INTO core.account (number, label) VALUES (%L, ''x'')';
  r   record;
BEGIN
  r := t.race('ilyas', t.publish('TPC', jsonb_build_array(t.line('D', '6133', 'amount'), t.line('C', '5141', 'amount')), 'OD'),
              'youssef', format(add, '61331'));
  RETURN NEXT ok(r.blocked, 'the sub-account waits for the publish');
  RETURN NEXT is(((r.first).code, (r.second).code, (r.second).message)::text,
                 '(,SYNC-REF-11,"Account 6133 is in use by template TPC")', 'then is refused');
  RETURN NEXT is(core.is_postable('6133'), true, 'the template keeps its account');
  r := t.race('youssef', format(add, '61341'),
              'ilyas', t.publish('TPD', jsonb_build_array(t.line('D', '6134', 'amount'), t.line('C', '5141', 'amount')), 'OD'));
  RETURN NEXT ok(r.blocked, 'the publish waits for the sub-account');
  RETURN NEXT is(((r.first).code, (r.second).code)::text, '(,SYNC-ECR-03)', 'then is refused');
END $$;
