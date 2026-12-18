CREATE FUNCTION test."C2-1 the sysadmin cannot read the ledger"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  tab text;
BEGIN
  FOREACH tab IN ARRAY ARRAY['entry', 'entry_line', 'draft_entry', 'draft_line', 'party', 'account', 'document'] LOOP
    RETURN NEXT is((t.run('ilyas', format('SELECT count(*) FROM core.%I', tab))).code, '42501', tab);
  END LOOP;
END $$;

CREATE FUNCTION test."C2-2 a role change is audited with its reason"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s    t.signed_in := t.sign_in('salma');
  last bigint := (SELECT max(id) FROM core.audit_log);
BEGIN
  RETURN NEXT is((t.run('ilyas', format('SELECT core.user_set_role(%L, ''auditor'', ''  '')', t.uid('salma')))).code, 'SYNC-PER-04', 'a reason is needed');
  SELECT max(id) INTO last FROM core.audit_log;
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''auditor'', ''New job'')', t.uid('salma')));
  RETURN NEXT results_eq(
    format('SELECT category, before, after, reason FROM core.audit_log WHERE id > %s', last),
    $q$VALUES ('admin', '{"role": "accountant"}'::jsonb, '{"role": "auditor", "sessions_revoked": 1}'::jsonb, 'New job')$q$,
    'one row: role before and after, sessions cut (C1.43), reason');
END $$;

CREATE FUNCTION test."C2-3 the sysadmin cannot change their own role"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''sysadmin'', ''Second admin'')', t.uid('omar')));
  RETURN NEXT is((t.run('ilyas', format('SELECT core.user_set_role(%L, ''finance_manager'', ''x'')', t.uid('ilyas')))).code, 'SYNC-USR-01', 'refused, even with a second one');
END $$;

-- The caller is an active sysadmin, so the last one can only be the caller (C2-10) or the loser of a race (C2-11).
CREATE FUNCTION test."C2-4 the last active sysadmin stays"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('sync_engine', format('SELECT core.keep_one_sysadmin(%L)', t.uid('ilyas')))).code, 'SYNC-USR-02', 'the guard refuses the last one');
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''sysadmin'', ''Second admin'')', t.uid('omar')));
  RETURN NEXT is((t.run('omar', format('SELECT core.user_set_active(%L, false, ''Left'')', t.uid('ilyas')))).code, NULL, 'one of two may go');
  RETURN NEXT is((t.run('omar', format('SELECT core.user_set_active(%L, false, ''Left'')', t.uid('omar')))).code, 'SYNC-USR-01', 'the last may not');
  RETURN NEXT is((SELECT count(*) FROM core.app_user WHERE role = 'sysadmin' AND active), 1::bigint, 'one left');
END $$;

CREATE FUNCTION test."C2-5 a role change ends every session"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a t.signed_in := t.sign_in('salma');
  b t.signed_in := t.sign_in('salma');
BEGIN
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''auditor'', ''New job'')', t.uid('salma')));
  RETURN NEXT is((SELECT array_agg(DISTINCT revoked_reason) FROM core.session WHERE user_id = t.uid('salma')), ARRAY['role_change'], 'all revoked');
  RETURN NEXT is((t.whoami(a.token)).code, 'SYNC-AUTH-03', 'first browser');
  RETURN NEXT is((t.whoami(b.token)).code, 'SYNC-AUTH-03', 'second browser');
END $$;

CREATE FUNCTION test."C2-6 the system user cannot sign in"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  u core.app_user := (SELECT x FROM core.app_user x WHERE x.role = 'system');
  s text;
BEGIN
  RETURN NEXT is(u.password_hash, '!', 'no password');
  RETURN NEXT is((t.run('anon', format('SELECT core.login(%L, ''!'')', u.email))).code, 'SYNC-AUTH-01', 'the stored text is not a password');
  UPDATE core.app_user SET password_hash = ext.crypt('right password', ext.gen_salt('bf', 4)) WHERE id = u.id;
  RETURN NEXT is((t.run('anon', format('SELECT core.login(%L, ''right password'')', u.email))).code, 'SYNC-AUTH-01', 'not even with a password');
  FOREACH s IN ARRAY ARRAY['SELECT core.user_set_role(%L, ''auditor'', ''x'')', 'SELECT core.user_set_active(%L, false, ''x'')',
                           'SELECT core.user_reset_password(%L, ''long enough password'')'] LOOP
    RETURN NEXT is((t.run('ilyas', format(s, u.id))).code, 'SYNC-USR-03', left(s, 35));
  END LOOP;
END $$;

CREATE FUNCTION test."C2-7 the auditor sees a new finance manager"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  id text := t.must('ilyas', $q$SELECT core.user_create('rachid@sync.test', 'Rachid', 'finance_manager', 'temporary password')$q$);
BEGIN
  RETURN NEXT is(t.must('omar', format(
      'SELECT string_agg(concat_ws('' '', category, action, after ->> ''role'', user_email), ''; '') FROM core.audit_log WHERE object_id = %L', id)),
    'admin user_create finance_manager ilyas@sync.test', 'one row');
END $$;

CREATE FUNCTION test."C2-8 drafts of a deactivated maker can be discarded"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d       uuid := t.draft('2025-06-10');
  discard text := format('SELECT core.draft_discard(%L, ''Maker left'')', d);
BEGIN
  RETURN NEXT is((t.run('youssef', discard)).code, 'SYNC-PERM-01', 'while the maker is active');
  PERFORM t.must('ilyas', format('SELECT core.user_set_active(%L, false, ''Left'')', t.uid('salma')));
  RETURN NEXT is((SELECT status::text FROM core.draft_entry WHERE id = d), 'draft', 'the draft stays');
  RETURN NEXT is((t.run('youssef', discard)).code, NULL, 'another accountant discards it');
  RETURN NEXT results_eq(format('SELECT user_id, reason FROM core.audit_log WHERE action = ''draft_discard'' AND object_id = %L', d),
                         format('VALUES (%L::uuid, ''Maker left'')', t.uid('youssef')), 'audited');
END $$;

CREATE FUNCTION test."C2-10 the only sysadmin gets the clearer refusal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((SELECT count(*) FROM core.app_user WHERE role = 'sysadmin' AND active), 1::bigint, 'only one');
  RETURN NEXT is((t.run('ilyas', format('SELECT core.user_set_role(%L, ''auditor'', ''x'')', t.uid('ilyas')))).code, 'SYNC-USR-01', 'role');
  RETURN NEXT is((t.run('ilyas', format('SELECT core.user_set_active(%L, false, ''x'')', t.uid('ilyas')))).code, 'SYNC-USR-01', 'deactivation');
END $$;

CREATE FUNCTION test."C2-13 the security log flags what is suspicious"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in;
  q text := $q$SELECT string_agg(event || '=' || suspicious, ' ' ORDER BY at, id) FROM core.v_security_log WHERE user_email = %L$q$;
  who text;
BEGIN
  PERFORM t.password('salma', 'right password');
  PERFORM t.run('anon', t.login('salma', 'wrong password'));
  PERFORM t.run('anon', t.login('salma', 'wrong password', '10.0.0.2'));
  RETURN NEXT is(t.must('ilyas', format(q, 'salma@sync.test')), 'login_failure=false login_failure=false', 'two failures');
  PERFORM t.run('anon', t.login('salma', 'wrong password', '10.0.0.3'));
  RETURN NEXT is(t.must('ilyas', format(q, 'salma@sync.test')), 'login_failure=false login_failure=false login_failure=true', 'the third');
  s := t.sign_in('youssef');
  PERFORM t.must('anon', t.refresh(s.cookie));
  UPDATE core.session SET rotated_at = clock_timestamp() - interval '11 seconds' WHERE id = s.sid;
  PERFORM t.run('anon', t.refresh(s.cookie));
  RETURN NEXT is(t.must('ilyas', format(q, 'youssef@sync.test')), 'login_success=false refresh_reuse=true', 'a refresh reuse');
  INSERT INTO ops.tech_log (at, source, level, message, sqlstate, user_id, db_role)
  VALUES (now(), 'postgres', 'ERROR', 'permission denied for table entry', '42501', t.uid('omar'), 'auditor');
  RETURN NEXT is(t.must('ilyas', format(q, 'omar@sync.test')), 'permission_denied=true', 'a permission denial');
  FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar'] LOOP
    RETURN NEXT is((t.run(who, 'SELECT count(*) FROM core.v_security_log')).code, '42501', who);
  END LOOP;
END $$;

CREATE FUNCTION test."C2-14 every user reads the user directory"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  who text;
BEGIN
  FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar', 'ilyas'] LOOP
    RETURN NEXT is(t.must(who, 'SELECT count(*) FROM core.user_directory'), (SELECT count(*)::text FROM core.app_user), who);
  END LOOP;
  RETURN NEXT is((SELECT array_agg(attname::text ORDER BY attnum) FROM pg_attribute WHERE attrelid = 'core.user_directory'::regclass AND attnum > 0),
                 ARRAY['id', 'full_name', 'role', 'active'], 'four columns');
  RETURN NEXT is((t.run('salma', 'SELECT count(*) FROM core.app_user')).code, '42501', 'not the table');
END $$;

CREATE FUNCTION test."C2-15 the first sysadmin of a new installation"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  boot text := $q$SELECT core.sysadmin_bootstrap('admin@company.ma', 'Ilyas B', 'a long temporary pass')$q$;
  id   uuid;
BEGIN
  RETURN NEXT throws_ok(boot, 'PT409', 'A sysadmin already exists; add users from the Users screen', 'refused once a sysadmin exists');
  RETURN NEXT is((t.run('ilyas', boot)).code, '42501', 'no app role may call it');
  -- a new installation: no active sysadmin yet
  UPDATE core.app_user SET active = false WHERE role = 'sysadmin';
  RETURN NEXT throws_ok($q$SELECT core.sysadmin_bootstrap('admin@company.ma', 'Ilyas B', 'short')$q$, 'PT422', NULL, 'a short password');
  EXECUTE boot INTO id;
  RETURN NEXT results_eq(format($q$SELECT role::text, active, must_change_password FROM core.app_user WHERE id = %L$q$, id),
                         $q$VALUES ('sysadmin', true, true)$q$, 'an active sysadmin who must change the password');
  RETURN NEXT results_eq(format($q$SELECT a.category, a.action, u.role::text FROM core.audit_log a JOIN core.app_user u ON u.id = a.user_id
                                    WHERE a.object_id = %L$q$, id),
                         $q$VALUES ('admin', 'sysadmin_bootstrap', 'system')$q$, 'one audit row, by the system user');
  RETURN NEXT throws_ok(boot, 'PT409', 'A sysadmin already exists; add users from the Users screen', 'a second run is refused');
END $$;
