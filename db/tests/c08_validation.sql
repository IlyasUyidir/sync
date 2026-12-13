CREATE FUNCTION test."C8-1 a valid draft posts with the next number"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1 bigint := t.posted('2025-06-10');
  d  uuid := t.submitted('2025-06-11', 'salma', 250.50);
  e2 bigint := t.must('kenza', t.approve(d));
BEGIN
  RETURN NEXT is((SELECT number FROM core.entry WHERE id = e2), (SELECT number + 1 FROM core.entry WHERE id = e1), 'number');
  RETURN NEXT is((SELECT ref FROM core.entry WHERE id = e2),
                 (SELECT 'OD-' || lpad(number::text, 4, '0') FROM core.entry WHERE id = e2), 'ref');
  RETURN NEXT set_eq(
    format('SELECT line_no, account_no, party_id, label, tax_code, debit, credit FROM core.entry_line WHERE entry_id = %s', e2),
    format('SELECT line_no, account_no, party_id, label, tax_code, debit, credit FROM core.draft_line WHERE draft_id = %L', d),
    'lines equal the draft''s');
  RETURN NEXT is((SELECT (status, posted_entry_id)::text FROM core.draft_entry WHERE id = d), format('(posted,%s)', e2), 'draft posted');
  RETURN NEXT is((SELECT count(*) FROM core.entry_seal WHERE entry_id = e2), 1::bigint, 'sealed');
END $$;

CREATE FUNCTION test."C8-2 a stale version is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d    uuid := t.submitted('2025-06-10');
  seen text := t.approve(d);
BEGIN
  PERFORM t.must('salma', format('SELECT core.draft_withdraw(%L)', d));
  PERFORM t.must('salma', format('UPDATE core.draft_line SET debit = debit * 2, credit = credit * 2 WHERE draft_id = %L', d));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is((t.run('kenza', seen)).code, 'SYNC-ECR-09', 'the version the manager saw');
  RETURN NEXT is((t.run('kenza', t.approve(d))).code, NULL, 'the current version');
END $$;

-- A maker reaches this check only once promoted (C8-10); before that the role check refuses first.
CREATE FUNCTION test."C8-3 a maker cannot validate their own draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.submitted('2025-06-10');
BEGIN
  RETURN NEXT is((t.run('salma', t.approve(d))).code, '42501', 'an accountant has no access to the function');
  RETURN NEXT is((t.run('salma', t.approve(d), 'finance_manager')).code, 'SYNC-PERM-01', 'nor with the role of another');
  RETURN NEXT is((SELECT status::text FROM core.draft_entry WHERE id = d), 'submitted', 'the draft stays submitted');
  RETURN NEXT throws_ok(format(
    'INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
     SELECT id, ''OD'', 9999, ''2025-06-10'', ''x'', ''x'', %L, %L, %L, now() FROM core.fiscal_year WHERE label = ''2025''',
    d, t.uid('salma'), t.uid('salma')), '23514', NULL, 'the table refuses maker = checker');
END $$;

CREATE FUNCTION test."C8-4 nobody changes or deletes ledger rows"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e   bigint := t.posted('2025-06-10');
  tab text;
  who text;
  cmd text;
BEGIN
  FOREACH tab IN ARRAY ARRAY['entry', 'entry_line', 'entry_seal'] LOOP
    FOREACH cmd IN ARRAY ARRAY['UPDATE core.%s SET id = DEFAULT', 'DELETE FROM core.%s', 'TRUNCATE core.%s CASCADE'] LOOP
      cmd := format(cmd, tab);
      FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar', 'ilyas', 'anon', 'sync_engine', 'sync_ops', 'sync_backup'] LOOP
        RETURN NEXT is((t.run(who, cmd)).code, '42501', who || ': ' || cmd);
      END LOOP;
      RETURN NEXT is((t.run('postgres', cmd)).code, 'SYNC-ECR-00', 'even the superuser: ' || cmd);
    END LOOP;
  END LOOP;
END $$;

CREATE FUNCTION test."C8-5 a failure after numbering leaves no gap"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
  n int := (SELECT number FROM core.entry WHERE id = e);
  d uuid := t.submitted('2025-06-11');
  r t.result;
BEGIN
  CREATE FUNCTION t.fail() RETURNS trigger LANGUAGE plpgsql AS
    'BEGIN RAISE EXCEPTION USING ERRCODE = ''PT409'', MESSAGE = format(''failed on number %s'', NEW.number), HINT = ''SYNC-TEST''; END';
  CREATE CONSTRAINT TRIGGER m_99_test AFTER INSERT ON core.entry
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION t.fail();
  r := t.run('kenza', t.approve(d));
  RETURN NEXT is(r.message, format('failed on number %s', n + 1), 'the number was given, then the insert failed');
  RETURN NEXT is((SELECT last_number FROM core.journal_counter WHERE journal_code = 'OD'), n, 'counter unchanged');
  DROP TRIGGER m_99_test ON core.entry;
  e := t.must('kenza', t.approve(d));
  RETURN NEXT is((SELECT number FROM core.entry WHERE id = e), n + 1, 'the next entry takes that number');
END $$;

CREATE FUNCTION test."C8-6 nobody inserts into the ledger directly"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  tab text;
  who text;
BEGIN
  FOREACH tab IN ARRAY ARRAY['entry', 'entry_line', 'entry_seal'] LOOP
    FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar', 'ilyas', 'anon', 'sync_ops', 'sync_backup',
      'sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep', 'sync_close', 'sync_home', 'sync_cmd'] LOOP
      RETURN NEXT is((t.run(who, format('INSERT INTO core.%s DEFAULT VALUES', tab))).code, '42501', who || ': ' || tab);
    END LOOP;
  END LOOP;
END $$;

CREATE FUNCTION test."C8-7 a refused validation leaves one refusal row only"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e      bigint := t.posted('2025-06-10');
  d      uuid := t.submitted('2025-06-11');
  last   bigint := (SELECT max(id) FROM core.audit_log);
  state  text := 'SELECT concat_ws(''|'', (SELECT x::text FROM core.draft_entry x WHERE id = %L),
                    (SELECT count(*) FROM core.entry), (SELECT count(*) FROM core.entry_line), (SELECT count(*) FROM core.entry_seal),
                    (SELECT string_agg(c::text, '','') FROM core.journal_counter c))';
  before text;
  after  text;
BEGIN
  EXECUTE format(state, d) INTO before;
  RETURN NEXT is((t.run('kenza', format('SELECT core.draft_approve(%L, 99)', d))).code, 'SYNC-ECR-09', 'refused');
  EXECUTE format(state, d) INTO after;
  RETURN NEXT is(after, before, 'draft, ledger and counter unchanged');
  RETURN NEXT results_eq(
    format('SELECT category, action, object_id, left(reason, 11), user_id FROM core.audit_log WHERE id > %s', last),
    format('VALUES (''refusal'', ''draft_approve'', %L, ''SYNC-ECR-09'', %L::uuid)', d, t.uid('kenza')), 'one refusal row');
END $$;

CREATE FUNCTION test."C8-9 a month closed after submit refuses the validation"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  r t.result;
BEGIN
  PERFORM t.close_upto('2025-04-30');
  d := t.submitted('2025-05-10');
  -- period_close refuses while the draft is live; the real path is the race of C10-6.
  UPDATE core.period SET status = 'closed', closed_at = now(), closed_by = t.uid('kenza') WHERE id = t.month('2025-05-10');
  r := t.run('kenza', t.approve(d));
  RETURN NEXT is(r.code, 'SYNC-ECR-06', 'refused');
  RETURN NEXT is(r.message, 'Month 05/2025 is closed; date it in 06/2025', 'names the first open month');
END $$;

CREATE FUNCTION test."C8-10 a promoted maker still cannot validate their draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.submitted('2025-06-10');
BEGIN
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''finance_manager'', ''Promoted'')', t.uid('salma')));
  RETURN NEXT is((t.run('salma', t.approve(d))).code, 'SYNC-PERM-02', 'the maker');
  RETURN NEXT is((t.run('kenza', t.approve(d))).code, NULL, 'another finance manager');
END $$;

CREATE FUNCTION test."C8-11 opening entries: maker system, checker the manager"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  e bigint;
BEGIN
  PERFORM t.posted('2025-06-10', 700);
  d := t.opening_draft();
  e := t.must('kenza', t.approve(d));
  RETURN NEXT is((SELECT u.role::text FROM core.entry x JOIN core.app_user u ON u.id = x.created_by WHERE x.id = e), 'system', 'maker');
  RETURN NEXT is((SELECT validated_by FROM core.entry WHERE id = e), t.uid('kenza'), 'checker');
  RETURN NEXT results_eq(format('SELECT account_no, debit, credit FROM core.entry_line WHERE entry_id = %s ORDER BY line_no', e),
                         $q$VALUES ('5141', 0.00, 700.00), ('1181', 700.00, 0.00)$q$, 'balances and result carried over');
END $$;

CREATE FUNCTION test."C8-12 a plugin block with no message still blocks"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.submitted('2025-06-10');
  r t.result;
BEGIN
  CREATE FUNCTION t.mute(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
    LANGUAGE sql BEGIN ATOMIC SELECT 'block'::text, NULL::text; END;
  GRANT USAGE ON SCHEMA t TO sync_engine;
  INSERT INTO core.plugin (code, db_role, meta_key) VALUES ('stub', 'stub', 'stub');
  INSERT INTO core.draft_check (code, plugin, fn) VALUES ('stub', 'stub', 't.mute(uuid, text)');
  r := t.run('kenza', t.approve(d));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-15 Blocked by: check stub', 'refused, naming the check');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE draft_id = d), 0::bigint, 'nothing posted');
END $$;

CREATE FUNCTION test."C8-13 a line on an inactive party is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.must('salma', format('SELECT core.draft_from_template(''PUR_EXP'', %L)', t.purchase(jsonb_build_array(t.item(100)))))::uuid;
  r t.result;
BEGIN
  PERFORM t.must('salma', $q$UPDATE core.party SET active = false WHERE name = 'Atlas'$q$);
  r := t.run('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code, 'SYNC-ECR-17', 'submit refused');
  RETURN NEXT ok(r.message LIKE '%Atlas is inactive; reactivate it first%', 'naming the party');
END $$;

CREATE FUNCTION test."C8-14 entry refs keep every digit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  -- as only a superuser can: every trigger off
  SET LOCAL session_replication_role = replica;
  EXECUTE $q$INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
                      SELECT y.id, 'OD', n, '2025-06-10', 'x', 'x', gen_random_uuid(), t.uid('salma'), t.uid('kenza'), now()
                        FROM core.fiscal_year y, (VALUES (42), (1000), (10000), (123456)) v(n)$q$;
  SET LOCAL session_replication_role = origin;
  RETURN NEXT is((SELECT string_agg(ref, ' ' ORDER BY number) FROM core.entry), 'OD-0042 OD-1000 OD-10000 OD-123456', 'refs');
END $$;

CREATE FUNCTION test."C8-15 a promoted maker cannot reject their own draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.submitted('2025-06-10');
BEGIN
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''finance_manager'', ''Promoted'')', t.uid('salma')));
  RETURN NEXT is((t.run('salma', format('SELECT core.draft_reject(id, version, ''Wrong account used'') FROM core.draft_entry WHERE id = %L', d))).code, 'SYNC-PERM-02', 'the maker');
  RETURN NEXT is((SELECT status FROM core.draft_entry WHERE id = d), 'submitted', 'still submitted');
END $$;
