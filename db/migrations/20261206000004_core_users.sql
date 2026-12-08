-- migrate:up

-- User and session administration. Rules: docs/build/core/auth.md (C2).

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- users (sysadmin)

-- C2.17 GUARD
-- Locks the active sysadmin rows, then refuses when the user given is the only one left.
CREATE FUNCTION core.keep_one_sysadmin(user_id uuid) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM 1 FROM core.app_user u WHERE u.role = 'sysadmin' AND u.active FOR NO KEY UPDATE;
  -- C2.5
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
  v_aud text := current_setting('sync.audited', true);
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
    -- C2.7
    PERFORM core.audit('admin', 'user_create', 'app_user', v_id::text, NULL,
                       jsonb_build_object('email', btrim(user_create.email), 'full_name', user_create.full_name,
                                          'role', user_create.role, 'must_change_password', true), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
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
  v_aud text := current_setting('sync.audited', true);
  v_me  uuid;
  u     core.app_user;
  n     int;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('sysadmin');
    -- C2.5
    PERFORM pg_advisory_xact_lock(hashtext('sysadmins'));
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = user_set_role.id FOR NO KEY UPDATE;
    IF u.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such user';
    END IF;
    IF u.role = 'system' OR user_set_role.role = 'system' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'The system user can''t be changed', HINT = 'SYNC-USR-03';
    END IF;
    -- C2.4
    IF u.id = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'You can''t change your own role or deactivate yourself', HINT = 'SYNC-USR-01';
    END IF;
    IF u.role = 'sysadmin' AND u.active AND user_set_role.role <> 'sysadmin' THEN
      PERFORM core.keep_one_sysadmin(u.id);
    END IF;
    -- C2.3
    IF coalesce(btrim(user_set_role.reason), '') = '' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    IF u.role = user_set_role.role THEN
      RETURN NULL;
    END IF;

    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.app_user x SET role = user_set_role.role WHERE x.id = u.id;
    -- C1.37
    n := core.sessions_revoke(u.id, 'role_change');
    PERFORM core.audit('admin', 'user_set_role', 'app_user', u.id::text,
                       jsonb_build_object('role', u.role), jsonb_build_object('role', user_set_role.role, 'sessions_revoked', n),
                       btrim(user_set_role.reason));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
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
  v_aud text := current_setting('sync.audited', true);
  v_me  uuid;
  u     core.app_user;
  n     int;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('sysadmin');
    -- C2.5
    PERFORM pg_advisory_xact_lock(hashtext('sysadmins'));
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = user_set_active.id FOR NO KEY UPDATE;
    IF u.id IS NULL OR user_set_active.active IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such user';
    END IF;
    IF u.role = 'system' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'The system user can''t be changed', HINT = 'SYNC-USR-03';
    END IF;
    -- C2.4
    IF u.id = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'You can''t change your own role or deactivate yourself', HINT = 'SYNC-USR-01';
    END IF;
    IF NOT user_set_active.active AND u.role = 'sysadmin' AND u.active THEN
      PERFORM core.keep_one_sysadmin(u.id);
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
      -- C1.38
      n := core.sessions_revoke(u.id, 'deactivated');
    END IF;
    PERFORM core.audit('admin', 'user_set_active', 'app_user', u.id::text,
                       jsonb_build_object('active', u.active),
                       jsonb_strip_nulls(jsonb_build_object('active', user_set_active.active, 'sessions_revoked', n)),
                       nullif(btrim(user_set_active.reason), ''));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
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
  v_aud text := current_setting('sync.audited', true);
  u     core.app_user;
  n     int;
  v_st  text;
  v_msg text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('sysadmin');
    SELECT x.* INTO u FROM core.app_user x WHERE x.id = user_reset_password.id FOR NO KEY UPDATE;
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
    -- C1.36
    n := core.sessions_revoke(u.id, 'password_reset');
    PERFORM core.audit('admin', 'user_reset_password', 'app_user', u.id::text, NULL,
                       jsonb_build_object('must_change_password', true, 'sessions_revoked', n), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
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
    IF s.revoked_at IS NOT NULL THEN
      RETURN NULL;
    END IF;
    -- C1.39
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

ALTER FUNCTION core.keep_one_sysadmin(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.user_create(text, text, core.app_role, text) OWNER TO sync_engine;
ALTER FUNCTION core.user_set_role(uuid, core.app_role, text) OWNER TO sync_engine;
ALTER FUNCTION core.user_set_active(uuid, boolean, text) OWNER TO sync_engine;
ALTER FUNCTION core.user_reset_password(uuid, text) OWNER TO sync_engine;
ALTER FUNCTION core.session_list(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.session_revoke(uuid) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- C2.11
GRANT EXECUTE ON FUNCTION core.user_create(text, text, core.app_role, text) TO sysadmin;

-- C2.12
GRANT EXECUTE ON FUNCTION core.user_set_role(uuid, core.app_role, text) TO sysadmin;

-- C2.13
GRANT EXECUTE ON FUNCTION core.user_set_active(uuid, boolean, text) TO sysadmin;

-- C2.14
GRANT EXECUTE ON FUNCTION core.user_reset_password(uuid, text) TO sysadmin;

-- C2.15
GRANT EXECUTE ON FUNCTION core.session_list(uuid), core.session_revoke(uuid) TO sysadmin;

-- migrate:down
