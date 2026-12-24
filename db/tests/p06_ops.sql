CREATE FUNCTION test."P6-4 the purge removes old logs, never audit rows"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  -- A user with no session of its own in this test.
  u      uuid := t.uid('youssef');
  audits bigint;
  r      jsonb;
BEGIN
  PERFORM t.posted('2025-06-10');
  INSERT INTO ops.tech_log (at, source, level, message)
  VALUES (now() - interval '91 days', 'caddy', 'info', 'old'), (now() - interval '89 days', 'caddy', 'info', 'kept');
  INSERT INTO core.session (user_id, refresh_hash, expires_at, must_change_password, revoked_at, revoked_reason, created_at, last_refresh_at) VALUES
    (u, sha256('a'), now() - interval '100 days', false, now() - interval '91 days', 'logout', now() - interval '101 days', now() - interval '101 days'),
    (u, sha256('b'), now() - interval '91 days', false, NULL, NULL, now() - interval '92 days', now() - interval '92 days'),
    (u, sha256('c'), now() - interval '80 days', false, now() - interval '89 days', 'logout', now() - interval '90 days', now() - interval '90 days'),
    (u, sha256('d'), now() + interval '8 hours', false, NULL, NULL, now(), now());
  INSERT INTO core.login_guard (email_lower, ip, failures, window_start, locked_until) VALUES
    ('a@sync.test', '10.0.0.1', 3, now() - interval '2 days', NULL),
    ('b@sync.test', '10.0.0.1', 5, now() - interval '2 days', now() - interval '20 hours'),
    ('c@sync.test', '10.0.0.1', 1, now() - interval '1 hour', NULL);
  INSERT INTO ops.job_run (job, started_at, finished_at, status) VALUES
    ('log_ingest', now() - interval '8 days', now() - interval '8 days', 'ok'), ('log_ingest', now() - interval '6 days', now() - interval '6 days', 'ok'),
    ('backup', now() - interval '400 days', now() - interval '400 days', 'ok');
  audits := (SELECT count(*) FROM core.audit_log);
  r := t.must('sync_ops', 'SELECT ops.purge()');
  RETURN NEXT is(r, '{"tech_log": 1, "sessions": 2, "login_guard": 1, "log_ingest": 1}'::jsonb, 'counts');
  RETURN NEXT is((SELECT string_agg(job, ',' ORDER BY job) FROM ops.job_run), 'backup,log_ingest', 'a week of log ingests, every other run');
  RETURN NEXT is((SELECT string_agg(message, ',') FROM ops.tech_log), 'kept', 'the newer log stays');
  RETURN NEXT is((SELECT string_agg(encode(refresh_hash, 'hex'), ',' ORDER BY created_at) FROM core.session WHERE user_id = u),
                 encode(sha256('c'), 'hex') || ',' || encode(sha256('d'), 'hex'), 'sessions ended within 90 days stay');
  RETURN NEXT is((SELECT string_agg(email_lower, ',' ORDER BY email_lower) FROM core.login_guard), 'b@sync.test,c@sync.test', 'guards in use stay');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log), audits, 'no audit row');
  RETURN NEXT is((t.run('sync_engine', 'DELETE FROM core.session')).code, NULL, 'the engine itself');
  RETURN NEXT is((SELECT count(*) FROM core.session WHERE user_id = u AND revoked_at IS NULL AND expires_at > now()), 1::bigint, 'can delete no live session');
END $$;

CREATE FUNCTION test."P6-5 only the jobs write technical logs"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  x   record;
  who text;
BEGIN
  INSERT INTO ops.job_run (job) VALUES ('backup');
  INSERT INTO ops.tech_log (at, source, level, message) VALUES (now(), 'jobs', 'info', 'x');
  FOR x IN SELECT * FROM (VALUES
      ($q$INSERT INTO ops.tech_log (at, source, level, message) VALUES (now(), 'jobs', 'info', 'y')$q$, NULL),
      ($q$INSERT INTO ops.log_cursor VALUES ('/var/log/sync/a.json', 1, 0)$q$, NULL),
      ($q$UPDATE ops.log_cursor SET "offset" = 10$q$, NULL),
      ($q$INSERT INTO ops.job_run (job) VALUES ('purge')$q$, NULL),
      ($q$UPDATE ops.job_run SET status = 'ok', finished_at = now(), detail = '{"n": 1}' WHERE job = 'backup'$q$, NULL),
      ($q$UPDATE ops.job_run SET job = 'purge'$q$, '42501'),
      ($q$UPDATE ops.tech_log SET message = 'z'$q$, '42501'),
      ($q$DELETE FROM ops.tech_log$q$, '42501'),
      ($q$DELETE FROM ops.job_run$q$, '42501'),
      ($q$SELECT count(*) FROM core.entry$q$, '42501')) v(s, code) LOOP
    RETURN NEXT is((t.run('sync_ops', x.s)).code, x.code, 'sync_ops: ' || left(x.s, 50));
  END LOOP;
  RETURN NEXT is(t.must('admin', 'SELECT count(*) FROM ops.v_tech_log'), '2', 'the sysadmin reads the logs');
  RETURN NEXT is(t.must('admin', 'SELECT count(*) FROM ops.v_job_last'), '2', 'and the jobs');
  FOREACH who IN ARRAY ARRAY['admin', 'aya', 'ilyas', 'omar', 'anon'] LOOP
    RETURN NEXT is((t.run(who, 'SELECT count(*) FROM ops.tech_log')).code, '42501', who || ': the table');
    RETURN NEXT is((t.run(who, $q$INSERT INTO ops.tech_log (at, source, level, message) VALUES (now(), 'jobs', 'info', 'w')$q$)).code, '42501', who || ': a write');
  END LOOP;
  FOREACH who IN ARRAY ARRAY['aya', 'ilyas', 'omar'] LOOP
    RETURN NEXT is((t.run(who, 'SELECT count(*) FROM ops.v_job_last')).code, '42501', who || ': the views');
  END LOOP;
END $$;
