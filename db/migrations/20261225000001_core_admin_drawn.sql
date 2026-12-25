-- migrate:up

-- What the auditor's and the administrator's screens draw: who came from where, the audit log action by action, the chains, the
-- nights of the jobs. It reads only.

SET LOCAL ROLE sync_owner;

-- F1.25 (`hours`: the last ones, by the server's clock)
CREATE OR REPLACE FUNCTION core.log_from(filters jsonb) RETURNS timestamptz
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN greatest(coalesce((log_from.filters ->> 'from')::date::timestamp AT TIME ZONE 'Africa/Casablanca', '-infinity'),
                  coalesce(now() - make_interval(hours => (log_from.filters ->> 'hours')::int), '-infinity'));

-- F1.18 (as the caller: the view is the administrator's; C2.9: a sign-in, or one that failed)
CREATE FUNCTION core.security_flows(filters jsonb DEFAULT '{}') RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH s AS (
    SELECT x.*, x.event = 'login_success' AS let_in FROM core.v_security_log x
     WHERE x.at >= core.log_from(security_flows.filters) AND x.at < core.log_to(security_flows.filters)
       AND (coalesce((security_flows.filters ->> 'suspicious')::boolean, false) IS FALSE OR x.suspicious)),
  f AS (
    SELECT host(s.ip) AS ip, lower(s.user_email) AS email, max(s.user_id::text)::uuid AS user_id, s.let_in, count(*) AS times, max(s.at) AS last_at, bool_or(s.suspicious) AS suspicious,
           max(s.at) FILTER (WHERE s.event = 'login_lock') + interval '15 minutes' AS locked_until
      FROM s WHERE s.event IN ('login_success', 'login_failure', 'login_lock', 'login_locked') GROUP BY host(s.ip), lower(s.user_email), s.let_in)
  SELECT json_build_object(
    'let_in', (SELECT coalesce(sum(f.times), 0) FROM f WHERE f.let_in), 'turned_away', (SELECT coalesce(sum(f.times), 0) FROM f WHERE NOT f.let_in),
    'suspicious', (SELECT count(*) FROM s WHERE s.suspicious),
    'flows', (SELECT coalesce(json_agg(json_build_object('ip', f.ip, 'email', f.email, 'user', (SELECT u.full_name FROM core.user_directory u WHERE u.id = f.user_id),
                                                         'let_in', f.let_in, 'times', f.times, 'last_at', f.last_at, 'suspicious', f.suspicious, 'locked_until', f.locked_until) ORDER BY f.last_at DESC), '[]')
                FROM f))
$$;

-- F1.27 (`categories`: several at once)
CREATE OR REPLACE FUNCTION core.audit_page(filters jsonb DEFAULT '{}', after bigint DEFAULT NULL, size int DEFAULT 100) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH r AS (
    SELECT x.* FROM core.audit_log x LEFT JOIN core.user_directory d ON d.id = x.user_id
     WHERE x.at >= core.log_from(audit_page.filters) AND x.at < core.log_to(audit_page.filters)
       AND (core.log_has(x.user_email, audit_page.filters ->> 'user') OR core.log_has(d.full_name, audit_page.filters ->> 'user'))
       AND (coalesce(audit_page.filters ->> 'category', '') = '' OR x.category = audit_page.filters ->> 'category')
       AND (coalesce(audit_page.filters ->> 'categories', '') = '' OR x.category = ANY (string_to_array(audit_page.filters ->> 'categories', ',')))
       AND core.log_has(replace(x.action, '_', ' '), replace(audit_page.filters ->> 'action', '_', ' '))
       AND core.log_has(replace(x.object_type, '_', ' '), replace(audit_page.filters ->> 'object_type', '_', ' '))
       AND (coalesce(btrim(audit_page.filters ->> 'object_id'), '') = '' OR lower(x.object_id) = lower(btrim(audit_page.filters ->> 'object_id')))
       AND (coalesce(audit_page.filters ->> 'id', '') = '' OR x.id = (audit_page.filters ->> 'id')::bigint)
       AND (audit_page.after IS NULL OR x.id < audit_page.after)
     ORDER BY x.id DESC LIMIT least(greatest(audit_page.size, 1), 5000) + 1),
  n AS (SELECT r.*, row_number() OVER (ORDER BY r.id DESC) AS n FROM r)
  SELECT json_build_object(
    'rows', (SELECT coalesce(json_agg(json_build_object('id', n.id, 'at', n.at, 'user', u.full_name, 'user_email', n.user_email, 'role', n.role, 'ip', host(n.ip), 'category', n.category, 'action', n.action,
                                                        'object_type', n.object_type, 'object_id', n.object_id, 'reason', n.reason, 'before', n.before, 'after', n.after) ORDER BY n.n), '[]')
               FROM n LEFT JOIN core.user_directory u ON u.id = n.user_id WHERE n.n <= least(greatest(audit_page.size, 1), 5000)),
    'next', (SELECT n.id FROM n WHERE n.n = least(greatest(audit_page.size, 1), 5000) AND EXISTS (SELECT 1 FROM n x WHERE x.n > n.n)))
$$;

-- F1.19 (as the caller, the rows core.audit_page() gives under the same filters): how many of each category whatever `categories`
-- says, and the last 400 of those it lets through, up to `upto`, oldest first
CREATE FUNCTION core.audit_strip(filters jsonb DEFAULT '{}', upto bigint DEFAULT NULL) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH a AS MATERIALIZED (
    SELECT x.id, x.category, x.action, coalesce(x.before, '{}') <> coalesce(x.after, '{}') AS moved FROM core.audit_log x LEFT JOIN core.user_directory d ON d.id = x.user_id
     WHERE x.at >= core.log_from(audit_strip.filters) AND x.at < core.log_to(audit_strip.filters)
       AND (core.log_has(x.user_email, audit_strip.filters ->> 'user') OR core.log_has(d.full_name, audit_strip.filters ->> 'user'))
       AND core.log_has(replace(x.action, '_', ' '), replace(audit_strip.filters ->> 'action', '_', ' '))
       AND core.log_has(replace(x.object_type, '_', ' '), replace(audit_strip.filters ->> 'object_type', '_', ' '))
       AND (coalesce(btrim(audit_strip.filters ->> 'object_id'), '') = '' OR lower(x.object_id) = lower(btrim(audit_strip.filters ->> 'object_id')))
       AND (coalesce(audit_strip.filters ->> 'id', '') = '' OR x.id = (audit_strip.filters ->> 'id')::bigint)),
  m AS (SELECT a.* FROM a WHERE coalesce(audit_strip.filters ->> 'categories', '') = '' OR a.category = ANY (string_to_array(audit_strip.filters ->> 'categories', ','))),
  b AS (SELECT m.* FROM m WHERE audit_strip.upto IS NULL OR m.id <= audit_strip.upto ORDER BY m.id DESC LIMIT 400)
  SELECT json_build_object(
    'counts', (SELECT coalesce(json_object_agg(c.category, c.n), '{}') FROM (SELECT a.category, count(*) AS n FROM a GROUP BY a.category) c),
    'bars', (SELECT coalesce(json_agg(json_build_array(b.id, b.category, b.action, b.moved) ORDER BY b.id), '[]') FROM b),
    'before', (SELECT max(m.id) FROM m WHERE m.id < (SELECT min(b.id) FROM b)),
    'after', (SELECT max(z.id) FROM (SELECT m.id FROM m WHERE m.id > (SELECT max(b.id) FROM b) ORDER BY m.id LIMIT 400) z))
$$;

-- F1.20 (each chain: how many links, its last one, and where a link that does not follow stands: an entry's, an audit row's; the
-- last check of the night, C12.15)
CREATE FUNCTION core.chains(bad_entry bigint DEFAULT NULL, bad_row bigint DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM core.me_as('auditor');
  RETURN json_build_object(
    'ledger', (SELECT json_build_object('links', count(*), 'head_id', max(s.id), 'head_hash', (SELECT encode(z.hash, 'hex') FROM core.entry_seal z ORDER BY z.id DESC LIMIT 1),
                                        'bad_at', count(*) FILTER (WHERE s.id <= (SELECT z.id FROM core.entry_seal z WHERE z.entry_id = chains.bad_entry))) FROM core.entry_seal s),
    'audit', (SELECT json_build_object('links', count(*), 'head_id', max(a.id), 'head_hash', (SELECT encode(z.hash, 'hex') FROM core.audit_log z ORDER BY z.id DESC LIMIT 1),
                                       'bad_at', count(*) FILTER (WHERE a.id <= chains.bad_row)) FROM core.audit_log a),
    'night', (SELECT json_build_object('ok', j.status = 'ok', 'at', j.finished_at, 'recent', j.finished_at > now() - interval '26 hours') FROM ops.job_run j
                WHERE j.job = 'integrity' AND j.status <> 'running' ORDER BY j.started_at DESC, j.id DESC LIMIT 1));
END
$$;

-- F1.22 (the last 14 days: the last run of each job a day, never its heads, C12.15; the backup and the restore test before them, to
-- say how old they are; `errors`: what the services wrote above a
-- notice in that time)
CREATE FUNCTION core.job_nights() RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_today date := (now() AT TIME ZONE 'Africa/Casablanca')::date;
BEGIN
  PERFORM core.me_as('sysadmin');
  RETURN json_build_object(
    'today', v_today,
    'runs', (SELECT coalesce(json_agg(json_build_object('job', x.job, 'day', x.day, 'status', x.status, 'size', x.detail -> 'size', 'error', x.detail ->> 'error', 'at', coalesce(x.finished_at, x.started_at)) ORDER BY x.day, x.job), '[]')
               FROM (SELECT DISTINCT ON (j.job, j.day) j.* FROM (SELECT r.*, (r.started_at AT TIME ZONE 'Africa/Casablanca')::date AS day FROM ops.job_run r WHERE r.job IN ('backup', 'integrity', 'restore_test')) j
                      WHERE j.day > v_today - 14 OR j.job IN ('backup', 'restore_test') AND j.day = (SELECT max((r.started_at AT TIME ZONE 'Africa/Casablanca')::date) FROM ops.job_run r
                                                                                                       WHERE r.job = j.job AND (r.started_at AT TIME ZONE 'Africa/Casablanca')::date <= v_today - 14)
                      ORDER BY j.job, j.day, j.started_at DESC, j.id DESC) x),
    'errors', (SELECT count(*) FROM ops.tech_log t WHERE t.level NOT IN ('debug', 'info') AND t.at > now() - interval '14 days'));
END
$$;

-- F1.29 (`errors`: every level above a notice)
CREATE OR REPLACE FUNCTION core.tech_page(filters jsonb DEFAULT '{}', after text DEFAULT NULL, size int DEFAULT 100) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH r AS (
    SELECT x.*, extract(epoch FROM x.at)::text || ' ' || x.id AS key FROM ops.v_tech_log x
     WHERE x.at >= core.log_from(tech_page.filters) AND x.at < core.log_to(tech_page.filters)
       AND (coalesce(tech_page.filters ->> 'source', '') = '' OR x.source = tech_page.filters ->> 'source') AND (coalesce(tech_page.filters ->> 'level', '') = '' OR x.level = tech_page.filters ->> 'level')
       AND (coalesce((tech_page.filters ->> 'errors')::boolean, false) IS FALSE OR x.level NOT IN ('debug', 'info'))
       AND (core.log_has(x.message, tech_page.filters ->> 'text') OR core.log_has(x.http_path, tech_page.filters ->> 'text') OR core.log_has(x.sqlstate, tech_page.filters ->> 'text'))
       AND (tech_page.after IS NULL OR (x.at, x.id) < (to_timestamp(split_part(tech_page.after, ' ', 1)::numeric), split_part(tech_page.after, ' ', 2)::bigint))
     ORDER BY x.at DESC, x.id DESC LIMIT least(greatest(tech_page.size, 1), 500) + 1),
  n AS (SELECT r.*, row_number() OVER (ORDER BY r.at DESC, r.id DESC) AS n FROM r)
  SELECT json_build_object(
    'rows', (SELECT coalesce(json_agg(json_build_object('id', n.id, 'at', n.at, 'source', n.source, 'level', n.level, 'message', n.message, 'http_method', n.http_method, 'http_path', n.http_path,
                                                        'http_status', n.http_status, 'duration_ms', n.duration_ms, 'user', u.full_name, 'ip', host(n.ip), 'sqlstate', n.sqlstate, 'db_role', n.db_role) ORDER BY n.n), '[]')
               FROM n LEFT JOIN core.user_directory u ON u.id = n.user_id WHERE n.n <= least(greatest(tech_page.size, 1), 500)),
    'next', (SELECT n.key FROM n WHERE n.n = least(greatest(tech_page.size, 1), 500) AND EXISTS (SELECT 1 FROM n x WHERE x.n > n.n)),
    -- F1.22
    'jobs', (SELECT coalesce(json_agg(json_build_object('job', j.job, 'status', j.status, 'started_at', j.started_at, 'finished_at', j.finished_at, 'last_ok_at', j.last_ok_at) ORDER BY j.job), '[]') FROM ops.v_job_last j))
$$;

RESET ROLE;

-- the engine reads the seals, the audit log and the runs (R.20)
ALTER FUNCTION core.chains(bigint, bigint) OWNER TO sync_engine;
ALTER FUNCTION core.job_nights() OWNER TO sync_engine;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION core.security_flows(jsonb), core.audit_strip(jsonb, bigint), core.chains(bigint, bigint), core.job_nights() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.security_flows(jsonb), core.job_nights() TO sysadmin;
GRANT EXECUTE ON FUNCTION core.audit_strip(jsonb, bigint) TO auditor, sysadmin;
GRANT EXECUTE ON FUNCTION core.chains(bigint, bigint) TO auditor;

-- migrate:down
