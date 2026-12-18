-- migrate:up

-- The demo date, moved only by the demo loader over the migrate connection. Rules: docs/build/platform/demo-data.md.

SET LOCAL ROLE sync_owner;

-- C14.19, C5.4, C5.5 (no role holds EXECUTE: only the superuser connection of the loader calls them)
CREATE FUNCTION core.demo_start(today date) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_old core.company;
BEGIN
  SELECT c.* INTO v_old FROM core.company c WHERE c.id = 1 FOR UPDATE;
  IF v_old.mode = 'demo' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already in demo mode; start again with make reset', HINT = 'SYNC-REF-08';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.company c SET mode = 'demo', demo_today = demo_start.today WHERE c.id = 1;
  PERFORM core.audit('admin', 'demo_start', 'company', '1', jsonb_build_object('mode', v_old.mode),
                     jsonb_build_object('mode', 'demo', 'demo_today', demo_start.today), NULL,
                     (SELECT u.id FROM core.app_user u WHERE u.role = 'system'));
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
END
$$;

-- C14.7, G3.5
CREATE FUNCTION core.demo_set_today(today date) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_old core.company;
BEGIN
  SELECT c.* INTO v_old FROM core.company c WHERE c.id = 1 FOR UPDATE;
  IF v_old.mode IS DISTINCT FROM 'demo' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Demo date only in demo mode', HINT = 'SYNC-REF-08';
  END IF;
  IF demo_set_today.today IS NULL OR demo_set_today.today < v_old.demo_today THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'The demo date only moves forward', HINT = 'SYNC-REF-08';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.company c SET demo_today = demo_set_today.today WHERE c.id = 1;
  PERFORM core.audit('admin', 'demo_set_today', 'company', '1', jsonb_build_object('demo_today', v_old.demo_today),
                     jsonb_build_object('demo_today', demo_set_today.today), NULL,
                     (SELECT u.id FROM core.app_user u WHERE u.role = 'system'));
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
END
$$;

RESET ROLE;

REVOKE ALL ON FUNCTION core.demo_start(date), core.demo_set_today(date) FROM PUBLIC;
-- the two functions above write their own audit row, as the system user (C11.3)
GRANT EXECUTE ON FUNCTION core.audit(text, text, text, text, jsonb, jsonb, text, uuid, text, uuid) TO sync_owner;

-- migrate:down
