-- migrate:up

-- The sysadmin's count of failed sign-ins holds every failure the security log counts. Rules: docs/build/features/home.md.

SET LOCAL ROLE sync_home;

-- F9.6, F9.9, C2.9 (a failed sign-in is any of the three failure events, as in core.v_security_log)
CREATE OR REPLACE FUNCTION home.admin_summary() RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
  SET default_transaction_isolation = 'repeatable read'
AS $$
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_since timestamptz := now() - interval '24 hours';
  r       json;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'sysadmin' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;

  SELECT json_build_object(
           'since', v_since,
           'failed_sign_ins', (SELECT count(*) FROM core.v_security_log s
                                WHERE s.at > v_since AND s.event IN ('login_failure', 'login_lock', 'login_locked')),
           'locks',           (SELECT count(*) FROM core.v_security_log s WHERE s.at > v_since AND s.event = 'login_lock'),
           'suspicious',      (SELECT count(*) FROM core.v_security_log s WHERE s.at > v_since AND s.suspicious),
           'active_sessions', (SELECT count(*) FROM core.user_directory u, core.session_list(u.id) s WHERE s.active),
           'backup',       (SELECT json_build_object('status', j.status, 'finished_at', j.finished_at, 'last_ok_at', j.last_ok_at)
                              FROM ops.v_job_last j WHERE j.job = 'backup'),
           'restore_test', (SELECT json_build_object('status', j.status, 'finished_at', j.finished_at, 'last_ok_at', j.last_ok_at)
                              FROM ops.v_job_last j WHERE j.job = 'restore_test'),
           'integrity',    (SELECT json_build_object('ok', c.ok, 'checked_at', c.checked_at) FROM core.v_chain_status c))
    INTO r;
  RETURN r;
END
$$;

RESET ROLE;

-- migrate:down
