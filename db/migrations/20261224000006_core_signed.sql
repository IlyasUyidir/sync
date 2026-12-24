-- migrate:up

-- Who did something in the books, and on which day of theirs: read from the audit trail for a plugin's screen. It reads only.

SET LOCAL ROLE sync_owner;

-- Who did an action to an object last, and on which day of the books (G3.1): in a demo, the demo date of that moment.
CREATE FUNCTION core.signed(action text, object_type text, object_id text) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_a core.audit_log;
BEGIN
  IF (SELECT m.role FROM core.me() m) NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  SELECT a.* INTO v_a FROM core.audit_log a
   WHERE a.action = signed.action AND a.object_type = signed.object_type AND a.object_id = signed.object_id ORDER BY a.id DESC LIMIT 1;
  IF v_a.id IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN json_build_object('by', (SELECT u.full_name FROM core.app_user u WHERE u.id = v_a.user_id),
    'on', coalesce((SELECT (d.after ->> 'demo_today')::date FROM core.audit_log d WHERE d.action IN ('demo_start', 'demo_set_today') AND d.id < v_a.id ORDER BY d.id DESC LIMIT 1),
                   (v_a.at AT TIME ZONE 'Africa/Casablanca')::date));
END
$$;

RESET ROLE;

-- the engine reads the audit trail and the users (R.20)
ALTER FUNCTION core.signed(text, text, text) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON FUNCTION core.signed(text, text, text) FROM PUBLIC;

-- migrate:down
