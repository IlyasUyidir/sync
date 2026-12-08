-- Runs the statement; the rows it added must be exactly one, as described.
CREATE FUNCTION t.one_row(who text, statement text, category text, action text,
                          before jsonb DEFAULT NULL, after jsonb DEFAULT NULL) RETURNS text
  LANGUAGE plpgsql AS $$
DECLARE
  last bigint := (SELECT max(id) FROM core.audit_log);
  r    core.audit_log;
  n    int;
BEGIN
  PERFORM t.must(who, statement);
  SELECT count(*) INTO n FROM core.audit_log WHERE id > last;
  SELECT * INTO r FROM core.audit_log WHERE id > last ORDER BY id LIMIT 1;
  RETURN is(concat_ws(' ', n, r.category, r.action, r.user_email,
                      CASE WHEN one_row.before IS NULL OR r.before @> one_row.before THEN 'before' ELSE r.before::text END,
                      CASE WHEN one_row.after IS NULL OR r.after @> one_row.after THEN 'after' ELSE r.after::text END),
            concat_ws(' ', 1, one_row.category, one_row.action, who || '@sync.test', 'before', 'after'), one_row.action);
END $$;

CREATE FUNCTION test."C11-1 each action writes exactly one row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d  uuid;
  e  bigint;
  x  text;
  s  t.signed_in;
BEGIN
  -- users and sessions
  RETURN NEXT t.one_row('ilyas', $q$SELECT core.user_create('x@sync.test', 'X', 'auditor', 'temporary password')$q$, 'admin', 'user_create', NULL, '{"role": "auditor"}');
  x := t.uid('x');
  RETURN NEXT t.one_row('ilyas', format('SELECT core.user_set_role(%L, ''accountant'', ''r'')', x), 'admin', 'user_set_role', '{"role": "auditor"}', '{"role": "accountant"}');
  RETURN NEXT t.one_row('ilyas', format('SELECT core.user_reset_password(%L, ''another password'')', x), 'admin', 'user_reset_password', NULL, '{"must_change_password": true}');
  s := t.sign_in('x', 'another password');
  RETURN NEXT t.one_row('ilyas', format('SELECT core.session_revoke(%L)', s.sid), 'security', 'session_revoke', NULL, '{"revoked_reason": "admin"}');
  s := t.sign_in('x', 'another password');
  RETURN NEXT t.one_row('ilyas', format('SELECT core.user_set_active(%L, false, ''r'')', x), 'admin', 'user_set_active', '{"active": true}', '{"active": false, "sessions_revoked": 1}');
  RETURN NEXT t.one_row('ilyas', format('SELECT core.user_set_active(%L, true, NULL)', x), 'admin', 'user_set_active', '{"active": false}', '{"active": true}');

  -- referentials (rules: C6-5)
  RETURN NEXT t.one_row('salma', $q$INSERT INTO core.account (number, label) VALUES ('61251', 'Paper')$q$, 'referential', 'account_insert', NULL, '{"number": "61251", "parent": "6125"}');
  RETURN NEXT t.one_row('salma', $q$UPDATE core.account SET label = 'Offices' WHERE number = '61251'$q$, 'referential', 'account_update', '{"label": "Paper"}', '{"label": "Offices"}');
  RETURN NEXT t.one_row('salma', $q$INSERT INTO core.party (kind, name, is_professional) VALUES ('customer', 'P', false)$q$, 'referential', 'party_insert', NULL, '{"name": "P"}');
  RETURN NEXT t.one_row('salma', $q$UPDATE core.party SET city = 'Fès' WHERE name = 'P'$q$, 'referential', 'party_update', '{"city": null}', '{"city": "Fès"}');
  RETURN NEXT t.one_row('kenza', $q$SELECT core.journal_create('ZZ', 'Z', 'general')$q$, 'referential', 'journal_insert', NULL, '{"code": "ZZ"}');
  RETURN NEXT t.one_row('kenza', $q$SELECT core.journal_update('ZZ', NULL, false)$q$, 'referential', 'journal_update', '{"active": true}', '{"active": false}');
  RETURN NEXT t.one_row('kenza', $q$SELECT core.company_update('{"city": "Agadir"}')$q$, 'referential', 'company_update', NULL, '{"city": "Agadir"}');

  -- drafts
  RETURN NEXT t.one_row('salma', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-01-10', 'By hand', 'H')$q$, 'draft', 'draft_entry_insert', NULL, '{"label": "By hand"}');
  RETURN NEXT t.one_row('salma', $q$UPDATE core.draft_entry SET label = 'Edited' WHERE label = 'By hand'$q$, 'draft', 'draft_entry_update', '{"label": "By hand"}', '{"label": "Edited"}');
  SELECT id INTO d FROM core.draft_entry WHERE label = 'Edited';
  RETURN NEXT t.one_row('salma', format('SELECT core.draft_discard(%L)', d), 'draft', 'draft_discard', '{"status": "draft"}', '{"status": "discarded"}');
  RETURN NEXT t.one_row('salma', format('SELECT core.draft_from_template(''PUR_EXP'', %L)', t.purchase(jsonb_build_array(t.item(100)))), 'draft', 'draft_create', NULL, '{"piece_ref": "F-1"}');
  d := t.draft('2025-01-10');
  RETURN NEXT t.one_row('salma', format('SELECT core.draft_submit(%L)', d), 'draft', 'draft_submit', '{"status": "draft"}', '{"status": "submitted"}');
  RETURN NEXT t.one_row('salma', format('SELECT core.draft_withdraw(%L)', d), 'draft', 'draft_withdraw', '{"status": "submitted"}', '{"status": "draft"}');
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT t.one_row('kenza', format('SELECT core.draft_reject(id, version, ''Wrong account used'') FROM core.draft_entry WHERE id = %L', d), 'draft', 'draft_reject', '{"status": "submitted"}', '{"status": "rejected"}');
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));

  -- ledger, periods, exports
  RETURN NEXT t.one_row('kenza', t.approve(d), 'ledger', 'entry_validate', NULL, jsonb_build_object('draft_id', d, 'lines', '[{"account_no": "6131", "debit": 1000}]'::jsonb));
  SELECT posted_entry_id INTO e FROM core.draft_entry WHERE id = d;
  RETURN NEXT t.one_row('salma', format('SELECT core.entry_reverse(%s)', e), 'ledger', 'entry_reverse');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE action LIKE 'fiscal_year%' OR action = 'period_insert'), 1::bigint, 'fiscal year open, with its 12 periods');
  RETURN NEXT t.one_row('kenza', t.close('2025-01-31'), 'period', 'period_close', '{"status": "open"}', '{"status": "closed"}');
  RETURN NEXT t.one_row('kenza', format('SELECT core.period_reopen(%s, ''r'')', t.month('2025-01-31')), 'period', 'period_reopen', '{"status": "closed"}', '{"status": "open"}');
  INSERT INTO core.export_role VALUES ('trial_balance', 'auditor') ON CONFLICT DO NOTHING;
  RETURN NEXT t.one_row('omar', $q$SELECT core.export_log('trial_balance', '{"date_from": "2025-01-01", "date_to": "2025-06-30"}')$q$, 'export', 'export_log');

  -- own password, then sign-out
  s := t.sign_in('salma');
  e := (SELECT max(id) FROM core.audit_log);
  PERFORM t.request(s.token, '/rpc/change_password', $q$SELECT core.change_password('right password', 'a better password')$q$);
  PERFORM t.request(s.token, '/rpc/logout', 'SELECT core.logout()');
  RETURN NEXT results_eq(format('SELECT category, action, user_id FROM core.audit_log WHERE id > %s ORDER BY id', e),
    format('VALUES (''security'', ''password_change'', %1$L::uuid), (''security'', ''logout'', %1$L)', t.uid('salma')), 'password change and logout');
END $$;

CREATE FUNCTION test."C11-2 nobody changes or deletes an audit row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  who text;
  cmd text;
BEGIN
  FOREACH cmd IN ARRAY ARRAY['UPDATE core.audit_log SET reason = ''x''', 'DELETE FROM core.audit_log', 'TRUNCATE core.audit_log'] LOOP
    FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar', 'ilyas', 'anon', 'sync_engine', 'sync_ops', 'sync_backup', 'sync_inv'] LOOP
      RETURN NEXT is((t.run(who, cmd)).code, '42501', who || ': ' || cmd);
    END LOOP;
    RETURN NEXT is((t.run('postgres', cmd)).code, 'SYNC-ECR-00', 'even the superuser: ' || cmd);
  END LOOP;
  FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar', 'ilyas', 'anon', 'sync_ops', 'sync_inv'] LOOP
    RETURN NEXT is((t.run(who, 'INSERT INTO core.audit_log DEFAULT VALUES')).code, '42501', who || ': INSERT');
  END LOOP;
END $$;

CREATE FUNCTION test."C11-3 each role sees its part of the audit trail"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q text := 'SELECT count(*) || '' '' || string_agg(DISTINCT category, '','' ORDER BY category) FROM core.audit_log';
BEGIN
  PERFORM t.sign_in('salma');
  PERFORM t.posted('2025-06-10');
  RETURN NEXT is(t.must('omar', q), (SELECT count(*) || ' ' || string_agg(DISTINCT category, ',' ORDER BY category) FROM core.audit_log), 'the auditor: all');
  RETURN NEXT is(t.must('ilyas', q), (SELECT count(*) || ' admin,security' FROM core.audit_log WHERE category IN ('security', 'admin')), 'the sysadmin: security and admin');
  RETURN NEXT is((t.run('salma', q)).code, '42501', 'the accountant: none');
  RETURN NEXT is((t.run('kenza', q)).code, '42501', 'the finance manager: none');
END $$;

CREATE FUNCTION test."C11-4 a refused sensitive call leaves one refusal row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d      uuid := t.draft('2025-01-10');
  e      bigint := t.posted('2025-06-10');
  last   bigint;
  before text;
  c      record;
  r      t.result;
BEGIN
  PERFORM t.reversed(e);
  PERFORM t.run('ilyas', 'SELECT 1');
  PERFORM t.run('omar', 'SELECT 1');
  FOR c IN SELECT * FROM (VALUES
      ('kenza', 'draft_approve',       format('SELECT core.draft_approve(%L, 1)', d), 'SYNC-ECR-10'),
      ('kenza', 'draft_reject',        format('SELECT core.draft_reject(%L, 1, ''Not submitted'')', d), 'SYNC-ECR-10'),
      ('salma', 'entry_reverse',       format('SELECT core.entry_reverse(%s)', e), 'SYNC-ECR-11'),
      ('kenza', 'period_close',        t.close('2025-01-31'), 'SYNC-PER-01'),
      ('kenza', 'period_reopen',       format('SELECT core.period_reopen(%s, '''')', t.month('2025-01-31')), 'SYNC-PER-04'),
      ('kenza', 'tva_rate_add',        $q$SELECT core.tva_rate_add('EXO', 0.1, '2025-01-01', 'x')$q$, 'SYNC-RULE-06'),
      ('kenza', 'template_publish',    t.publish('TPL', jsonb_build_array(t.line('D', '6131', 'amount'))), 'SYNC-RULE-04'),
      ('ilyas', 'user_create',         $q$SELECT core.user_create('SALMA@sync.test', 'S', 'auditor', 'temporary password')$q$, 'SYNC-REF-02'),
      ('ilyas', 'user_set_role',       format('SELECT core.user_set_role(%L, ''auditor'', ''x'')', t.uid('ilyas')), 'SYNC-USR-01'),
      ('ilyas', 'user_set_active',     format('SELECT core.user_set_active(%L, false, ''x'')', t.uid('ilyas')), 'SYNC-USR-01'),
      ('ilyas', 'user_reset_password', format('SELECT core.user_reset_password(%L, ''short'')', t.uid('salma')), 'SYNC-AUTH-06')
    ) v(who, fn, statement, code) LOOP
    SELECT max(id) INTO last FROM core.audit_log;
    before := regexp_replace(t.counts(), 'audit_log=\d+', '');
    r := t.run(c.who, c.statement);
    RETURN NEXT is(r.code, c.code, c.fn || ': refused');
    RETURN NEXT is(regexp_replace(t.counts(), 'audit_log=\d+', ''), before, c.fn || ': no other row');
    RETURN NEXT results_eq(format('SELECT category, action, reason FROM core.audit_log WHERE id > %s', last),
                           format('VALUES (''refusal'', %L, %L)', c.fn, r.code || ' ' || r.message), c.fn || ': one refusal row');
  END LOOP;
END $$;

CREATE FUNCTION test."C11-6 hashes are removed at any depth"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  id bigint;
BEGIN
  id := core.audit('admin', 'test', NULL, NULL, '{"a_hash": 1, "keep": 1}',
                   '{"keep": {"b_hash": 1, "in": [{"c_hash": {"x": 1}, "keep": 2}, [{"d_hash": 1}]]}}', NULL);
  RETURN NEXT results_eq(format('SELECT before, after FROM core.audit_log WHERE id = %s', id),
    $q$VALUES ('{"keep": 1}'::jsonb, '{"keep": {"in": [{"keep": 2}, [{}]]}}'::jsonb)$q$, 'only the other keys stay');
END $$;

CREATE FUNCTION test."C11-7 a plugin role can record a refusal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  last bigint := (SELECT max(id) FROM core.audit_log);
  r    t.result := t.run('salma', $q$SELECT core.refusal('match', 'invoice', '7', 'PT409', 'Already matched', 'SYNC-INV-10')$q$, 'sync_inv');
BEGIN
  RETURN NEXT is((r.code, r.message)::text, '(SYNC-INV-10,"Already matched")', 'the error body');
  RETURN NEXT is(current_setting('response.status'), '409', 'the HTTP status');
  RETURN NEXT results_eq(format('SELECT category, action, object_id, user_id FROM core.audit_log WHERE id > %s', last),
                         format('VALUES (''refusal'', ''match'', ''7'', %L::uuid)', t.uid('salma')), 'one row');
END $$;
