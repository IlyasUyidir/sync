-- migrate:up

-- Users and sessions tables, tokens, sign-in, caller. Rules: docs/build/core/auth.md (C1).

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

-- N.1 (enum part): app roles of users.
CREATE TYPE core.app_role AS ENUM ('accountant', 'finance_manager', 'auditor', 'sysadmin', 'system');

-- R.1
CREATE TABLE core.app_user (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email                 text NOT NULL,
  full_name             text NOT NULL,
  role                  core.app_role NOT NULL,
  password_hash         text NOT NULL,
  must_change_password  boolean NOT NULL DEFAULT true,
  password_changed_at   timestamptz,
  active                boolean NOT NULL DEFAULT true,
  created_at            timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by            uuid REFERENCES core.app_user
);

-- C2.16
CREATE UNIQUE INDEX app_user_email_key ON core.app_user (lower(email));

CREATE TABLE core.session (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id               uuid NOT NULL REFERENCES core.app_user,
  refresh_hash          bytea NOT NULL UNIQUE CHECK (length(refresh_hash) = 32),
  prev_refresh_hash     bytea CHECK (length(prev_refresh_hash) = 32),
  rotated_at            timestamptz,
  created_at            timestamptz NOT NULL DEFAULT clock_timestamp(),
  last_refresh_at       timestamptz NOT NULL DEFAULT clock_timestamp(),
  expires_at            timestamptz NOT NULL,
  must_change_password  boolean NOT NULL,
  revoked_at            timestamptz,
  revoked_reason        text CHECK (revoked_reason IN (
                          'logout', 'password_change', 'password_reset', 'role_change',
                          'deactivated', 'admin', 'refresh_reuse', 'superseded')),
  ip                    inet,
  user_agent            text CHECK (length(user_agent) <= 200),
  CHECK ((revoked_at IS NULL) = (revoked_reason IS NULL)),
  CHECK ((prev_refresh_hash IS NULL) = (rotated_at IS NULL))
);

CREATE INDEX session_user_live_idx ON core.session (user_id) WHERE revoked_at IS NULL;

CREATE TABLE core.login_guard (
  email_lower   text NOT NULL,
  ip            inet NOT NULL,
  failures      smallint NOT NULL CHECK (failures >= 0),
  window_start  timestamptz NOT NULL,
  locked_until  timestamptz,
  PRIMARY KEY (email_lower, ip)
);

CREATE TABLE core.jwt_key (
  id      smallint PRIMARY KEY CHECK (id = 1),
  secret  bytea NOT NULL CHECK (length(secret) >= 32)
);

-- ---------------------------------------------------------------- grants

-- C2.1, R.44
GRANT SELECT, INSERT, UPDATE ON core.app_user, core.session TO sync_engine;
GRANT DELETE ON core.session TO sync_engine;
GRANT SELECT, INSERT, UPDATE, DELETE ON core.login_guard TO sync_engine;
GRANT SELECT ON core.jwt_key TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.app_user        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.session         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.login_guard     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.jwt_key         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- users, sessions, sign-in counters, signing key: functions only.
-- P3.7
CREATE POLICY sync_owner_insert ON core.app_user FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select ON core.app_user FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.app_user FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.app_user FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);

CREATE POLICY sync_engine_select ON core.session FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.session FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.session FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
-- P6.8
-- ops.purge() deletes only sessions that ended.
CREATE POLICY sync_engine_delete ON core.session FOR DELETE TO sync_engine USING (revoked_at IS NOT NULL OR expires_at < now());

CREATE POLICY sync_engine_select ON core.login_guard FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.login_guard FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.login_guard FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY sync_engine_delete ON core.login_guard FOR DELETE TO sync_engine USING (true);

CREATE POLICY sync_engine_select ON core.jwt_key FOR SELECT TO sync_engine USING (true);
-- C1.19 GUARD
CREATE POLICY sync_owner_insert  ON core.jwt_key FOR INSERT TO sync_owner WITH CHECK (true);

-- ---------------------------------------------------------------- triggers

CREATE TRIGGER b_created_by BEFORE INSERT ON core.app_user    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();

-- ---------------------------------------------------------------- tokens

CREATE FUNCTION core.base64url(data bytea) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN rtrim(translate(replace(encode(data, 'base64'), E'\n', ''), '+/', '-_'), '=');

-- HS256 signature of a JWT signing input (header.payload), base64url.
CREATE FUNCTION core.jwt_hs256(signing_input text, secret bytea) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN core.base64url(ext.hmac(convert_to(signing_input, 'UTF8'), secret, 'sha256'));

-- C1.16
CREATE FUNCTION core.jwt_sign(claims jsonb) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_input  text;
  v_secret bytea;
BEGIN
  SELECT k.secret INTO v_secret FROM core.jwt_key k WHERE k.id = 1;
  IF v_secret IS NULL THEN
    RAISE EXCEPTION 'core.jwt_key holds no secret';
  END IF;
  v_input := core.base64url(convert_to('{"alg":"HS256","typ":"JWT"}', 'UTF8'))
          || '.' || core.base64url(convert_to(jwt_sign.claims::text, 'UTF8'));
  RETURN v_input || '.' || core.jwt_hs256(v_input, v_secret);
END
$$;

-- C1.15
CREATE FUNCTION core.access_token(user_id uuid, role core.app_role, session_id uuid) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN core.jwt_sign(jsonb_build_object(
    'role', access_token.role,
    'sub',  access_token.user_id,
    'sid',  access_token.session_id,
    'exp',  floor(extract(epoch FROM clock_timestamp())) + 600));

-- C1.18
CREATE FUNCTION core.set_rt_cookie(token bytea, max_age int) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM set_config('response.headers', json_build_array(json_build_object('Set-Cookie',
    format('__Host-sync_rt=%s; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=%s',
           coalesce(core.base64url(set_rt_cookie.token), ''), greatest(set_rt_cookie.max_age, 0))))::text, true);
END
$$;

-- SHA-256 of the refresh token in the request's cookie; null when absent or not 32 bytes.
CREATE FUNCTION core.rt_cookie_hash() RETURNS bytea
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  t text := nullif(current_setting('request.cookies', true), '')::json ->> '__Host-sync_rt';
  b bytea;
BEGIN
  IF t IS NULL OR t !~ '^[A-Za-z0-9_-]{43}$' THEN
    RETURN NULL;
  END IF;
  b := decode(translate(t, '-_', '+/') || '=', 'base64');
  RETURN CASE WHEN length(b) = 32 THEN sha256(b) END;
EXCEPTION WHEN others THEN
  RETURN NULL;
END
$$;

-- ---------------------------------------------------------------- passwords and sessions

-- C1.1
CREATE FUNCTION core.password_hash(password text) RETURNS text
  LANGUAGE sql VOLATILE
  SET search_path = core, pg_temp
  RETURN ext.crypt(password_hash.password, ext.gen_salt('bf', 12));

CREATE FUNCTION core.password_check(password text, email text) RETURNS void
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = core, pg_temp
AS $$
BEGIN
  -- C1.2
  IF password_check.password IS NULL OR octet_length(password_check.password) NOT BETWEEN 12 AND 72
  -- C1.3
     OR lower(password_check.password) = lower(btrim(password_check.email)) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Password must be 12 to 72 bytes and differ from the email', HINT = 'SYNC-AUTH-06';
  END IF;
END
$$;

-- C1.20
CREATE FUNCTION core.session_active(s core.session) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN s.revoked_at IS NULL AND s.expires_at > now() AND s.last_refresh_at > now() - interval '30 minutes';

-- Revokes the user's unrevoked, unexpired sessions (except one); returns how many.
CREATE FUNCTION core.sessions_revoke(user_id uuid, reason text, except_id uuid DEFAULT NULL) RETURNS int
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
DECLARE
  n int;
BEGIN
  UPDATE core.session s
     SET revoked_at = clock_timestamp(), revoked_reason = sessions_revoke.reason
   WHERE s.user_id = sessions_revoke.user_id
     AND s.revoked_at IS NULL
     AND s.expires_at > now()
     AND s.id IS DISTINCT FROM sessions_revoke.except_id;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END
$$;

-- ---------------------------------------------------------------- caller

-- R.27
CREATE FUNCTION core.me(OUT user_id uuid, OUT role core.app_role)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  c json := nullif(current_setting('request.jwt.claims', true), '')::json;
BEGIN
  SELECT u.id, u.role INTO me.user_id, me.role
    FROM core.session s
    JOIN core.app_user u ON u.id = s.user_id
   WHERE s.id = (c ->> 'sid')::uuid
     AND u.id = (c ->> 'sub')::uuid
     AND u.role::text = c ->> 'role'
     AND u.active
     AND core.session_active(s);
  IF me.user_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT401', MESSAGE = 'Session ended, sign in again', HINT = 'SYNC-AUTH-03';
  END IF;
END
$$;

-- The caller's user id when their role is the one given; else SYNC-PERM-01.
CREATE FUNCTION core.me_as(role core.app_role) RETURNS uuid
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  m record;
BEGIN
  m := core.me();
  IF m.role <> me_as.role THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  RETURN m.user_id;
END
$$;

-- ---------------------------------------------------------------- pre-request

CREATE FUNCTION core.check_request() RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  c json := nullif(current_setting('request.jwt.claims', true), '')::json;
  p text := current_setting('request.path', true);
  s core.session;
  u core.app_user;
BEGIN
  -- C1.30
  IF c ->> 'sub' IS NULL THEN
    IF p IN ('/rpc/login', '/rpc/refresh', '/rpc/logout') THEN
      RETURN;
    END IF;
    RAISE EXCEPTION USING ERRCODE = 'PT401', MESSAGE = 'Session ended, sign in again', HINT = 'SYNC-AUTH-03';
  END IF;

  -- C1.31
  -- The session also belongs to the token's `sub`.
  SELECT x.* INTO s FROM core.session x WHERE x.id = (c ->> 'sid')::uuid;
  SELECT x.* INTO u FROM core.app_user x WHERE x.id = s.user_id;
  IF NOT coalesce(s.id IS NOT NULL
                  AND core.session_active(s)
                  AND s.user_id = (c ->> 'sub')::uuid
                  AND u.active
                  AND u.role::text = c ->> 'role', false) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT401', MESSAGE = 'Session ended, sign in again', HINT = 'SYNC-AUTH-03';
  END IF;

  -- C1.32
  IF s.must_change_password AND p IS DISTINCT FROM '/rpc/change_password' AND p IS DISTINCT FROM '/rpc/logout' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Change your password first', HINT = 'SYNC-AUTH-05';
  END IF;

  -- C1.33
  PERFORM set_config('application_name', 'u:' || u.id, true);
END
$$;

-- ---------------------------------------------------------------- sign-in and sessions

CREATE FUNCTION core.login(email text, password text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_email  text := coalesce(lower(btrim(login.email)), '');
  v_ip     inet := core.request_ip();
  v_gip    inet := coalesce(nullif(v_ip, '0.0.0.0'::inet), '::'::inet);  -- (email, IP) row key; '::' when unknown
  v_now    timestamptz := clock_timestamp();
  v_user   core.app_user;
  v_cur    core.app_user;
  v_ok     boolean := false;
  v_until  timestamptz;
  v_locks  int;
  v_code   text;
  v_msg    text;
  v_old    uuid;
  v_sid    uuid;
  v_rt     bytea;
BEGIN
  SELECT u.* INTO v_user FROM core.app_user u WHERE lower(u.email) = v_email;

  -- C1.9
  SELECT max(g.locked_until) INTO v_until
    FROM core.login_guard g
   WHERE g.email_lower = v_email AND g.ip IN (v_gip, '0.0.0.0'::inet) AND g.locked_until > now();
  -- C1.8
  IF v_until IS NOT NULL THEN
    v_msg := 'Locked after failed attempts, until ' || to_char(v_until AT TIME ZONE 'Africa/Casablanca', 'HH24:MI');
    PERFORM core.audit('security', 'login_locked', 'app_user', v_user.id::text, NULL, NULL,
                       'SYNC-AUTH-02 ' || v_msg, v_user.id, login.email, NULL);
    RETURN core.error_body('PT401', v_msg, 'SYNC-AUTH-02');
  END IF;

  -- C1.4
  -- Unknown, inactive and system users cost one bcrypt too, against a fixed salt.
  IF v_user.id IS NOT NULL AND v_user.active AND v_user.role <> 'system'
     AND v_user.password_hash LIKE '$2a$%' AND octet_length(login.password) <= 72 THEN
    v_ok := v_user.password_hash = ext.crypt(login.password, v_user.password_hash);
  ELSE
    PERFORM ext.crypt(coalesce(login.password, ''), '$2a$12$' || repeat('.', 22));
  END IF;

  IF v_ok THEN
    -- C1.35, C1.36, C1.37, C1.38
    -- C2.17 GUARD
    SELECT u.* INTO v_cur FROM core.app_user u WHERE u.id = v_user.id FOR NO KEY UPDATE;
    v_ok := v_cur.active AND v_cur.role <> 'system' AND v_cur.password_hash = v_user.password_hash;
    v_user := v_cur;
  END IF;

  IF NOT v_ok THEN
    -- C1.5
    INSERT INTO core.login_guard AS g (email_lower, ip, failures, window_start)
    VALUES (v_email, v_gip, 1, now()), (v_email, '0.0.0.0'::inet, 1, now())
    ON CONFLICT (email_lower, ip) DO UPDATE
       SET failures     = CASE WHEN g.window_start > now() - interval '15 minutes' THEN g.failures + 1 ELSE 1 END,
           window_start = CASE WHEN g.window_start > now() - interval '15 minutes' THEN g.window_start ELSE now() END;
    -- C1.6, C1.7
    UPDATE core.login_guard g
       SET locked_until = now() + interval '15 minutes'
     WHERE g.email_lower = v_email
       AND ((g.ip = v_gip AND g.failures >= 5) OR (g.ip = '0.0.0.0'::inet AND g.failures >= 20));
    GET DIAGNOSTICS v_locks = ROW_COUNT;
    IF v_locks > 0 THEN
      v_code := 'SYNC-AUTH-02';
      v_msg  := 'Locked after failed attempts, until '
             || to_char((now() + interval '15 minutes') AT TIME ZONE 'Africa/Casablanca', 'HH24:MI');
    ELSE
      v_code := 'SYNC-AUTH-01';
      v_msg  := 'Email or password is wrong';
    END IF;
    PERFORM core.audit('security', CASE WHEN v_locks > 0 THEN 'login_lock' ELSE 'login_failure' END,
                       'app_user', v_user.id::text, NULL, NULL, v_code || ' ' || v_msg, v_user.id, login.email, NULL);
    -- C1.12 GUARD
    RETURN core.error_body('PT401', v_msg, v_code);
  END IF;

  -- C1.11
  DELETE FROM core.login_guard g WHERE g.email_lower = v_email;

  -- C1.13
  UPDATE core.session s
     SET revoked_at = v_now, revoked_reason = 'superseded'
   WHERE s.refresh_hash = core.rt_cookie_hash() AND core.session_active(s)
  RETURNING s.id INTO v_old;

  -- C1.17
  v_rt := ext.gen_random_bytes(32);
  -- C1.14, C1.21, C1.41
  INSERT INTO core.session (user_id, refresh_hash, created_at, last_refresh_at, expires_at,
                            must_change_password, ip, user_agent)
  VALUES (v_user.id, sha256(v_rt), v_now, v_now, v_now + interval '10 hours',
          v_user.must_change_password, v_ip, left(core.request_header('user-agent'), 200))
  RETURNING id INTO v_sid;
  PERFORM core.set_rt_cookie(v_rt, 36000);

  -- C1.43
  PERFORM core.audit('security', 'login_success', 'session', v_sid::text, NULL,
                     jsonb_build_object('superseded_session', v_old), NULL, v_user.id, NULL, v_sid);

  RETURN json_build_object(
    'access_token', core.access_token(v_user.id, v_user.role, v_sid),
    'expires_in', 600,
    'user', json_build_object('id', v_user.id, 'email', v_user.email, 'full_name', v_user.full_name,
                              'role', v_user.role, 'must_change_password', v_user.must_change_password));
END
$$;

-- Refusals are returned, not raised, so a reuse revocation and its audit row commit (C1.27).
CREATE FUNCTION core.refresh() RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_now timestamptz := clock_timestamp();
  v_h   bytea;
  v_rt  bytea;
  s     core.session;
  u     core.app_user;
BEGIN
  -- C1.22
  IF core.request_header('sync-client') IS DISTINCT FROM 'web' THEN
    RETURN core.error_body('PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04');
  END IF;
  v_h := core.rt_cookie_hash();

  -- C1.24
  SELECT x.* INTO s FROM core.session x WHERE x.refresh_hash = v_h FOR UPDATE;
  IF s.id IS NOT NULL THEN
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = s.user_id;
    -- C1.23
    IF NOT (core.session_active(s) AND u.active) THEN
      RETURN core.error_body('PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04');
    END IF;
    v_rt := ext.gen_random_bytes(32);
    -- C1.25, C1.44
    UPDATE core.session x
       SET prev_refresh_hash = x.refresh_hash, rotated_at = v_now,
           refresh_hash = sha256(v_rt), last_refresh_at = v_now
     WHERE x.id = s.id;
    PERFORM core.set_rt_cookie(v_rt, ceil(extract(epoch FROM s.expires_at - v_now))::int);
    RETURN json_build_object('access_token', core.access_token(u.id, u.role, s.id), 'expires_in', 600);
  END IF;

  SELECT x.* INTO s FROM core.session x WHERE x.prev_refresh_hash = v_h FOR UPDATE;
  IF s.id IS NOT NULL THEN
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = s.user_id;
    -- C1.26
    IF core.session_active(s) AND u.active AND v_now <= s.rotated_at + interval '10 seconds' THEN
      RETURN json_build_object('access_token', core.access_token(u.id, u.role, s.id), 'expires_in', 600);
    END IF;
    -- C1.27, C1.40
    IF s.revoked_at IS NULL AND v_now > s.rotated_at + interval '10 seconds' THEN
      UPDATE core.session x SET revoked_at = v_now, revoked_reason = 'refresh_reuse' WHERE x.id = s.id;
      PERFORM core.audit('security', 'refresh_reuse', 'session', s.id::text, NULL, NULL,
                         'SYNC-AUTH-04 Refresh refused (expired, idle, reused)', s.user_id, NULL, s.id);
    END IF;
  END IF;

  -- C1.28
  RETURN core.error_body('PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04');
END
$$;

CREATE FUNCTION core.logout() RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_sid uuid;
  v_uid uuid;
BEGIN
  -- C1.34
  IF nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub' IS NOT NULL THEN
    PERFORM core.me();
    UPDATE core.session s
       SET revoked_at = clock_timestamp(), revoked_reason = 'logout'
     WHERE s.id = (current_setting('request.jwt.claims', true)::json ->> 'sid')::uuid AND s.revoked_at IS NULL
    RETURNING s.id, s.user_id INTO v_sid, v_uid;
  ELSE
    UPDATE core.session s
       SET revoked_at = clock_timestamp(), revoked_reason = 'logout'
     WHERE s.refresh_hash = core.rt_cookie_hash() AND s.revoked_at IS NULL
    RETURNING s.id, s.user_id INTO v_sid, v_uid;
  END IF;
  PERFORM core.set_rt_cookie(NULL, 0);
  IF v_sid IS NOT NULL THEN
    PERFORM core.audit('security', 'logout', 'session', v_sid::text, NULL, NULL, NULL, v_uid, NULL, v_sid);
  END IF;
END
$$;

CREATE FUNCTION core.change_password(old text, new text) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_sid uuid := (current_setting('request.jwt.claims', true)::json ->> 'sid')::uuid;
  u     core.app_user;
  n     int;
BEGIN
  SELECT x.* INTO u FROM core.app_user x WHERE x.id = (core.me()).user_id FOR NO KEY UPDATE;
  -- C1.42
  IF change_password.old IS NULL OR octet_length(change_password.old) > 72
     OR u.password_hash IS DISTINCT FROM ext.crypt(change_password.old, u.password_hash) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT401', MESSAGE = 'Email or password is wrong', HINT = 'SYNC-AUTH-01';
  END IF;
  PERFORM core.password_check(change_password.new, u.email);
  IF change_password.new = change_password.old THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Password must be 12 to 72 bytes and differ from the email', HINT = 'SYNC-AUTH-06';
  END IF;

  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.app_user x
     SET password_hash = core.password_hash(change_password.new),
         must_change_password = false, password_changed_at = clock_timestamp()
   WHERE x.id = u.id;
  -- C1.35
  n := core.sessions_revoke(u.id, 'password_change', v_sid);
  UPDATE core.session s SET must_change_password = false WHERE s.id = v_sid;
  PERFORM core.audit('security', 'password_change', 'app_user', u.id::text, NULL,
                     jsonb_build_object('sessions_revoked', n), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
END
$$;

CREATE FUNCTION core.whoami() RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  u core.app_user;
BEGIN
  SELECT x.* INTO u FROM core.app_user x WHERE x.id = (core.me()).user_id;
  RETURN json_build_object(
    'user', json_build_object('id', u.id, 'email', u.email, 'full_name', u.full_name,
                              'must_change_password', u.must_change_password),
    'role', u.role,
    'today', core.today(),
    'demo', coalesce((SELECT c.mode = 'demo' FROM core.company c WHERE c.id = 1), false));
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.base64url(bytea) OWNER TO sync_engine;
ALTER FUNCTION core.jwt_hs256(text, bytea) OWNER TO sync_engine;
ALTER FUNCTION core.jwt_sign(jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.access_token(uuid, core.app_role, uuid) OWNER TO sync_engine;
ALTER FUNCTION core.set_rt_cookie(bytea, int) OWNER TO sync_engine;
ALTER FUNCTION core.rt_cookie_hash() OWNER TO sync_engine;
ALTER FUNCTION core.password_hash(text) OWNER TO sync_engine;
ALTER FUNCTION core.password_check(text, text) OWNER TO sync_engine;
ALTER FUNCTION core.session_active(core.session) OWNER TO sync_engine;
ALTER FUNCTION core.sessions_revoke(uuid, text, uuid) OWNER TO sync_engine;
ALTER FUNCTION core.me() OWNER TO sync_engine;
ALTER FUNCTION core.me_as(core.app_role) OWNER TO sync_engine;
ALTER FUNCTION core.check_request() OWNER TO sync_engine;
ALTER FUNCTION core.login(text, text) OWNER TO sync_engine;
ALTER FUNCTION core.refresh() OWNER TO sync_engine;
ALTER FUNCTION core.logout() OWNER TO sync_engine;
ALTER FUNCTION core.change_password(text, text) OWNER TO sync_engine;
ALTER FUNCTION core.whoami() OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- Plugin write functions start with core.me() (R.26).
GRANT EXECUTE ON FUNCTION core.me(), core.me_as(core.app_role)
  TO sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;

-- PostgREST runs the pre-request function as the request's role.
GRANT EXECUTE ON FUNCTION core.check_request() TO anon, accountant, finance_manager, auditor, sysadmin;

-- C1.45
GRANT EXECUTE ON FUNCTION core.login(text, text) TO anon;

-- C1.46
GRANT EXECUTE ON FUNCTION core.refresh() TO anon;

-- C1.47
GRANT EXECUTE ON FUNCTION core.logout() TO anon, accountant, finance_manager, auditor, sysadmin;

-- C1.48
GRANT EXECUTE ON FUNCTION core.change_password(text, text) TO accountant, finance_manager, auditor, sysadmin;

-- C1.49
GRANT EXECUTE ON FUNCTION core.whoami() TO accountant, finance_manager, auditor, sysadmin;

-- migrate:down
