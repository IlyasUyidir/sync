-- migrate:up

-- Technical logs, job runs and the views the Sysadmin reads. Rules: docs/build/platform/operations.md,
-- C2.8 and C12.15. Only the jobs service (sync_ops) writes here; nobody writes through the API (P6.11).

CREATE SCHEMA ops AUTHORIZATION sync_owner;
SET LOCAL ROLE sync_owner;

GRANT USAGE ON SCHEMA ops TO sync_engine, sync_ops, sysadmin;

-- ---------------------------------------------------------------- tables

-- P6.3, P6.4, P6.5
CREATE TABLE ops.tech_log (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at           timestamptz NOT NULL,
  source       text NOT NULL CHECK (source IN ('caddy', 'postgres', 'jobs')),
  level        text NOT NULL,
  message      text NOT NULL CHECK (length(message) <= 2000),
  http_method  text,
  -- P6.4
  http_path    text CHECK (strpos(http_path, '?') = 0),
  http_status  smallint,
  duration_ms  int,
  user_id      uuid,
  ip           inet,
  sqlstate     text,
  db_role      text
);

CREATE INDEX tech_log_at_idx ON ops.tech_log (at);
CREATE INDEX tech_log_source_level_idx ON ops.tech_log (source, level);

-- P6.6
CREATE TABLE ops.log_cursor (
  file    text PRIMARY KEY,
  inode   bigint NOT NULL,
  "offset"  bigint NOT NULL CHECK ("offset" >= 0)
);

-- P6.2, C12.15
-- Chain heads go under the key `heads`, which the Sysadmin's views leave out.
CREATE TABLE ops.job_run (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  job          text NOT NULL CHECK (job IN ('backup', 'restore_test', 'integrity', 'log_ingest', 'purge')),
  started_at   timestamptz NOT NULL DEFAULT clock_timestamp(),
  finished_at  timestamptz,
  status       text NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'ok', 'failed')),
  detail       jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(detail) = 'object'),
  CHECK ((status = 'running') = (finished_at IS NULL))
);

CREATE INDEX job_run_job_idx ON ops.job_run (job, started_at DESC);

-- ---------------------------------------------------------------- grants and row security

-- P6.10
GRANT SELECT, INSERT ON ops.tech_log TO sync_ops;
GRANT SELECT, INSERT, UPDATE ON ops.log_cursor TO sync_ops;
GRANT SELECT, INSERT ON ops.job_run TO sync_ops;
GRANT UPDATE (finished_at, status, detail) ON ops.job_run TO sync_ops;
-- C2.8, P6.8
-- core.v_security_log and ops.purge() run as sync_engine.
GRANT SELECT, DELETE ON ops.tech_log TO sync_engine;

ALTER TABLE ops.tech_log   ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE ops.log_cursor ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE ops.job_run    ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

CREATE POLICY sync_ops_select ON ops.tech_log FOR SELECT TO sync_ops USING (true);
CREATE POLICY sync_ops_insert ON ops.tech_log FOR INSERT TO sync_ops WITH CHECK (true);
CREATE POLICY sync_owner_select ON ops.tech_log FOR SELECT TO sync_owner USING (true);
CREATE POLICY sync_engine_select ON ops.tech_log FOR SELECT TO sync_engine USING (true);
-- P6.8
CREATE POLICY sync_engine_delete ON ops.tech_log FOR DELETE TO sync_engine USING (at < now() - interval '90 days');

CREATE POLICY sync_ops_select ON ops.log_cursor FOR SELECT TO sync_ops USING (true);
CREATE POLICY sync_ops_insert ON ops.log_cursor FOR INSERT TO sync_ops WITH CHECK (true);
CREATE POLICY sync_ops_update ON ops.log_cursor FOR UPDATE TO sync_ops USING (true) WITH CHECK (true);

CREATE POLICY sync_ops_select ON ops.job_run FOR SELECT TO sync_ops USING (true);
CREATE POLICY sync_ops_insert ON ops.job_run FOR INSERT TO sync_ops WITH CHECK (true);
CREATE POLICY sync_ops_update ON ops.job_run FOR UPDATE TO sync_ops USING (true) WITH CHECK (true);
CREATE POLICY sync_owner_select ON ops.job_run FOR SELECT TO sync_owner USING (true);

-- ---------------------------------------------------------------- views, read by sysadmin only (R.41)

-- P6.11
CREATE VIEW ops.v_tech_log AS
  SELECT t.id, t.at, t.source, t.level, t.message, t.http_method, t.http_path, t.http_status, t.duration_ms,
         t.user_id, t.ip, t.sqlstate, t.db_role
    FROM ops.tech_log t;

-- P6.11
-- The last run of each job, with the end of its last good run.
CREATE VIEW ops.v_job_last AS
  SELECT DISTINCT ON (j.job) j.job, j.started_at, j.finished_at, j.status, j.detail - 'heads' AS detail,
         (SELECT max(o.finished_at) FROM ops.job_run o WHERE o.job = j.job AND o.status = 'ok') AS last_ok_at
    FROM ops.job_run j
   ORDER BY j.job, j.started_at DESC, j.id DESC;

-- C12.15
-- Ok or broken, and when; nothing of the chains themselves.
CREATE VIEW core.v_chain_status AS
  SELECT j.status = 'ok' AS ok, j.finished_at AS checked_at
    FROM ops.job_run j
   WHERE j.job = 'integrity' AND j.status <> 'running'
   ORDER BY j.started_at DESC, j.id DESC
   LIMIT 1;

-- C2.8, C2.9
-- Sign-in failures: rows of login_failure, login_lock and login_locked. A failure is suspicious when it is
-- the third or later within 15 minutes for its email or its IP.
CREATE VIEW core.v_security_log AS
  WITH a AS (
    SELECT l.*, l.action IN ('login_failure', 'login_lock', 'login_locked') AS failure
      FROM core.audit_log l
     WHERE l.category IN ('security', 'admin')
  ), f AS (
    SELECT a.id,
           count(*) OVER (PARTITION BY lower(a.user_email) ORDER BY a.at RANGE BETWEEN interval '15 minutes' PRECEDING AND CURRENT ROW) AS by_email,
           count(*) OVER (PARTITION BY a.ip ORDER BY a.at RANGE BETWEEN interval '15 minutes' PRECEDING AND CURRENT ROW) AS by_ip
      FROM a WHERE a.failure
  )
  SELECT 'audit'::text AS source, a.id, a.at, a.category, a.action AS event, a.user_id, a.user_email, a.role::text AS role,
         a.session_id, a.ip, a.object_type, a.object_id, a.reason AS detail,
         coalesce(f.by_email >= 3 OR (a.ip IS NOT NULL AND f.by_ip >= 3), false) OR a.action = 'refresh_reuse' AS suspicious
    FROM a LEFT JOIN f ON f.id = a.id
  UNION ALL
  SELECT 'tech', t.id, t.at, 'security', 'permission_denied', t.user_id, u.email, t.db_role,
         NULL, t.ip, NULL, NULL, t.message, true
    FROM ops.tech_log t
    LEFT JOIN core.app_user u ON u.id = t.user_id
   WHERE t.sqlstate = '42501';

-- ---------------------------------------------------------------- purge

-- P6.8, P6.9
-- Technical logs and ended sessions after 90 days, finished sign-in guards after a day; never audit rows.
-- Returns the counts, for the job's detail.
CREATE FUNCTION ops.purge() RETURNS jsonb
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = ops, pg_temp
AS $$
DECLARE
  n_log     bigint;
  n_session bigint;
  n_guard   bigint;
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
  RETURN jsonb_build_object('tech_log', n_log, 'sessions', n_session, 'login_guard', n_guard);
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER VIEW core.v_security_log OWNER TO sync_engine;
ALTER FUNCTION ops.purge() OWNER TO sync_engine;

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA ops FROM PUBLIC;

GRANT SELECT ON ops.v_tech_log, ops.v_job_last, core.v_chain_status, core.v_security_log TO sysadmin;
GRANT EXECUTE ON FUNCTION ops.purge() TO sync_ops;

-- migrate:down
