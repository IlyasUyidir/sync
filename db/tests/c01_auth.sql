CREATE FUNCTION test."C1-1 a sign-in gives a short token and a safe cookie"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in := t.sign_in('salma');
  c jsonb := t.claims(s.token);
BEGIN
  RETURN NEXT is(c ->> 'role', 'accountant', 'role');
  RETURN NEXT is((c ->> 'sub')::uuid, t.uid('salma'), 'user');
  RETURN NEXT ok((c ->> 'exp')::numeric BETWEEN extract(epoch FROM now()) AND extract(epoch FROM clock_timestamp()) + 600, 'at most 10 minutes');
  RETURN NEXT is((t.whoami(s.token)).value::json ->> 'role', 'accountant', 'the token works');
  PERFORM t.must('anon', t.login('salma', 'right password'));
  RETURN NEXT matches(t.set_cookie(), '^__Host-sync_rt=[A-Za-z0-9_-]{43}; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=36000$', 'cookie');
END $$;

CREATE FUNCTION test."C1-2 five wrong passwords lock the right one out"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  last bigint;
  codes text[] := '{}';
BEGIN
  PERFORM t.password('salma', 'right password');
  SELECT max(id) INTO last FROM core.audit_log;
  FOR i IN 1..5 LOOP
    codes := codes || (t.run('anon', t.login('salma', 'wrong password'))).code;
  END LOOP;
  RETURN NEXT is(codes, ARRAY['SYNC-AUTH-01', 'SYNC-AUTH-01', 'SYNC-AUTH-01', 'SYNC-AUTH-01', 'SYNC-AUTH-02'], 'the fifth locks');
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password'))).code, 'SYNC-AUTH-02', 'the right one is refused');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE id > last AND category = 'security' AND user_id = t.uid('salma')), 6::bigint, '6 security rows');
END $$;

CREATE FUNCTION test."C1-3 a deactivated user is out at the next request"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in := t.sign_in('salma');
BEGIN
  RETURN NEXT is((t.whoami(s.token)).code, NULL, 'before');
  PERFORM t.must('ilyas', format('SELECT core.user_set_active(%L, false, ''Left'')', t.uid('salma')));
  RETURN NEXT is((t.whoami(s.token)).code, 'SYNC-AUTH-03', 'after');
  RETURN NEXT is((t.run('anon', t.refresh(s.cookie))).code, 'SYNC-AUTH-04', 'no refresh either');
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password'))).code, 'SYNC-AUTH-01', 'nor a new sign-in');
END $$;

CREATE FUNCTION test."C1-4 no plain password or refresh token is stored"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s     t.signed_in := t.sign_in('salma', 'first-password-1');
  old   text := s.cookie;
  token text;
  x     text;
BEGIN
  PERFORM t.request(s.token, '/rpc/change_password', $q$SELECT core.change_password('first-password-1', 'second-password-2')$q$);
  PERFORM t.must('ilyas', $q$SELECT core.user_create('new@sync.test', 'New', 'auditor', 'third-password-3')$q$);
  PERFORM t.must('ilyas', format('SELECT core.user_reset_password(%L, ''fourth-password-4'')', t.uid('youssef')));
  PERFORM t.run('anon', t.login('salma', 'fifth-password-5'));
  PERFORM t.must('anon', t.refresh(old));
  token := t.cookie();
  RETURN NEXT isnt(token, old, 'the token was rotated');
  RETURN NEXT is(t.tables_with('second-password'), '{}', 'a chosen password');
  RETURN NEXT is(t.tables_with(t.uid('salma')::text) @> ARRAY['app_user', 'audit_log'], true, 'the search does find things');
  FOREACH x IN ARRAY ARRAY['first-password', 'third-password', 'fourth-password', 'fifth-password', old, token] LOOP
    RETURN NEXT is(t.tables_with(x), '{}', left(x, 14));
  END LOOP;
  FOREACH x IN ARRAY ARRAY[old, token] LOOP
    RETURN NEXT is(t.tables_with(encode(decode(translate(x, '-_', '+/') || '=', 'base64'), 'hex')), '{}', 'a token as raw bytes');
  END LOOP;
  RETURN NEXT ok((SELECT password_hash LIKE '$2a$12$%' FROM core.app_user WHERE id = t.uid('salma')), 'bcrypt, cost 12');
END $$;

CREATE FUNCTION test."C1-5 without a token only three functions answer"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p text;
BEGIN
  FOREACH p IN ARRAY ARRAY['/rpc/login', '/rpc/refresh', '/rpc/logout'] LOOP
    RETURN NEXT is((t.request(NULL, p, 'SELECT 1')).code, NULL, p);
  END LOOP;
  FOREACH p IN ARRAY ARRAY['/', '/entry', '/rpc/whoami', '/rpc/login/', '/rpc/change_password'] LOOP
    RETURN NEXT is((t.request(NULL, p, 'SELECT 1')).code, 'SYNC-AUTH-03', p);
  END LOOP;
  RETURN NEXT results_eq(
    $q$SELECT p.proname::text COLLATE "default" FROM pg_proc p WHERE p.pronamespace = 'core'::regnamespace AND has_function_privilege('anon', p.oid, 'EXECUTE') ORDER BY 1$q$,
    $q$VALUES ('check_request'), ('login'), ('logout'), ('refresh')$q$, 'and anon can execute nothing else');
END $$;

CREATE FUNCTION test."C1-6 an old refresh token has a 10 second grace"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s    t.signed_in := t.sign_in('salma');
  hash bytea;
  r    t.result;
BEGIN
  PERFORM t.must('anon', t.refresh(s.cookie));
  SELECT refresh_hash INTO hash FROM core.session WHERE id = s.sid;
  r := t.run('anon', t.refresh(s.cookie));
  RETURN NEXT is((t.claims(r.value::json ->> 'access_token') ->> 'sid')::uuid, s.sid, 'within 10 seconds: a token for the same session');
  RETURN NEXT is(t.set_cookie(), NULL, 'no cookie');
  RETURN NEXT is((SELECT refresh_hash FROM core.session WHERE id = s.sid), hash, 'no rotation');
  UPDATE core.session SET rotated_at = clock_timestamp() - interval '11 seconds' WHERE id = s.sid;
  RETURN NEXT is((t.run('anon', t.refresh(s.cookie))).code, 'SYNC-AUTH-04', 'after: refused');
  RETURN NEXT is((SELECT revoked_reason FROM core.session WHERE id = s.sid), 'refresh_reuse', 'the session is revoked');
  PERFORM t.run('anon', t.refresh(s.cookie));
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE action = 'refresh_reuse' AND object_id = s.sid::text), 1::bigint, 'one audit row, even after a third try');
  RETURN NEXT is((t.whoami(s.token)).code, 'SYNC-AUTH-03', 'its access token is dead');
END $$;

CREATE FUNCTION test."C1-7 idle and old sessions do not refresh"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  idle t.signed_in := t.sign_in('salma');
  old  t.signed_in := t.sign_in('kenza');
  live t.signed_in := t.sign_in('omar');
BEGIN
  RETURN NEXT is((SELECT expires_at - created_at FROM core.session WHERE id = old.sid), interval '10 hours', 'a session lives 10 hours');
  UPDATE core.session SET last_refresh_at = now() - interval '30 minutes' WHERE id = idle.sid;
  UPDATE core.session SET expires_at = now() WHERE id = old.sid;
  UPDATE core.session SET last_refresh_at = now() - interval '29 minutes' WHERE id = live.sid;
  RETURN NEXT is((t.run('anon', t.refresh(idle.cookie))).code, 'SYNC-AUTH-04', 'idle for 30 minutes');
  RETURN NEXT is((t.run('anon', t.refresh(old.cookie))).code, 'SYNC-AUTH-04', 'expired');
  RETURN NEXT is((t.run('anon', t.refresh(live.cookie))).code, NULL, 'idle for 29 minutes');
END $$;

CREATE FUNCTION test."C1-8 a password has 12 to 72 bytes"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s  t.signed_in := t.sign_in('salma');
  p  record;
BEGIN
  FOR p IN SELECT * FROM (VALUES (repeat('a', 80), 'SYNC-AUTH-06'), (repeat('a', 73), 'SYNC-AUTH-06'), (repeat('é', 37), 'SYNC-AUTH-06'),
                                 (repeat('a', 11), 'SYNC-AUTH-06'), ('Salma@Sync.Test', 'SYNC-AUTH-06'), ('right password', 'SYNC-AUTH-06'),
                                 (repeat('é', 36), NULL)) v(pw, code) LOOP
    RETURN NEXT is((t.request(s.token, '/rpc/change_password', format('SELECT core.change_password(''right password'', %L)', p.pw))).code,
                   p.code, format('%s bytes: %s', octet_length(p.pw), left(p.pw, 16)));
  END LOOP;
  RETURN NEXT is((t.run('ilyas', format('SELECT core.user_create(''x@sync.test'', ''X'', ''auditor'', %L)', repeat('a', 80)))).code, 'SYNC-AUTH-06', 'a new user');
  RETURN NEXT is((t.run('ilyas', format('SELECT core.user_reset_password(%L, %L)', t.uid('omar'), repeat('a', 80)))).code, 'SYNC-AUTH-06', 'a reset');
END $$;

CREATE FUNCTION test."C1-9 a temporary password must be changed first"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in;
BEGIN
  PERFORM t.must('ilyas', format('SELECT core.user_reset_password(%L, ''temporary password'')', t.uid('salma')));
  s := t.sign_in('salma', 'temporary password');
  RETURN NEXT is((t.whoami(s.token)).code, 'SYNC-AUTH-05', 'whoami');
  RETURN NEXT is((t.request(s.token, '/entry', 'SELECT count(*) FROM core.entry')).code, 'SYNC-AUTH-05', 'a table');
  RETURN NEXT is((t.request(s.token, '/rpc/logout', 'SELECT 1')).code, NULL, 'logout is open');
  RETURN NEXT is((t.request(s.token, '/rpc/change_password', $q$SELECT core.change_password('temporary password', 'my own password')$q$)).code, NULL, 'change_password is open');
  RETURN NEXT is((t.whoami(s.token)).code, NULL, 'then everything is');
END $$;

CREATE FUNCTION test."C1-10 after logout the access token is dead"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in := t.sign_in('salma');
BEGIN
  RETURN NEXT is((t.request(s.token, '/rpc/logout', 'SELECT core.logout()')).code, NULL, 'logout');
  RETURN NEXT is((t.whoami(s.token)).code, 'SYNC-AUTH-03', 'the access token');
  RETURN NEXT is((t.run('anon', t.refresh(s.cookie))).code, 'SYNC-AUTH-04', 'the cookie');
END $$;

-- RFC 7515, appendix A.1. That PostgREST accepts the token is seen by every signed-in end-to-end test.
CREATE FUNCTION test."C1-11 tokens are signed as RFC 7515 says"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  key text := 'AyM1SysPpbyDfgZld3umj1qzKObwVMkoqQ-EstJQLr_T-1qS0gZH75aKtMN3Yj0iPS4hcgUuTwjAzZr1Z9CAow';
  tok text := (t.sign_in('salma')).token;
BEGIN
  RETURN NEXT is(core.jwt_hs256(
    'eyJ0eXAiOiJKV1QiLA0KICJhbGciOiJIUzI1NiJ9.eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ',
    decode(translate(key, '-_', '+/') || '==', 'base64')), 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk', 'the vector');
  RETURN NEXT is(split_part(tok, '.', 3),
    core.jwt_hs256(split_part(tok, '.', 1) || '.' || split_part(tok, '.', 2), (SELECT secret FROM core.jwt_key)), 'a real token, with the stored key');
END $$;

CREATE FUNCTION test."C1-12 no app role can read the signing key"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  who text;
  key text := (SELECT convert_from(secret, 'UTF8') FROM core.jwt_key);
BEGIN
  FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar', 'ilyas', 'anon', 'authenticator', 'sync_ops',
      'sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep', 'sync_close', 'sync_home', 'sync_cmd'] LOOP
    RETURN NEXT is((t.run(who, 'SELECT secret FROM core.jwt_key')).code, '42501', who || ': the table');
    RETURN NEXT is((t.run(who, format('SELECT count(*) FROM pg_settings WHERE strpos(setting, %L) > 0', key))).value, '0', who || ': the settings');
  END LOOP;
  RETURN NEXT is((SELECT count(*) FROM pg_db_role_setting WHERE strpos(setconfig::text, key) > 0), 0::bigint, 'no role or database setting holds it');
END $$;

CREATE FUNCTION test."C1-13 a lock holds for one address, or for all at 20"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.password('salma', 'right password');
  FOR i IN 1..5 LOOP
    PERFORM t.run('anon', t.login('salma', 'wrong password', '10.9.9.9'));
  END LOOP;
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password', '10.9.9.9'))).code, 'SYNC-AUTH-02', 'locked for that address');
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password', '10.0.0.1'))).code, NULL, 'not for her own');
  FOR i IN 1..19 LOOP
    PERFORM t.run('anon', t.login('salma', 'wrong password', '10.1.0.' || i));
  END LOOP;
  RETURN NEXT is((SELECT count(*) FROM core.login_guard WHERE email_lower = 'salma@sync.test' AND locked_until IS NOT NULL), 0::bigint, '19 from 19 addresses: no lock');
  PERFORM t.run('anon', t.login('salma', 'wrong password', '10.1.0.20'));
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password', '10.0.0.2'))).code, 'SYNC-AUTH-02', '20: locked everywhere else');
END $$;

CREATE FUNCTION test."C1-14 a new sign-in replaces the browser's session"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  one   t.signed_in := t.sign_in('salma');
  other t.signed_in := t.sign_in('salma');
  two   t.signed_in := t.sign_in('salma', 'right password', one.cookie);
BEGIN
  RETURN NEXT is((SELECT revoked_reason FROM core.session WHERE id = one.sid), 'superseded', 'the old one is revoked');
  RETURN NEXT is((t.whoami(one.token)).code, 'SYNC-AUTH-03', 'its token is dead');
  RETURN NEXT is((t.whoami(two.token)).code, NULL, 'the new one works');
  RETURN NEXT is((t.whoami(other.token)).code, NULL, 'so does the one of another browser');
END $$;

CREATE FUNCTION test."C1-16 a lock gives its end and counts nothing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before text;
  r      t.result;
BEGIN
  PERFORM t.password('salma', 'right password');
  FOR i IN 1..5 LOOP
    PERFORM t.run('anon', t.login('salma', 'wrong password'));
  END LOOP;
  SELECT string_agg(g::text, ' ' ORDER BY g.ip) INTO before FROM core.login_guard g;
  PERFORM t.run('anon', t.login('salma', 'wrong password'));
  r := t.run('anon', t.login('salma', 'right password'));
  RETURN NEXT is(r.code, 'SYNC-AUTH-02', 'refused');
  RETURN NEXT is(r.message, 'Locked after failed attempts, until ' || to_char((now() + interval '15 minutes') AT TIME ZONE 'Africa/Casablanca', 'HH24:MI'), 'end time');
  RETURN NEXT is((SELECT string_agg(g::text, ' ' ORDER BY g.ip) FROM core.login_guard g), before, 'counters unchanged');
END $$;

CREATE FUNCTION test."C1-17 an unknown email looks like a wrong password"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.password('salma', 'right password');
  RETURN NEXT is(t.run('anon', t.login('nobody', 'wrong password')), t.run('anon', t.login('salma', 'wrong password')), 'same answer');
  RETURN NEXT results_eq(
    $q$SELECT user_id, user_email FROM core.audit_log WHERE action = 'login_failure' ORDER BY id DESC LIMIT 2$q$,
    format('VALUES (%L::uuid, ''salma@sync.test''), (NULL, ''nobody@sync.test'')', t.uid('salma')), 'the audit trail keeps the email typed');
END $$;

CREATE FUNCTION test."C1-18 a refresh needs the client header"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in := t.sign_in('salma');
BEGIN
  RETURN NEXT is((t.run('anon', t.refresh(s.cookie, NULL))).code, 'SYNC-AUTH-04', 'none');
  RETURN NEXT is((t.run('anon', t.refresh(s.cookie, 'other'))).code, 'SYNC-AUTH-04', 'another');
  RETURN NEXT is((t.run('anon', t.refresh(s.cookie))).code, NULL, 'web');
END $$;

CREATE FUNCTION test."C1-20 a replay in the grace of an idle session"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in := t.sign_in('salma');
BEGIN
  PERFORM t.must('anon', t.refresh(s.cookie));
  UPDATE core.session SET last_refresh_at = now() - interval '31 minutes' WHERE id = s.sid;
  RETURN NEXT is((t.run('anon', t.refresh(s.cookie))).code, 'SYNC-AUTH-04', 'refused');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE action = 'refresh_reuse'), 0::bigint, 'not called a reuse');
END $$;

CREATE FUNCTION test."C1-21 the sysadmin revokes an idle session"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s t.signed_in := t.sign_in('salma');
BEGIN
  UPDATE core.session SET last_refresh_at = now() - interval '31 minutes' WHERE id = s.sid;
  PERFORM t.must('ilyas', format('SELECT core.session_revoke(%L)', s.sid));
  PERFORM t.must('ilyas', format('SELECT core.session_revoke(%L)', s.sid));
  RETURN NEXT is((SELECT revoked_reason FROM core.session WHERE id = s.sid), 'admin', 'reason');
  RETURN NEXT results_eq(format('SELECT category, action FROM core.audit_log WHERE object_id = %L AND action <> ''login_success''', s.sid),
                         $q$VALUES ('security', 'session_revoke')$q$, 'one row, even when asked twice');
END $$;

-- The migrate service wrote the first row.
CREATE FUNCTION test."C1-22 the key is written once, never read by its owner"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  key bytea := (SELECT secret FROM core.jwt_key);
BEGIN
  RETURN NEXT isnt(key, NULL, 'a key is there');
  RETURN NEXT is((t.run('sync_owner', $q$INSERT INTO core.jwt_key VALUES (1, sha256('x')) ON CONFLICT DO NOTHING$q$)).code, NULL, 'a second insert passes');
  RETURN NEXT is((SELECT secret FROM core.jwt_key), key, 'and changes nothing');
  RETURN NEXT is((t.run('sync_owner', 'SELECT count(*) FROM core.jwt_key')).value, '0', 'the owner reads no row');
END $$;

CREATE FUNCTION test."C1-23 an IPv6 /64 is one address; a known address stays open"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.password('youssef', 'right password');
  FOR i IN 1..5 LOOP
    PERFORM t.run('anon', t.login('youssef', 'wrong password', '2001:db8:1:1::' || i));
  END LOOP;
  RETURN NEXT is((t.run('anon', t.login('youssef', 'right password', '2001:db8:1:1:ffff::9'))).code, 'SYNC-AUTH-02', 'five addresses of one /64: locked');
  RETURN NEXT is((t.run('anon', t.login('youssef', 'right password', '2001:db8:1:2::1'))).code, NULL, 'not the next /64');
  -- Salma signed in from 10.0.0.1; 20 failures elsewhere lock her email, not that address
  PERFORM t.password('salma', 'right password');
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password', '10.0.0.1'))).code, NULL, 'she signs in from her office');
  FOR i IN 1..20 LOOP
    PERFORM t.run('anon', t.login('salma', 'wrong password', '10.3.0.' || i));
  END LOOP;
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password', '10.4.0.1'))).code, 'SYNC-AUTH-02', 'a new address is locked out');
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password', '10.0.0.1'))).code, NULL, 'her office is not');
  FOR i IN 1..5 LOOP
    PERFORM t.run('anon', t.login('salma', 'wrong password', '10.0.0.1'));
  END LOOP;
  RETURN NEXT is((t.run('anon', t.login('salma', 'right password', '10.0.0.1'))).code, 'SYNC-AUTH-02', 'five failures there still lock it');
  -- a sign-in older than 30 days makes no address known
  PERFORM t.password('kenza', 'right password');
  PERFORM t.run('anon', t.login('kenza', 'right password', '10.5.0.1'));
  UPDATE core.session SET created_at = now() - interval '31 days' WHERE user_id = t.uid('kenza');
  FOR i IN 1..20 LOOP
    PERFORM t.run('anon', t.login('kenza', 'wrong password', '10.6.0.' || i));
  END LOOP;
  RETURN NEXT is((t.run('anon', t.login('kenza', 'right password', '10.5.0.1'))).code, 'SYNC-AUTH-02', 'known for 30 days only');
END $$;
