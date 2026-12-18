-- migrate:up

-- The first sysadmin of a new installation, made by `make admin`. Rules: docs/build/core/auth.md (C2).

SET LOCAL ROLE sync_owner;

-- C2.18 (no role holds EXECUTE: only the superuser connection of `make admin` calls it, so it has no caller to check)
CREATE FUNCTION core.sysadmin_bootstrap(email text, full_name text, temp_password text) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_sys uuid := (SELECT u.id FROM core.app_user u WHERE u.role = 'system');
  v_id  uuid;
BEGIN
  -- two runs at the same moment: the second waits, then sees the first one's sysadmin
  PERFORM pg_advisory_xact_lock(hashtext('sysadmin_bootstrap'));
  IF EXISTS (SELECT 1 FROM core.app_user u WHERE u.role = 'sysadmin' AND u.active) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'A sysadmin already exists; add users from the Users screen', HINT = 'SYNC-USR-04';
  END IF;
  IF coalesce(btrim(sysadmin_bootstrap.full_name), '') = '' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'A full name is required';
  END IF;
  -- C1.2, C1.3
  PERFORM core.password_check(sysadmin_bootstrap.temp_password, sysadmin_bootstrap.email);
  PERFORM set_config('sync.audited', 'on', true);
  -- C1.41
  INSERT INTO core.app_user AS u (email, full_name, role, password_hash, must_change_password)
  VALUES (btrim(sysadmin_bootstrap.email), btrim(sysadmin_bootstrap.full_name), 'sysadmin',
          core.password_hash(sysadmin_bootstrap.temp_password), true)
  ON CONFLICT ((lower(email))) DO NOTHING
  RETURNING u.id INTO v_id;
  IF v_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
  -- C2.7, C11.7 (the system user is the actor of an installation step)
  PERFORM core.audit('admin', 'sysadmin_bootstrap', 'app_user', v_id::text, NULL,
                     jsonb_build_object('email', btrim(sysadmin_bootstrap.email), 'full_name', btrim(sysadmin_bootstrap.full_name),
                                        'role', 'sysadmin', 'must_change_password', true),
                     NULL, v_sys);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

RESET ROLE;

ALTER FUNCTION core.sysadmin_bootstrap(text, text, text) OWNER TO sync_engine;
REVOKE ALL ON FUNCTION core.sysadmin_bootstrap(text, text, text) FROM PUBLIC;

-- migrate:down
