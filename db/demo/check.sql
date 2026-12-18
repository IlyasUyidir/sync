-- Run by load.sh over the superuser connection once a scenario is loaded: the facts every scenario keeps (C14-2, C14-3,
-- C14-4). A failure stops `make demo`.
\set ON_ERROR_STOP on
\set VERBOSITY terse
DO $$
DECLARE
  v text;
BEGIN
  IF (SELECT c.mode FROM core.company c) IS DISTINCT FROM 'demo' THEN
    RAISE EXCEPTION 'demo check: the company is not in demo mode';
  END IF;
  -- C14-2
  SELECT string_agg(e.journal_code || '-' || e.number, ', ') INTO v FROM core.entry e WHERE e.created_by = e.validated_by;
  IF v IS NOT NULL THEN RAISE EXCEPTION 'demo check: maker = checker on %', v; END IF;
  SELECT string_agg(e.id::text, ', ') INTO v FROM core.entry e WHERE NOT EXISTS (SELECT 1 FROM core.entry_seal z WHERE z.entry_id = e.id);
  IF v IS NOT NULL THEN RAISE EXCEPTION 'demo check: entries without a seal: %', v; END IF;
  -- C14-3
  SELECT string_agg(DISTINCT a.action, ', ') INTO v FROM core.audit_log a
   WHERE a.session_id IS NULL AND a.action NOT IN ('seed', 'demo_start', 'demo_set_today', 'sysadmin_bootstrap', 'login_failure', 'login_lock');
  IF v IS NOT NULL THEN RAISE EXCEPTION 'demo check: audit rows without a session: %', v; END IF;
  -- C14-4
  SELECT string_agg(u.email || ' ' || (SELECT count(*) FROM core.session s WHERE s.user_id = u.id), ', ') INTO v
    FROM core.app_user u WHERE u.role <> 'system'
     AND (u.must_change_password OR (SELECT count(*) FROM core.session s WHERE s.user_id = u.id) <> 1);
  IF v IS NOT NULL THEN RAISE EXCEPTION 'demo check: users not signed in once with their own password: %', v; END IF;
END
$$;
