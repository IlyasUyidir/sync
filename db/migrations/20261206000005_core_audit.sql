-- migrate:up

-- Audit trail, refusals, audit of row changes. Rules: docs/build/core/audit.md.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

-- N.14
CREATE TABLE core.audit_log (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at           timestamptz NOT NULL DEFAULT clock_timestamp(),
  user_id      uuid REFERENCES core.app_user,
  user_email   text,
  role         core.app_role,
  session_id   uuid,
  ip           inet,
  category     text NOT NULL CHECK (category IN (
                 'security', 'admin', 'referential', 'rule', 'draft', 'ledger', 'period',
                 'plugin', 'export', 'refusal')),
  action       text NOT NULL,
  object_type  text,
  object_id    text,
  before       jsonb,
  after        jsonb,
  reason       text,
  prev_hash    bytea CHECK (length(prev_hash) = 32),
  hash         bytea NOT NULL CHECK (length(hash) = 32)
);
-- C12.19
CREATE UNIQUE INDEX audit_log_prev_hash_key ON core.audit_log (prev_hash) NULLS NOT DISTINCT;

CREATE INDEX audit_log_at_idx ON core.audit_log (at);
CREATE INDEX audit_log_user_idx ON core.audit_log (user_id);
CREATE INDEX audit_log_action_idx ON core.audit_log (action);
CREATE INDEX audit_log_category_idx ON core.audit_log (category);
CREATE INDEX audit_log_object_idx ON core.audit_log (object_type, object_id);

-- ---------------------------------------------------------------- grants

GRANT SELECT ON core.audit_log TO sync_engine, auditor, sysadmin;
GRANT INSERT ON core.audit_log TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.audit_log       ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- R.36
CREATE POLICY sync_engine_select ON core.audit_log FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.audit_log FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY auditor_select     ON core.audit_log FOR SELECT TO auditor USING (true);
CREATE POLICY sysadmin_select    ON core.audit_log FOR SELECT TO sysadmin
  USING (category IN ('security', 'admin'));

-- ---------------------------------------------------------------- triggers

-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.audit_log FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.audit_log FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- C11.6
-- Removes every key ending in `_hash` at any depth, in objects and inside arrays.
CREATE FUNCTION core.strip_hash(j jsonb) RETURNS jsonb
  LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF jsonb_typeof(j) = 'object' THEN
    RETURN (SELECT coalesce(jsonb_object_agg(e.key, core.strip_hash(e.value)), '{}')
              FROM jsonb_each(j) e WHERE e.key NOT LIKE '%\_hash');
  ELSIF jsonb_typeof(j) = 'array' THEN
    RETURN (SELECT coalesce(jsonb_agg(core.strip_hash(x.v) ORDER BY x.n), '[]')
              FROM jsonb_array_elements(j) WITH ORDINALITY x(v, n));
  END IF;
  RETURN j;
END
$$;

-- C11.4, C4.9, C3.2
-- Arguments: audit category, key column. Skipped while `sync.audited` is on (C11.5); a no-op update writes nothing.
CREATE FUNCTION core.audit_row() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  b jsonb;
  a jsonb;
  k text;
BEGIN
  IF current_setting('sync.audited', true) = 'on' THEN
    RETURN NULL;
  END IF;
  IF TG_OP <> 'INSERT' THEN
    b := core.strip_hash(to_jsonb(OLD));
  END IF;
  IF TG_OP <> 'DELETE' THEN
    a := core.strip_hash(to_jsonb(NEW));
  END IF;
  IF TG_OP = 'UPDATE' AND a = b THEN
    RETURN NULL;
  END IF;
  k := coalesce(a, b) ->> TG_ARGV[1];
  IF TG_TABLE_NAME = 'template' THEN
    k := k || '/' || (coalesce(a, b) ->> 'version');
  END IF;
  PERFORM core.audit(TG_ARGV[0], TG_TABLE_NAME || '_' || lower(TG_OP), TG_TABLE_NAME, k, b, a, NULL);
  RETURN NULL;
END
$$;

-- ---------------------------------------------------------------- audit trail

-- C12.7
CREATE FUNCTION core.audit_canonical(r core.audit_log) RETURNS bytea
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN convert_to(format('%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L|%L',
    (extract(epoch FROM r.at) * 1000000)::bigint, r.user_id, r.user_email, r.role, r.session_id, r.ip,
    r.category, r.action, r.object_type, r.object_id, r.before::text, r.after::text, r.reason), 'UTF8');

-- Arguments after reason name the actor; they are used only when the request carries no token
-- (sign-in, refresh, logout by cookie). With a token the actor is always the token's user.
CREATE FUNCTION core.audit(category text, action text, object_type text, object_id text,
                           before jsonb, after jsonb, reason text,
                           actor_id uuid DEFAULT NULL, actor_email text DEFAULT NULL,
                           actor_session uuid DEFAULT NULL)
  RETURNS bigint
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  c json := nullif(current_setting('request.jwt.claims', true), '')::json;
  r core.audit_log;
BEGIN
  -- C12.8, C12.9
  PERFORM pg_advisory_xact_lock(1, 2);
  IF c ->> 'sub' IS NOT NULL THEN
    r.user_id    := (c ->> 'sub')::uuid;
    r.session_id := (c ->> 'sid')::uuid;
  ELSE
    r.user_id    := audit.actor_id;
    r.session_id := audit.actor_session;
  END IF;
  SELECT u.email, u.role INTO r.user_email, r.role FROM core.app_user u WHERE u.id = r.user_id;
  IF r.user_id IS NULL THEN
    r.user_email := audit.actor_email;
  END IF;
  r.at          := clock_timestamp();
  r.ip          := core.request_ip();
  r.category    := audit.category;
  r.action      := audit.action;
  r.object_type := audit.object_type;
  r.object_id   := audit.object_id;
  r.reason      := audit.reason;
  -- C11.6
  r.before := core.strip_hash(audit.before);
  r.after  := core.strip_hash(audit.after);
  -- C12.3
  SELECT l.hash INTO r.prev_hash FROM core.audit_log l ORDER BY l.id DESC LIMIT 1;
  -- C12.1, C12.2 GUARD
  r.hash := sha256(coalesce(r.prev_hash, ''::bytea) || core.audit_canonical(r));
  -- C11.10
  INSERT INTO core.audit_log (at, user_id, user_email, role, session_id, ip, category, action,
                              object_type, object_id, before, after, reason, prev_hash, hash)
  VALUES (r.at, r.user_id, r.user_email, r.role, r.session_id, r.ip, r.category, r.action,
          r.object_type, r.object_id, r.before, r.after, r.reason, r.prev_hash, r.hash)
  RETURNING id INTO r.id;
  RETURN r.id;
END
$$;

-- Refusal of a sensitive function: one `refusal` row, the HTTP status, the error body.
-- Called from the function's exception handler, after its own work is undone.
CREATE FUNCTION core.refusal(fn text, object_type text, object_id text, state text, message text, hint text)
  RETURNS json
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM core.audit('refusal', refusal.fn, refusal.object_type, refusal.object_id, NULL, NULL,
                     refusal.hint || ' ' || refusal.message);
  RETURN core.error_body(refusal.state, refusal.message, refusal.hint);
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.strip_hash(jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.audit_row() OWNER TO sync_engine;
ALTER FUNCTION core.audit_canonical(core.audit_log) OWNER TO sync_engine;
ALTER FUNCTION core.audit(text, text, text, text, jsonb, jsonb, text, uuid, text, uuid) OWNER TO sync_engine;
ALTER FUNCTION core.refusal(text, text, text, text, text, text) OWNER TO sync_engine;

-- C11.4
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.app_user    FOR EACH ROW EXECUTE FUNCTION core.audit_row('admin', 'id');

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- Plugin write functions audit through core.audit and record refusals (R.26, C11.3).
GRANT EXECUTE ON FUNCTION
  core.audit(text, text, text, text, jsonb, jsonb, text, uuid, text, uuid),
  core.refusal(text, text, text, text, text, text)
  TO sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;

-- migrate:down
