-- migrate:up

-- What the Users, Security, Audit, Integrity and Technical logs screens show. Rules: docs/build/features/shell.md (F1.24 to F1.28).

SET LOCAL ROLE sync_owner;

-- F1.24
CREATE FUNCTION core.users_screen() RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_me uuid := core.me_as('sysadmin');
BEGIN
  RETURN (SELECT coalesce(json_agg(json_build_object(
            'id', u.id, 'email', u.email, 'full_name', u.full_name, 'role', u.role, 'active', u.active, 'must_change_password', u.must_change_password, 'me', u.id = v_me,
            'created_at', u.created_at, 'last_sign_in', s.last, 'sessions', s.live) ORDER BY u.active DESC, u.role, u.full_name), '[]')
            FROM core.app_user u
            CROSS JOIN LATERAL (SELECT max(x.created_at) AS last,
                                       coalesce(json_agg(json_build_object('id', x.id, 'created_at', x.created_at, 'last_refresh_at', x.last_refresh_at, 'ip', host(x.ip), 'user_agent', x.user_agent)
                                                         ORDER BY x.last_refresh_at DESC) FILTER (WHERE core.session_active(x)), '[]') AS live
                                  FROM core.session x WHERE x.user_id = u.id) s
           -- the system user signs in nowhere
           WHERE u.role <> 'system');
END
$$;

-- F1.25 (the days a filter names, in Casablanca, G3.2; `until`: an export's own time)
CREATE FUNCTION core.log_from(filters jsonb) RETURNS timestamptz
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN coalesce((log_from.filters ->> 'from')::date::timestamp AT TIME ZONE 'Africa/Casablanca', '-infinity');

CREATE FUNCTION core.log_to(filters jsonb) RETURNS timestamptz
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN least(coalesce(((log_to.filters ->> 'to')::date + 1)::timestamp AT TIME ZONE 'Africa/Casablanca', 'infinity'), coalesce((log_to.filters ->> 'until')::timestamptz, 'infinity'));

-- F1.25 (text that holds what is typed, letters as they are: no pattern)
CREATE FUNCTION core.log_has(held text, typed text) RETURNS boolean
  LANGUAGE sql IMMUTABLE
  SET search_path = core, pg_temp
  RETURN coalesce(btrim(log_has.typed), '') = '' OR coalesce(position(lower(btrim(log_has.typed)) IN lower(log_has.held)), 0) > 0;

-- F1.26 (as the caller: the view is the administrator's)
CREATE FUNCTION core.security_page(filters jsonb DEFAULT '{}', after text DEFAULT NULL, size int DEFAULT 100) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH r AS (
    SELECT x.*, extract(epoch FROM x.at)::text || ' ' || x.source || ' ' || x.id AS key FROM core.v_security_log x
     WHERE x.at >= core.log_from(security_page.filters) AND x.at < core.log_to(security_page.filters)
       AND core.log_has(x.user_email, security_page.filters ->> 'email') AND core.log_has(host(x.ip), security_page.filters ->> 'ip') AND core.log_has(replace(x.event, '_', ' '), security_page.filters ->> 'event')
       AND (coalesce((security_page.filters ->> 'suspicious')::boolean, false) IS FALSE OR x.suspicious)
       AND (security_page.after IS NULL
            OR (x.at, x.source, x.id) < (to_timestamp(split_part(security_page.after, ' ', 1)::numeric), split_part(security_page.after, ' ', 2), split_part(security_page.after, ' ', 3)::bigint))
     ORDER BY x.at DESC, x.source DESC, x.id DESC LIMIT least(greatest(security_page.size, 1), 5000) + 1),
  n AS (SELECT r.*, row_number() OVER (ORDER BY r.at DESC, r.source DESC, r.id DESC) AS n FROM r)
  SELECT json_build_object(
    'rows', (SELECT coalesce(json_agg(json_build_object('key', n.key, 'at', n.at, 'category', n.category, 'event', n.event, 'user_email', n.user_email, 'user', u.full_name, 'role', n.role, 'ip', host(n.ip),
                                                        'object_type', n.object_type, 'object_id', n.object_id, 'detail', n.detail, 'suspicious', n.suspicious) ORDER BY n.n), '[]')
               FROM n LEFT JOIN core.user_directory u ON u.id = n.user_id WHERE n.n <= least(greatest(security_page.size, 1), 5000)),
    'next', (SELECT n.key FROM n WHERE n.n = least(greatest(security_page.size, 1), 5000) AND EXISTS (SELECT 1 FROM n x WHERE x.n > n.n)))
$$;

-- F1.27 (as the caller: the auditor's policy gives every row, the administrator's those of security and admin)
CREATE FUNCTION core.audit_page(filters jsonb DEFAULT '{}', after bigint DEFAULT NULL, size int DEFAULT 100) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH r AS (
    SELECT x.* FROM core.audit_log x LEFT JOIN core.user_directory d ON d.id = x.user_id
     WHERE x.at >= core.log_from(audit_page.filters) AND x.at < core.log_to(audit_page.filters)
       AND (core.log_has(x.user_email, audit_page.filters ->> 'user') OR core.log_has(d.full_name, audit_page.filters ->> 'user'))
       AND (coalesce(audit_page.filters ->> 'category', '') = '' OR x.category = audit_page.filters ->> 'category')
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

-- F1.28 (where the Journal shows what an audit row or a seal is about; as the caller, a reader of the books)
CREATE FUNCTION core.entry_place(entry_id bigint DEFAULT NULL, seal_id bigint DEFAULT NULL, draft_id uuid DEFAULT NULL) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT coalesce(
    (SELECT json_build_object('row', 'e' || e.id, 'date', e.entry_date, 'ref', e.ref) FROM core.entry e
      WHERE e.id = coalesce(entry_place.entry_id, (SELECT s.entry_id FROM core.entry_seal s WHERE s.id = entry_place.seal_id)) OR e.draft_id = entry_place.draft_id LIMIT 1),
    (SELECT json_build_object('row', 'd' || d.id, 'date', d.entry_date, 'ref', d.piece_ref) FROM core.draft_entry d WHERE d.id = entry_place.draft_id AND d.status <> 'discarded'))
$$;

-- F1.29 (as the caller)
CREATE FUNCTION core.tech_page(filters jsonb DEFAULT '{}', after text DEFAULT NULL, size int DEFAULT 100) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH r AS (
    SELECT x.*, extract(epoch FROM x.at)::text || ' ' || x.id AS key FROM ops.v_tech_log x
     WHERE x.at >= core.log_from(tech_page.filters) AND x.at < core.log_to(tech_page.filters)
       AND (coalesce(tech_page.filters ->> 'source', '') = '' OR x.source = tech_page.filters ->> 'source') AND (coalesce(tech_page.filters ->> 'level', '') = '' OR x.level = tech_page.filters ->> 'level')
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

-- the engine reads users and sessions (R.20)
ALTER FUNCTION core.users_screen() OWNER TO sync_engine;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION core.users_screen(), core.log_from(jsonb), core.log_to(jsonb), core.log_has(text, text), core.security_page(jsonb, text, int), core.audit_page(jsonb, bigint, int),
  core.entry_place(bigint, bigint, uuid), core.tech_page(jsonb, text, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.log_from(jsonb), core.log_to(jsonb), core.log_has(text, text) TO auditor, sysadmin;
GRANT EXECUTE ON FUNCTION core.audit_page(jsonb, bigint, int) TO auditor, sysadmin;
GRANT EXECUTE ON FUNCTION core.users_screen(), core.security_page(jsonb, text, int), core.tech_page(jsonb, text, int) TO sysadmin;
GRANT EXECUTE ON FUNCTION core.entry_place(bigint, bigint, uuid) TO accountant, finance_manager, auditor;

-- migrate:down
