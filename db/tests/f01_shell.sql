-- The administrator's and the auditor's screens (features/shell.md).

CREATE FUNCTION test."F1-9 the users, where they are signed in, and nobody else's eyes"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  u jsonb;
  who text;
BEGIN
  PERFORM t.must('aya', 'SELECT core.whoami()');
  u := t.must('admin', 'SELECT core.users_screen()')::jsonb;
  RETURN NEXT is((SELECT count(*) FROM jsonb_array_elements(u) x), (SELECT count(*) FROM core.app_user WHERE role <> 'system'), 'every user but the system');
  RETURN NEXT is((SELECT string_agg(x ->> 'me', ',') FROM jsonb_array_elements(u) x WHERE x ->> 'id' = t.uid('admin')::text), 'true', 'which one is you');
  RETURN NEXT is((SELECT jsonb_array_length(x -> 'sessions') FROM jsonb_array_elements(u) x WHERE x ->> 'id' = t.uid('aya')::text),
                 (SELECT count(*)::int FROM core.session s WHERE s.user_id = t.uid('aya') AND core.session_active(s)), 'open sessions only');
  UPDATE core.session SET last_refresh_at = now() - interval '31 minutes' WHERE user_id = t.uid('aya');
  u := t.must('admin', 'SELECT core.users_screen()')::jsonb;
  RETURN NEXT is((SELECT concat_ws(' ', jsonb_array_length(x -> 'sessions'), x ->> 'last_sign_in' IS NOT NULL) FROM jsonb_array_elements(u) x WHERE x ->> 'id' = t.uid('aya')::text), '0 t', 'an idle one is none, and still the last sign-in');
  RETURN NEXT ok(u::text !~ '(password_hash|refresh_hash|\$2a)', 'no secret in it');
  FOREACH who IN ARRAY ARRAY['ilyas', 'omar'] LOOP
    RETURN NEXT is((t.run(who, 'SELECT core.users_screen()')).code || ' ' || (t.run(who, 'SELECT core.security_page()')).code || ' ' || (t.run(who, 'SELECT core.tech_page()')).code, '42501 42501 42501', who || ' has none of the administrator''s');
  END LOOP;
  RETURN NEXT is((t.run('aya', 'SELECT core.audit_page()')).code || ' ' || (t.run('admin', 'SELECT core.entry_place(1)')).code, '42501 42501', 'the audit log is not the accountant''s, the entries not the administrator''s');
END $$;

CREATE FUNCTION test."F1-10 the security log: its filters, its pages, an export's end"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p  jsonb;
  k  text;
  n  int := 0;
  seen text[] := '{}';
  q  constant text := 'SELECT core.security_page(%L, %L, %s)';
BEGIN
  -- a permission the database refused, and two logs of one moment
  INSERT INTO ops.tech_log (at, source, level, message, sqlstate, ip) VALUES ('2026-01-10 23:30Z', 'postgres', 'error', 'permission denied for table a%b', '42501', '10.9.9.9'), ('2026-01-10 23:30Z', 'postgres', 'error', 'permission denied for table c', '42501', '10.9.9.9');
  LOOP
    p := t.must('admin', format(q, '{}', k, 3))::jsonb;
    seen := seen || ARRAY(SELECT x ->> 'key' FROM jsonb_array_elements(p -> 'rows') x);
    k := p ->> 'next';
    n := n + 1;
    EXIT WHEN k IS NULL OR n > 200;
  END LOOP;
  RETURN NEXT is(cardinality(seen)::bigint, (SELECT count(*) FROM core.v_security_log), 'page after page, every row');
  RETURN NEXT is((SELECT count(DISTINCT s) FROM unnest(seen) s), cardinality(seen)::bigint, 'none twice, two of one moment included');
  -- 23:30 UTC is the next day in Casablanca
  RETURN NEXT is(jsonb_array_length(t.must('admin', format(q, '{"from": "2026-01-11", "to": "2026-01-11"}', NULL, 100))::jsonb -> 'rows'), 2, 'days are Casablanca''s');
  RETURN NEXT is(jsonb_array_length(t.must('admin', format(q, '{"from": "2026-01-10", "to": "2026-01-10"}', NULL, 100))::jsonb -> 'rows'), 0, 'not UTC''s');
  k := t.must('admin', format(q, '{"ip": "10.9.9.9"}', NULL, 1))::jsonb ->> 'next';
  RETURN NEXT is(t.must('admin', format(q, '{"ip": "10.9.9.9"}', k, 1))::jsonb #>> '{rows,0,detail}', 'permission denied for table a%b', 'the second of one moment starts a page');
  RETURN NEXT is((t.must('admin', format(q, '{"ip": "10.9.9.9", "suspicious": true, "event": "permission"}', NULL, 1))::jsonb #>> '{rows,0,suspicious}'), 'true', 'by address, event and flag');
  RETURN NEXT is(jsonb_array_length(t.must('admin', format(q, '{"event": "%"}', NULL, 100))::jsonb -> 'rows'), 0, 'a % is a letter');
  RETURN NEXT is(jsonb_array_length(t.must('admin', format(q, '{"until": "2026-01-10T23:30:00Z"}', NULL, 100))::jsonb -> 'rows'), 0, 'what comes at or after an export''s time is not in it');
END $$;

CREATE FUNCTION test."F1-11 the audit log by who, what and which, and where it leads"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
  d uuid := (SELECT draft_id FROM core.entry WHERE id = e);
  p jsonb;
  q constant text := 'SELECT core.audit_page(%L, NULL, 5000)';
BEGIN
  PERFORM t.must('aya', $q$SELECT core.party_create('{"kind": "customer", "name": "Souk"}')$q$);
  PERFORM t.must('aya', $q$UPDATE core.party SET city = 'Fès' WHERE name = 'Souk'$q$);
  p := t.must('omar', format(q, '{"object_type": "party", "category": "referential", "action": "party update"}'))::jsonb;
  RETURN NEXT is(concat_ws(' ', jsonb_array_length(p -> 'rows'), p #>> '{rows,0,after,city}', p #>> '{rows,0,before,city}' IS DISTINCT FROM 'Fès'), '1 Fès t', 'one edit, before and after');
  RETURN NEXT is(jsonb_array_length(t.must('omar', format(q, jsonb_build_object('id', p #>> '{rows,0,id}')))::jsonb -> 'rows'), 1, 'one row by its number');
  RETURN NEXT is(t.must('omar', format(q, jsonb_build_object('object_id', upper(d::text), 'action', 'draft_submit')))::jsonb #>> '{rows,0,object_id}', d::text, 'an id in any case, an action as written');
  RETURN NEXT is((SELECT count(*) FROM jsonb_array_elements(t.must('omar', format(q, '{}'))::jsonb -> 'rows')), (SELECT count(*) FROM core.audit_log), 'the auditor reads every row');
  p := t.must('omar', 'SELECT core.audit_page(''{}'', NULL, 2)')::jsonb;
  RETURN NEXT is(t.must('omar', format('SELECT core.audit_page(''{}'', %s, 2)', p ->> 'next'))::jsonb #>> '{rows,0,id}', (SELECT a.id::text FROM core.audit_log a ORDER BY a.id DESC OFFSET 2 LIMIT 1), 'the next page starts right after');
  RETURN NEXT is((SELECT string_agg(DISTINCT x ->> 'category', ' ') FROM jsonb_array_elements(t.must('admin', format(q, '{}'))::jsonb -> 'rows') x WHERE x ->> 'category' NOT IN ('security', 'admin')), NULL, 'the administrator those of security and admin');
  RETURN NEXT is(t.must('omar', format('SELECT core.entry_place(%s)', e))::jsonb ->> 'row', 'e' || e, 'an entry');
  RETURN NEXT is(t.must('omar', format('SELECT core.entry_place(NULL, %s)', (SELECT id FROM core.entry_seal WHERE entry_id = e)))::jsonb ->> 'row', 'e' || e, 'a seal: its entry');
  RETURN NEXT is(t.must('omar', format('SELECT core.entry_place(NULL, NULL, %L)', d))::jsonb ->> 'row', 'e' || e, 'a draft stamped: its entry');
  RETURN NEXT is(t.must('omar', 'SELECT core.entry_place(NULL, 999999)'), NULL, 'nothing: nowhere');
END $$;

CREATE FUNCTION test."F1-12 the technical logs, and the last run of each job"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p jsonb;
BEGIN
  INSERT INTO ops.tech_log (at, source, level, message, http_path) SELECT now() - n * interval '1 minute', CASE n % 2 WHEN 0 THEN 'caddy' ELSE 'postgres' END, 'info', 'line ' || n, '/api/x' FROM generate_series(1, 5) n;
  INSERT INTO ops.job_run (job, status, finished_at) VALUES ('backup', 'ok', now()), ('backup', 'failed', now());
  p := t.must('admin', $q$SELECT core.tech_page('{"source": "postgres"}', NULL, 2)$q$)::jsonb;
  RETURN NEXT is((SELECT string_agg(x ->> 'message', ', ' ORDER BY o) FROM jsonb_array_elements(p -> 'rows') WITH ORDINALITY y(x, o)), 'line 1, line 3', 'newest first, one source');
  RETURN NEXT is(t.must('admin', format($q$SELECT core.tech_page('{"source": "postgres"}', %L, 2)$q$, p ->> 'next'))::jsonb #>> '{rows,0,message}', 'line 5', 'the next page');
  RETURN NEXT is((SELECT count(*) FROM jsonb_array_elements(t.must('admin', $q$SELECT core.tech_page('{"text": "/API"}')$q$)::jsonb -> 'rows')), 5::bigint, 'a path is text too');
  RETURN NEXT is((SELECT x ->> 'status' || ' ' || (x ->> 'last_ok_at' IS NOT NULL) FROM jsonb_array_elements(p -> 'jobs') x WHERE x ->> 'job' = 'backup'), 'failed true', 'the last run, and the last that worked');
END $$;

CREATE FUNCTION test."F1-16 the settings, and who changed them, for those who open them"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  q constant text := 'SELECT core.setting_changes(%L::text[], %L)';
BEGIN
  PERFORM t.must('ilyas', $q$SELECT core.company_update('{"name": "Atlas Conseil"}')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.company_update('{"city": "Rabat"}')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.journal_create('BQX', 'Second bank', 'bank', '5141')$q$);
  s := t.must('ilyas', 'SELECT core.settings()')::jsonb;
  RETURN NEXT is(concat_ws(' ', s #>> '{company,name}', s #>> '{company,city}', jsonb_array_length(s -> 'years')), 'Atlas Conseil Rabat 1', 'the company and its year');
  RETURN NEXT is((SELECT concat_ws(' ', c #>> '{rates,0,rate}', jsonb_array_length(c -> 'rates')) FROM jsonb_array_elements(s -> 'codes') c WHERE c ->> 'code' = 'T10'), '10 1', 'a rate in percent');
  RETURN NEXT is((SELECT jsonb_array_length(x -> 'lines') FROM jsonb_array_elements(s -> 'templates') x WHERE x ->> 'code' = 'PUR_EXP'), 3, 'a template and its lines');
  s := t.must('ilyas', format(q, '{company}', NULL))::jsonb;
  RETURN NEXT is(concat_ws(' ', s #>> '{0,after,city}', s #>> '{0,user}' IS NOT NULL, s #>> '{1,after,name}'), 'Rabat t Atlas Conseil', 'the last change first, with its maker');
  RETURN NEXT is(jsonb_array_length(t.must('ilyas', format(q, '{journal,company}', 'BQX'))::jsonb), 1, 'of one thing alone');
  RETURN NEXT is(concat_ws(' ', (t.run('aya', format(q, '{party,company}', NULL))).code, (t.run('ilyas', format(q, '{app_user}', NULL))).code, (t.run('omar', format(q, '{party}', NULL))).code, (t.run('aya', format(q, '{party,account}', NULL))).code),
                 'SYNC-PERM-01 SYNC-PERM-01 42501', 'nobody beyond the settings of their role');
  RETURN NEXT is(concat_ws(' ', (t.run('aya', 'SELECT core.settings()')).code, (t.run('aya', 'SELECT bank.settings()')).code, (t.run('omar', 'SELECT tva.settings()')).code, (t.run('admin', 'SELECT close.settings()')).code), '42501 42501 42501 42501', 'the Finance manager''s alone');
  RETURN NEXT is(concat_ws(' ', jsonb_array_length(t.must('ilyas', 'SELECT tva.settings()')::jsonb -> 'limits'), jsonb_array_length(t.must('ilyas', 'SELECT close.settings()')::jsonb), jsonb_array_length(t.must('ilyas', 'SELECT bank.settings()')::jsonb -> 'journals')), '1 5 2', 'each plugin gives its own');
END $$;

CREATE FUNCTION test."F1-17 what Settings draws: the months, what each journal holds, what a party owes"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  p uuid;
BEGIN
  PERFORM t.posted('2025-05-10');
  PERFORM t.posted('2025-06-10');
  s := t.must('ilyas', 'SELECT core.settings_use()')::jsonb;
  RETURN NEXT is(concat_ws(' ', jsonb_array_length(s -> 'months'), s #>> '{months,0,starts_on}', s #>> '{months,0,status}'), '12 2025-01-01 open', 'the months of the year, in order');
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', j ->> 'entries', j ->> 'last_on'), ', ') FROM jsonb_array_elements(s -> 'journals') j WHERE j ->> 'last_ref' LIKE '%-0002'), '2 2025-06-10', 'a journal, its entries and its last one');
  RETURN NEXT is((SELECT count(*) FROM jsonb_array_elements(s -> 'journals') j WHERE j ->> 'code' = 'AN'), 0::bigint, 'one that holds nothing is not listed');
  PERFORM t.purchased();
  RETURN NEXT is(t.must('aya', format('SELECT core.party_sides(%L)', t.party('Atlas')))::jsonb, '{"they_owe": "0.00", "you_owe": "120.00"}'::jsonb, 'a supplier not paid yet: you owe them');
  p := t.must('aya', $q$SELECT core.party_create('{"kind": "customer", "name": "Nobody yet"}')$q$)::uuid;
  RETURN NEXT is(t.must('aya', format('SELECT core.party_sides(%L)', p))::jsonb, '{"they_owe": "0.00", "you_owe": "0.00"}'::jsonb, 'a new party: nothing on either side, as text');
  RETURN NEXT is(concat_ws(' ', (t.run('aya', 'SELECT core.settings_use()')).code, (t.run('omar', 'SELECT core.settings_use()')).code, (t.run('admin', format('SELECT core.party_sides(%L)', p))).code), '42501 42501 42501', 'for those who open these settings alone');
END $$;
