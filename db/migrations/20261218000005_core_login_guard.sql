-- migrate:up

-- Sign-in limits after the security review: an IPv6 subscriber counts as one address, and an address the user signed
-- in from recently is not shut out by an email-wide lock. Rules: docs/build/core/auth.md (C1).

SET LOCAL ROLE sync_owner;

-- C1.50 (the login_guard key of an address: an IPv6 address by its /64, which one subscriber holds whole; '::' unknown)
CREATE FUNCTION core.guard_key(ip inet) RETURNS inet
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN CASE WHEN ip IS NULL OR ip = '0.0.0.0'::inet THEN '::'::inet
              WHEN family(ip) = 6 THEN network(set_masklen(ip, 64))
              ELSE host(ip)::inet END;

RESET ROLE;

ALTER FUNCTION core.guard_key(inet) OWNER TO sync_engine;

-- C1.4 to C1.14, C1.50, C1.51
CREATE OR REPLACE FUNCTION core.login(email text, password text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_email  text := coalesce(lower(btrim(login.email)), '');
  v_ip     inet := core.request_ip();
  v_gip    inet := core.guard_key(v_ip);  -- C1.50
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
  v_known  boolean;
BEGIN
  SELECT u.* INTO v_user FROM core.app_user u WHERE lower(u.email) = v_email;
  -- C1.51 (an address this user signed in from in the last 30 days)
  v_known := v_gip <> '::'::inet AND EXISTS (
    SELECT 1 FROM core.session s
     WHERE s.user_id = v_user.id AND s.created_at > now() - interval '30 days' AND core.guard_key(s.ip) = v_gip);

  -- C1.9
  SELECT max(g.locked_until) INTO v_until
    FROM core.login_guard g
   WHERE g.email_lower = v_email AND g.locked_until > now()
     AND (g.ip = v_gip OR (g.ip = '0.0.0.0'::inet AND NOT v_known));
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

-- migrate:down
