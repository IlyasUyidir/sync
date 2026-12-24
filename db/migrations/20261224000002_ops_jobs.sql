-- migrate:up

-- The log ingest writes a run every minute: the purge keeps a week of them, and every run of the other jobs.
-- Rules: docs/build/platform/operations.md.

-- P6.8
GRANT SELECT, DELETE ON ops.job_run TO sync_engine;
CREATE POLICY sync_engine_select ON ops.job_run FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_delete ON ops.job_run FOR DELETE TO sync_engine
  USING (job = 'log_ingest' AND started_at < now() - interval '7 days');

-- P6.8, P6.9
CREATE OR REPLACE FUNCTION ops.purge() RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = ops, pg_temp
AS $$
DECLARE
  n_log     bigint;
  n_session bigint;
  n_guard   bigint;
  n_run     bigint;
BEGIN
  DELETE FROM ops.tech_log t WHERE t.at < now() - interval '90 days';
  GET DIAGNOSTICS n_log = ROW_COUNT;
  DELETE FROM core.session s
   WHERE (s.revoked_at IS NOT NULL AND s.revoked_at < now() - interval '90 days')
      OR (s.revoked_at IS NULL AND s.expires_at < now() - interval '90 days');
  GET DIAGNOSTICS n_session = ROW_COUNT;
  DELETE FROM core.login_guard g
   WHERE g.window_start < now() - interval '1 day' - interval '15 minutes'
     AND coalesce(g.locked_until, '-infinity') < now() - interval '1 day';
  GET DIAGNOSTICS n_guard = ROW_COUNT;
  DELETE FROM ops.job_run j WHERE j.job = 'log_ingest' AND j.started_at < now() - interval '7 days';
  GET DIAGNOSTICS n_run = ROW_COUNT;
  RETURN jsonb_build_object('tech_log', n_log, 'sessions', n_session, 'login_guard', n_guard, 'log_ingest', n_run);
END
$$;

-- migrate:down
