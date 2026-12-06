-- migrate:up

-- Core functions, first part: caller, tokens, sign-in and sessions, users, audit trail, hash chains.
-- Refusals follow G6.3. Sensitive functions (C11.12) return json: the result, or the error body
-- written by core.refusal. Functions are created as sync_owner and given to sync_engine at the end.
-- Parameter names are the API names (PostgREST); `#variable_conflict use_column` keeps column
-- names unambiguous and every parameter is qualified with its function name.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- request helpers

CREATE FUNCTION core.request_header(name text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN nullif(current_setting('request.headers', true), '')::json ->> name;

-- C11.8: `ip` = the first `X-Forwarded-For` address, set by Caddy (P1.6).
CREATE FUNCTION core.request_ip() RETURNS inet
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
BEGIN
  RETURN nullif(btrim(split_part(core.request_header('x-forwarded-for'), ',', 1)), '')::inet;
EXCEPTION WHEN others THEN
  RETURN NULL;
END
$$;

-- Error body of a refusal returned instead of raised: same keys as PostgREST's own errors.
CREATE FUNCTION core.error_body(state text, message text, hint text) RETURNS json
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM set_config('response.status', substr(error_body.state, 3), true);
  RETURN json_build_object('code', error_body.state, 'message', error_body.message, 'hint', error_body.hint);
END
$$;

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

-- C1.16: The access token is signed in SQL by `core.jwt_sign(claims)` with pgcrypto `hmac`.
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

-- C1.15: Access token: HS256 JWT, claims `role`, `sub` (user id), `sid` (session id), `exp`; valid 10 minutes.
CREATE FUNCTION core.access_token(user_id uuid, role core.app_role, session_id uuid) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN core.jwt_sign(jsonb_build_object(
    'role', access_token.role,
    'sub',  access_token.user_id,
    'sid',  access_token.session_id,
    'exp',  floor(extract(epoch FROM clock_timestamp())) + 600));

-- C1.18: The cookie is set with `set_config('response.headers', '[{"Set-Cookie": "__Host-sync_rt=…; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=…"}]', true)` and read with `current_setting('request.cookies', true)::json ->> '__Host-sync_rt'`.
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

-- C1.1: Passwords are stored as `crypt(password, gen_salt('bf', 12))` (pgcrypto bcrypt, cost 12).
CREATE FUNCTION core.password_hash(password text) RETURNS text
  LANGUAGE sql VOLATILE
  SET search_path = core, pg_temp
  RETURN ext.crypt(password_hash.password, ext.gen_salt('bf', 12));

CREATE FUNCTION core.password_check(password text, email text) RETURNS void
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = core, pg_temp
AS $$
BEGIN
  -- C1.2: A password is 12 to 72 bytes of UTF-8; over 72 is refused, never truncated (`SYNC-AUTH-06`).
  IF password_check.password IS NULL OR octet_length(password_check.password) NOT BETWEEN 12 AND 72
  -- C1.3: A password must differ from the email (`SYNC-AUTH-06`).
     OR lower(password_check.password) = lower(btrim(password_check.email)) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Password must be 12 to 72 bytes and differ from the email', HINT = 'SYNC-AUTH-06';
  END IF;
END
$$;

-- C1.20: Active session = `revoked_at is null and expires_at > now() and last_refresh_at > now() - interval '30 minutes'`.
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

-- R.27: `core.me()` returns the user id and role from the token, checked against the database.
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

-- ---------------------------------------------------------------- audit trail

-- C12.7: `core.entry_canonical` and `core.audit_canonical` are the only canonical builders; the writer and `core.verify_integrity` both use them; their output never depends on session settings.
CREATE FUNCTION core.audit_canonical(r core.audit_log) RETURNS bytea
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN convert_to(format('%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L',
    (extract(epoch FROM r.at) * 1000000)::bigint, r.user_id, r.user_email, r.role, r.session_id, r.ip,
    r.category, r.action, r.object_type, r.object_id, r.before::text, r.after::text, r.reason), 'UTF8');

-- Arguments after reason name the actor; they are used only when the request carries no token
-- (sign-in, refresh, logout by cookie). With a token the actor is always the token's user.
CREATE FUNCTION core.audit(category text, action text, object_type text, object_id text,
                           before jsonb, after jsonb, reason text,
                           actor_id uuid DEFAULT NULL, actor_email text DEFAULT NULL,
                           actor_session uuid DEFAULT NULL)
  RETURNS bigint
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  c json := nullif(current_setting('request.jwt.claims', true), '')::json;
  r core.audit_log;
BEGIN
  -- C12.8: `core.audit` takes the audit lock first, so audit ids follow chain order, then writes the hash per C12.2 over `core.audit_canonical(row)`.
  -- C12.9: Chain writes are serialised by transaction-level advisory locks (`pg_advisory_xact_lock`).
  PERFORM pg_advisory_xact_lock(1, 2);
  IF c ->> 'sub' IS NOT NULL THEN
    r.user_id    := (c ->> 'sub')::uuid;
    r.session_id := (c ->> 'sid')::uuid;
  ELSE
    r.user_id    := audit.actor_id;
    r.session_id := audit.actor_session;
  END IF;
  SELECT u.email, u.role INTO r.user_email, r.role FROM core.app_user u WHERE u.id = r.user_id;
  IF r.user_id IS NULL THEN
    r.user_email := audit.actor_email;
  END IF;
  r.at          := clock_timestamp();
  r.ip          := core.request_ip();
  r.category    := audit.category;
  r.action      := audit.action;
  r.object_type := audit.object_type;
  r.object_id   := audit.object_id;
  r.reason      := audit.reason;
  -- C11.6: Password and token hashes never appear in `before` or `after`.
  r.before := CASE WHEN jsonb_typeof(audit.before) = 'object'
                   THEN (SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}')
                           FROM jsonb_each(audit.before) e WHERE e.key NOT LIKE '%\_hash')
                   ELSE audit.before END;
  r.after  := CASE WHEN jsonb_typeof(audit.after) = 'object'
                   THEN (SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}')
                           FROM jsonb_each(audit.after) e WHERE e.key NOT LIKE '%\_hash')
                   ELSE audit.after END;
  -- C12.3: `prev_hash` is null only for the first seal and the first audit row.
  SELECT l.hash INTO r.prev_hash FROM core.audit_log l ORDER BY l.id DESC LIMIT 1;
  -- C12.1: Two chains: one `core.entry_seal` row per ledger entry; one link per `core.audit_log` row.
  -- C12.2: Link hash = `sha256(coalesce(prev_hash, ''::bytea) || <canonical content>)`. GUARD: keep the coalesce; `NULL || x` is NULL in SQL.
  r.hash := sha256(coalesce(r.prev_hash, ''::bytea) || core.audit_canonical(r));
  -- C11.10: `core.audit_log` is append-only and chained (C12).
  INSERT INTO core.audit_log (at, user_id, user_email, role, session_id, ip, category, action,
                              object_type, object_id, before, after, reason, prev_hash, hash)
  VALUES (r.at, r.user_id, r.user_email, r.role, r.session_id, r.ip, r.category, r.action,
          r.object_type, r.object_id, r.before, r.after, r.reason, r.prev_hash, r.hash)
  RETURNING id INTO r.id;
  RETURN r.id;
END
$$;

-- Refusal of a sensitive function: one `refusal` row, the HTTP status, the error body.
-- Called from the function's exception handler, after its own work is undone.
CREATE FUNCTION core.refusal(fn text, object_type text, object_id text, state text, message text, hint text)
  RETURNS json
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM core.audit('refusal', refusal.fn, refusal.object_type, refusal.object_id, NULL, NULL,
                     refusal.hint || ' ' || refusal.message);
  RETURN core.error_body(refusal.state, refusal.message, refusal.hint);
END
$$;

-- ---------------------------------------------------------------- hash chains

-- C12.6: `core.entry_canonical(entry_id) returns bytea`: one text built with `format()` from ref, fiscal year label, date, label, piece ref, document SHA-256, reversed entry ref, draft id, template, `meta::text`, maker, checker, `validated_at` as UTC epoch microseconds, then the lines ordered by `line_no` (account, party, label, tax code, debit and credit as `to_char(…, 'FM999999999990.00')`).
CREATE FUNCTION core.entry_canonical(entry_id bigint) RETURNS bytea
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (
    SELECT convert_to(
             format('%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L',
                    e.ref, y.label, to_char(e.entry_date, 'YYYY-MM-DD'), e.label, e.piece_ref,
                    encode(d.sha256, 'hex'), r.ref, e.draft_id,
                    e.template_code || '/' || e.template_version, e.meta::text,
                    e.created_by, e.validated_by, (extract(epoch FROM e.validated_at) * 1000000)::bigint)
             || coalesce((
               SELECT string_agg(format(E'\n%L|%L|%L|%L|%s|%s',
                                        l.account_no, l.party_id, l.label, l.tax_code,
                                        to_char(l.debit, 'FM999999999990.00'),
                                        to_char(l.credit, 'FM999999999990.00')),
                                 '' ORDER BY l.line_no)
                 FROM core.entry_line l WHERE l.entry_id = e.id), ''),
             'UTF8')
      FROM core.entry e
      JOIN core.fiscal_year y ON y.id = e.fiscal_year_id
      LEFT JOIN core.document d ON d.id = e.document_id
      LEFT JOIN core.entry r ON r.id = e.reverses_entry_id
     WHERE e.id = entry_canonical.entry_id);

-- C12.14: `core.verify_integrity()` returns `(chain, ok, first_bad_id, head_id, head_hash)` per chain.
-- `first_bad_id` names a `core.entry` id on the ledger chain and a `core.audit_log` id on the audit chain;
-- `head_id` is the last seal id and the last audit id.
CREATE FUNCTION core.verify_integrity()
  RETURNS TABLE (chain text, ok boolean, first_bad_id bigint, head_id bigint, head_hash bytea)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  -- Through the API the caller is the auditor; without a token it is the jobs service (grants: C12.17).
  IF nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub' IS NOT NULL THEN
    PERFORM core.me_as('auditor');
  END IF;

  -- C12.11: Gaps are found by broken `prev_hash` links, never by id order (a rolled-back validation skips an id).
  RETURN QUERY
  WITH s AS (
    SELECT x.id, x.entry_id, x.prev_hash, x.hash,
           lag(x.hash) OVER (ORDER BY x.id) AS link,
           core.entry_canonical(x.entry_id) AS canon
      FROM core.entry_seal x),
  bad AS (
    SELECT coalesce(
      (SELECT s.entry_id FROM s
        WHERE s.prev_hash IS DISTINCT FROM s.link
           OR s.hash IS DISTINCT FROM sha256(coalesce(s.prev_hash, ''::bytea) || s.canon)
        ORDER BY s.id LIMIT 1),
      (SELECT min(e.id) FROM core.entry e
        WHERE NOT EXISTS (SELECT 1 FROM core.entry_seal z WHERE z.entry_id = e.id))) AS id)
  SELECT 'ledger'::text, bad.id IS NULL, bad.id, h.id, h.hash
    FROM bad
    LEFT JOIN LATERAL (SELECT z.id, z.hash FROM core.entry_seal z ORDER BY z.id DESC LIMIT 1) h ON true;

  RETURN QUERY
  WITH a AS (
    SELECT x.id, x.prev_hash, x.hash,
           lag(x.hash) OVER (ORDER BY x.id) AS link,
           core.audit_canonical(x) AS canon
      FROM core.audit_log x),
  bad AS (
    SELECT (SELECT a.id FROM a
             WHERE a.prev_hash IS DISTINCT FROM a.link
                OR a.hash IS DISTINCT FROM sha256(coalesce(a.prev_hash, ''::bytea) || a.canon)
             ORDER BY a.id LIMIT 1) AS id)
  SELECT 'audit'::text, bad.id IS NULL, bad.id, h.id, h.hash
    FROM bad
    LEFT JOIN LATERAL (SELECT z.id, z.hash FROM core.audit_log z ORDER BY z.id DESC LIMIT 1) h ON true;
END
$$;

-- C12.12: Chain head = last seal id and its hash; `core.chain_head()` returns `(seal_id, hash)`.
CREATE FUNCTION core.chain_head(OUT seal_id bigint, OUT hash bytea)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me();
  SELECT s.id, s.hash INTO chain_head.seal_id, chain_head.hash
    FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1;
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
  -- C1.30: `core.check_request` step 1: no token → allow only `login`, `refresh`, `logout` (path from `request.path`).
  IF c ->> 'sub' IS NULL THEN
    IF p IN ('/rpc/login', '/rpc/refresh', '/rpc/logout') THEN
      RETURN;
    END IF;
    RAISE EXCEPTION USING ERRCODE = 'PT401', MESSAGE = 'Session ended, sign in again', HINT = 'SYNC-AUTH-03';
  END IF;

  -- C1.31: `core.check_request` step 2: read `request.jwt.claims`; load the session by `sid`; require session active, user active, user role = claim role; else `SYNC-AUTH-03`.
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

  -- C1.32: `core.check_request` step 3: session `must_change_password` → allow only `change_password` and `logout`; else `SYNC-AUTH-05`.
  IF s.must_change_password AND p IS DISTINCT FROM '/rpc/change_password' AND p IS DISTINCT FROM '/rpc/logout' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Change your password first', HINT = 'SYNC-AUTH-05';
  END IF;

  -- C1.33: `core.check_request` step 4: set `application_name` to `u:<user id>` for the transaction.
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

  -- C1.9: Locks are decided from `core.login_guard` only, never by counting `core.audit_log` rows.
  SELECT max(g.locked_until) INTO v_until
    FROM core.login_guard g
   WHERE g.email_lower = v_email AND g.ip IN (v_gip, '0.0.0.0'::inet) AND g.locked_until > now();
  -- C1.8: Attempts during a lock are refused and change no counter.
  IF v_until IS NOT NULL THEN
    v_msg := 'Locked after failed attempts, until ' || to_char(v_until AT TIME ZONE 'Africa/Casablanca', 'HH24:MI');
    PERFORM core.audit('security', 'login_locked', 'app_user', v_user.id::text, NULL, NULL,
                       'SYNC-AUTH-02 ' || v_msg, v_user.id, login.email, NULL);
    RETURN core.error_body('PT401', v_msg, 'SYNC-AUTH-02');
  END IF;

  -- C1.4: Unknown email and wrong password return the same code and message: `SYNC-AUTH-01`.
  -- Unknown, inactive and system users cost one bcrypt too, against a fixed salt.
  IF v_user.id IS NOT NULL AND v_user.active AND v_user.role <> 'system'
     AND v_user.password_hash LIKE '$2a$%' AND octet_length(login.password) <= 72 THEN
    v_ok := v_user.password_hash = ext.crypt(login.password, v_user.password_hash);
  ELSE
    PERFORM ext.crypt(coalesce(login.password, ''), '$2a$12$' || repeat('.', 22));
  END IF;

  IF NOT v_ok THEN
    -- C1.5: Failure counters live in `core.login_guard`: one row per (lower(email), IP) and one per email with IP `0.0.0.0`; each failure counts in both.
    INSERT INTO core.login_guard AS g (email_lower, ip, failures, window_start)
    VALUES (v_email, v_gip, 1, now()), (v_email, '0.0.0.0'::inet, 1, now())
    ON CONFLICT (email_lower, ip) DO UPDATE
       SET failures     = CASE WHEN g.window_start > now() - interval '15 minutes' THEN g.failures + 1 ELSE 1 END,
           window_start = CASE WHEN g.window_start > now() - interval '15 minutes' THEN g.window_start ELSE now() END;
    -- C1.6: Lock when the (email, IP) row reaches 5 failures within 15 minutes, or the email row reaches 20 failures within 15 minutes.
    -- C1.7: A lock locks the email for 15 minutes from the last counted failure; refusal `SYNC-AUTH-02`, whose message gives the end time.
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
    -- C1.12: `core.login` never raises on failure: it writes the audit row, sets `response.status` to 401 and returns the error body `{code, message, hint}` normally. GUARD: a raised error rolls back the function's own audit row.
    RETURN core.error_body('PT401', v_msg, v_code);
  END IF;

  -- C1.11: A successful sign-in deletes that email's `core.login_guard` rows.
  DELETE FROM core.login_guard g WHERE g.email_lower = v_email;

  -- C1.13: On success, if the request's `__Host-sync_rt` cookie matches an active session, that session is revoked with reason `superseded` before the new session is created; a cookie that matches nothing is ignored.
  UPDATE core.session s
     SET revoked_at = v_now, revoked_reason = 'superseded'
   WHERE s.refresh_hash = core.rt_cookie_hash() AND core.session_active(s)
  RETURNING s.id INTO v_old;

  -- C1.17: Refresh token: 32 random bytes in cookie `__Host-sync_rt`, `HttpOnly; Secure; SameSite=Strict; Path=/`; only its SHA-256 is stored, in `core.session.refresh_hash`.
  v_rt := ext.gen_random_bytes(32);
  -- C1.14: On success `core.login` creates a `core.session` row, returns the access token in the body and sets the refresh cookie.
  -- C1.21: `core.session.expires_at` = `created_at` + 10 hours.
  -- C1.41: A new user, or a user whose password the sysadmin reset, has `must_change_password = true`; the session copies the flag.
  INSERT INTO core.session (user_id, refresh_hash, created_at, last_refresh_at, expires_at,
                            must_change_password, ip, user_agent)
  VALUES (v_user.id, sha256(v_rt), v_now, v_now, v_now + interval '10 hours',
          v_user.must_change_password, v_ip, left(core.request_header('user-agent'), 200))
  RETURNING id INTO v_sid;
  PERFORM core.set_rt_cookie(v_rt, 36000);

  -- C1.43: Audited in category `security`: sign-in success, sign-in failure, lock, logout, password change, session revoked, refresh reuse.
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
  -- C1.22: `core.refresh` requires request header `Sync-Client: web` (read from `request.headers`); without it → refused (`SYNC-AUTH-04`).
  IF core.request_header('sync-client') IS DISTINCT FROM 'web' THEN
    RETURN core.error_body('PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04');
  END IF;
  v_h := core.rt_cookie_hash();

  -- C1.24: `core.refresh` loads the session row `FOR UPDATE`.
  SELECT x.* INTO s FROM core.session x WHERE x.refresh_hash = v_h FOR UPDATE;
  IF s.id IS NOT NULL THEN
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = s.user_id;
    -- C1.23: `core.refresh` reads the cookie and succeeds only while the session is active.
    IF NOT (core.session_active(s) AND u.active) THEN
      RETURN core.error_body('PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04');
    END IF;
    v_rt := ext.gen_random_bytes(32);
    -- C1.25: On success `core.refresh` rotates the refresh token: the old hash moves to `prev_refresh_hash`, `rotated_at` = now, new hash in `refresh_hash`, new cookie set, `last_refresh_at` = now, new access token returned.
    -- C1.44: Routine refreshes are not audited; `core.session.last_refresh_at` records them.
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
    -- C1.26: Grace: a token equal to `prev_refresh_hash` within 10 seconds of `rotated_at` gets a new access token for the same session, with no rotation and no cookie.
    IF core.session_active(s) AND u.active AND v_now <= s.rotated_at + interval '10 seconds' THEN
      RETURN json_build_object('access_token', core.access_token(u.id, u.role, s.id), 'expires_in', 600);
    END IF;
    -- C1.27: A token equal to `prev_refresh_hash` after the grace revokes the whole session (`refresh_reuse`) and returns 401 (`SYNC-AUTH-04`).
    -- C1.40: Revocation reasons `refresh_reuse` (C1.27) and `superseded` (C1.13).
    IF s.revoked_at IS NULL THEN
      UPDATE core.session x SET revoked_at = v_now, revoked_reason = 'refresh_reuse' WHERE x.id = s.id;
      PERFORM core.audit('security', 'refresh_reuse', 'session', s.id::text, NULL, NULL,
                         'SYNC-AUTH-04 Refresh refused (expired, idle, reused)', s.user_id, NULL, s.id);
    END IF;
  END IF;

  -- C1.28: Any other refresh refusal (expired, idle, unknown) returns 401 (`SYNC-AUTH-04`).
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
  -- C1.34: Revocation reason `logout`: `core.logout` revokes the current session.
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
  v_sid uuid := (current_setting('request.jwt.claims', true)::json ->> 'sid')::uuid;
  u     core.app_user;
  n     int;
BEGIN
  SELECT x.* INTO u FROM core.app_user x WHERE x.id = (core.me()).user_id FOR UPDATE;
  -- C1.42: `core.change_password(old, new)` requires the old password; the new one must differ from the old one.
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
  -- C1.35: Revocation reason `password_change`: a password change revokes the user's other sessions.
  n := core.sessions_revoke(u.id, 'password_change', v_sid);
  UPDATE core.session s SET must_change_password = false WHERE s.id = v_sid;
  PERFORM core.audit('security', 'password_change', 'app_user', u.id::text, NULL,
                     jsonb_build_object('sessions_revoked', n), NULL);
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

-- ---------------------------------------------------------------- users (sysadmin)

-- Locks the active sysadmin rows, then refuses when the user given is the only one left.
CREATE FUNCTION core.keep_one_sysadmin(user_id uuid) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM 1 FROM core.app_user u WHERE u.role = 'sysadmin' AND u.active FOR UPDATE;
  -- C2.5: At least one active sysadmin always exists (`SYNC-USR-02`).
  IF NOT EXISTS (SELECT 1 FROM core.app_user u
                  WHERE u.role = 'sysadmin' AND u.active AND u.id <> keep_one_sysadmin.user_id) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'At least one active sysadmin is required', HINT = 'SYNC-USR-02';
  END IF;
END
$$;

CREATE FUNCTION core.user_create(email text, full_name text, role core.app_role, temp_password text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_id  uuid;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('sysadmin');
    IF user_create.role = 'system' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'The system user can''t be changed', HINT = 'SYNC-USR-03';
    END IF;
    PERFORM core.password_check(user_create.temp_password, user_create.email);
    PERFORM set_config('sync.audited', 'on', true);
    INSERT INTO core.app_user AS u (email, full_name, role, password_hash, must_change_password)
    VALUES (btrim(user_create.email), user_create.full_name, user_create.role,
            core.password_hash(user_create.temp_password), true)
    ON CONFLICT ((lower(email))) DO NOTHING
    RETURNING u.id INTO v_id;
    IF v_id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
    END IF;
    -- C2.7: Two accounts held by one person are allowed; each user change is audited.
    PERFORM core.audit('admin', 'user_create', 'app_user', v_id::text, NULL,
                       jsonb_build_object('email', btrim(user_create.email), 'full_name', user_create.full_name,
                                          'role', user_create.role, 'must_change_password', true), NULL);
    RETURN to_json(v_id);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('user_create', 'app_user', NULL, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

CREATE FUNCTION core.user_set_role(id uuid, role core.app_role, reason text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me  uuid;
  u     core.app_user;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('sysadmin');
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = user_set_role.id FOR UPDATE;
    IF u.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such user';
    END IF;
    IF u.role = 'system' OR user_set_role.role = 'system' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'The system user can''t be changed', HINT = 'SYNC-USR-03';
    END IF;
    IF u.role = 'sysadmin' AND u.active AND user_set_role.role <> 'sysadmin' THEN
      PERFORM core.keep_one_sysadmin(u.id);
    END IF;
    -- C2.4: The sysadmin cannot change their own role or deactivate themselves (`SYNC-USR-01`).
    IF u.id = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'You can''t change your own role or deactivate yourself', HINT = 'SYNC-USR-01';
    END IF;
    -- C2.3: A role change and a deactivation need a reason (audited) and revoke all the user's sessions.
    IF coalesce(btrim(user_set_role.reason), '') = '' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    IF u.role = user_set_role.role THEN
      RETURN NULL;
    END IF;

    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.app_user x SET role = user_set_role.role WHERE x.id = u.id;
    -- C1.37: Revocation reason `role_change`: a role change revokes all the user's sessions.
    PERFORM core.sessions_revoke(u.id, 'role_change');
    PERFORM core.audit('admin', 'user_set_role', 'app_user', u.id::text,
                       jsonb_build_object('role', u.role), jsonb_build_object('role', user_set_role.role),
                       btrim(user_set_role.reason));
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('user_set_role', 'app_user', user_set_role.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

CREATE FUNCTION core.user_set_active(id uuid, active boolean, reason text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me  uuid;
  u     core.app_user;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('sysadmin');
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = user_set_active.id FOR UPDATE;
    IF u.id IS NULL OR user_set_active.active IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such user';
    END IF;
    IF u.role = 'system' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'The system user can''t be changed', HINT = 'SYNC-USR-03';
    END IF;
    IF NOT user_set_active.active AND u.role = 'sysadmin' AND u.active THEN
      PERFORM core.keep_one_sysadmin(u.id);
    END IF;
    IF u.id = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'You can''t change your own role or deactivate yourself', HINT = 'SYNC-USR-01';
    END IF;
    IF NOT user_set_active.active AND coalesce(btrim(user_set_active.reason), '') = '' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    IF u.active = user_set_active.active THEN
      RETURN NULL;
    END IF;

    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.app_user x SET active = user_set_active.active WHERE x.id = u.id;
    IF NOT user_set_active.active THEN
      -- C1.38: Revocation reason `deactivated`: a deactivation revokes all the user's sessions.
      PERFORM core.sessions_revoke(u.id, 'deactivated');
    END IF;
    PERFORM core.audit('admin', 'user_set_active', 'app_user', u.id::text,
                       jsonb_build_object('active', u.active), jsonb_build_object('active', user_set_active.active),
                       nullif(btrim(user_set_active.reason), ''));
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('user_set_active', 'app_user', user_set_active.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

CREATE FUNCTION core.user_reset_password(id uuid, temp_password text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  u     core.app_user;
  n     int;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('sysadmin');
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = user_reset_password.id FOR UPDATE;
    IF u.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such user';
    END IF;
    IF u.role = 'system' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'The system user can''t be changed', HINT = 'SYNC-USR-03';
    END IF;
    PERFORM core.password_check(user_reset_password.temp_password, u.email);

    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.app_user x
       SET password_hash = core.password_hash(user_reset_password.temp_password),
           must_change_password = true, password_changed_at = clock_timestamp()
     WHERE x.id = u.id;
    -- C1.36: Revocation reason `password_reset`: a reset by the sysadmin revokes all the user's sessions.
    n := core.sessions_revoke(u.id, 'password_reset');
    PERFORM core.audit('admin', 'user_reset_password', 'app_user', u.id::text, NULL,
                       jsonb_build_object('must_change_password', true, 'sessions_revoked', n), NULL);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('user_reset_password', 'app_user', user_reset_password.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

CREATE FUNCTION core.session_list(user_id uuid)
  RETURNS TABLE (id uuid, created_at timestamptz, last_refresh_at timestamptz, expires_at timestamptz,
                 revoked_at timestamptz, revoked_reason text, ip inet, user_agent text, active boolean)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('sysadmin');
  RETURN QUERY
  SELECT s.id, s.created_at, s.last_refresh_at, s.expires_at, s.revoked_at, s.revoked_reason,
         s.ip, s.user_agent, core.session_active(s)
    FROM core.session s
   WHERE s.user_id = session_list.user_id
   ORDER BY s.created_at DESC;
END
$$;

CREATE FUNCTION core.session_revoke(id uuid) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  s     core.session;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('sysadmin');
    SELECT x.* INTO s FROM core.session x WHERE x.id = session_revoke.id FOR UPDATE;
    IF s.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such session';
    END IF;
    IF NOT core.session_active(s) THEN
      RETURN NULL;
    END IF;
    -- C1.39: Revocation reason `admin`: the sysadmin revokes one session.
    UPDATE core.session x SET revoked_at = clock_timestamp(), revoked_reason = 'admin' WHERE x.id = s.id;
    PERFORM core.audit('security', 'session_revoke', 'session', s.id::text, NULL,
                       jsonb_build_object('user_id', s.user_id, 'revoked_reason', 'admin'), NULL);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('session_revoke', 'session', session_revoke.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.request_header(text) OWNER TO sync_engine;
ALTER FUNCTION core.request_ip() OWNER TO sync_engine;
ALTER FUNCTION core.error_body(text, text, text) OWNER TO sync_engine;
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
ALTER FUNCTION core.audit_canonical(core.audit_log) OWNER TO sync_engine;
ALTER FUNCTION core.audit(text, text, text, text, jsonb, jsonb, text, uuid, text, uuid) OWNER TO sync_engine;
ALTER FUNCTION core.refusal(text, text, text, text, text, text) OWNER TO sync_engine;
ALTER FUNCTION core.entry_canonical(bigint) OWNER TO sync_engine;
ALTER FUNCTION core.verify_integrity() OWNER TO sync_engine;
ALTER FUNCTION core.chain_head() OWNER TO sync_engine;
ALTER FUNCTION core.check_request() OWNER TO sync_engine;
ALTER FUNCTION core.login(text, text) OWNER TO sync_engine;
ALTER FUNCTION core.refresh() OWNER TO sync_engine;
ALTER FUNCTION core.logout() OWNER TO sync_engine;
ALTER FUNCTION core.change_password(text, text) OWNER TO sync_engine;
ALTER FUNCTION core.whoami() OWNER TO sync_engine;
ALTER FUNCTION core.keep_one_sysadmin(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.user_create(text, text, core.app_role, text) OWNER TO sync_engine;
ALTER FUNCTION core.user_set_role(uuid, core.app_role, text) OWNER TO sync_engine;
ALTER FUNCTION core.user_set_active(uuid, boolean, text) OWNER TO sync_engine;
ALTER FUNCTION core.user_reset_password(uuid, text) OWNER TO sync_engine;
ALTER FUNCTION core.session_list(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.session_revoke(uuid) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- Plugin write functions start with core.me(), audit through core.audit and record refusals (R.26, C11.3).
GRANT EXECUTE ON FUNCTION core.me(), core.me_as(core.app_role),
  core.audit(text, text, text, text, jsonb, jsonb, text, uuid, text, uuid),
  core.refusal(text, text, text, text, text, text)
  TO sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;

-- PostgREST runs the pre-request function as the request's role.
GRANT EXECUTE ON FUNCTION core.check_request() TO anon, accountant, finance_manager, auditor, sysadmin;

-- C1.45: `core.login(email, password)`: caller `anon`; returns `{access_token, expires_in, user}` or 401.
GRANT EXECUTE ON FUNCTION core.login(text, text) TO anon;
-- C1.46: `core.refresh()`: caller `anon` (cookie); returns `{access_token, expires_in}` or 401.
GRANT EXECUTE ON FUNCTION core.refresh() TO anon;
-- C1.47: `core.logout()`: caller `anon` (cookie) or any signed-in user; returns nothing.
GRANT EXECUTE ON FUNCTION core.logout() TO anon, accountant, finance_manager, auditor, sysadmin;
-- C1.48: `core.change_password(old, new)`: caller any signed-in user; returns nothing.
GRANT EXECUTE ON FUNCTION core.change_password(text, text) TO accountant, finance_manager, auditor, sysadmin;
-- C1.49: `core.whoami()`: caller any signed-in user; returns user, role, today, demo flag.
GRANT EXECUTE ON FUNCTION core.whoami() TO accountant, finance_manager, auditor, sysadmin;

-- C2.11: `core.user_create(email, full_name, role, temp_password)`: caller `sysadmin`; returns uuid.
GRANT EXECUTE ON FUNCTION core.user_create(text, text, core.app_role, text) TO sysadmin;
-- C2.12: `core.user_set_role(id, role, reason)`: caller `sysadmin`.
GRANT EXECUTE ON FUNCTION core.user_set_role(uuid, core.app_role, text) TO sysadmin;
-- C2.13: `core.user_set_active(id, active, reason)`: caller `sysadmin`.
GRANT EXECUTE ON FUNCTION core.user_set_active(uuid, boolean, text) TO sysadmin;
-- C2.14: `core.user_reset_password(id, temp_password)`: caller `sysadmin`.
GRANT EXECUTE ON FUNCTION core.user_reset_password(uuid, text) TO sysadmin;
-- C2.15: `core.session_list(user_id)` and `core.session_revoke(id)`: caller `sysadmin`.
GRANT EXECUTE ON FUNCTION core.session_list(uuid), core.session_revoke(uuid) TO sysadmin;

-- C12.17: `core.verify_integrity()`: caller `auditor`, `sync_ops`. `core.chain_head()`: caller `auditor` and every export caller.
GRANT EXECUTE ON FUNCTION core.verify_integrity() TO auditor, sync_ops;
GRANT EXECUTE ON FUNCTION core.chain_head() TO accountant, finance_manager, auditor, sysadmin;

-- dbmate records the migration in the same transaction, as the connecting superuser.
RESET ROLE;

-- migrate:down
