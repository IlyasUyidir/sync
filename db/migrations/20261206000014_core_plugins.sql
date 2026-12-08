-- migrate:up

-- Plugin registry and the functions only plugins call. Rules: docs/build/PLUGINS.md.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

CREATE TABLE core.plugin (
  code            text PRIMARY KEY CHECK (code ~ '^[a-z]{2,8}$'),
  db_role         name NOT NULL UNIQUE,
  meta_key        text NOT NULL UNIQUE,
  reaction_order  smallint UNIQUE CHECK (reaction_order BETWEEN 10 AND 99)
);

CREATE TABLE core.draft_check (
  code    text PRIMARY KEY,
  plugin  text NOT NULL REFERENCES core.plugin,
  fn      regprocedure NOT NULL
);

CREATE TABLE core.close_check (
  code    text PRIMARY KEY,
  plugin  text NOT NULL REFERENCES core.plugin,
  fn      regprocedure NOT NULL,
  label   text NOT NULL
);

-- ---------------------------------------------------------------- grants

GRANT SELECT ON core.plugin, core.draft_check, core.close_check TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.plugin          ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.draft_check     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.close_check     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- P3.7
CREATE POLICY sync_owner_insert ON core.plugin FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select ON core.plugin      FOR SELECT TO sync_engine USING (true);

CREATE POLICY sync_engine_select ON core.draft_check FOR SELECT TO sync_engine USING (true);

CREATE POLICY sync_engine_select ON core.close_check FOR SELECT TO sync_engine USING (true);

-- ---------------------------------------------------------------- helpers

-- The meta key of the plugin whose role and secret are given; else SYNC-PERM-01.
CREATE FUNCTION core.plugin_meta_key(db_role name, secret bytea) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_key text;
BEGIN
  SELECT p.meta_key INTO v_key
    FROM core.plugin_secret s
    JOIN core.plugin p ON p.db_role = s.db_role
   WHERE s.db_role = plugin_meta_key.db_role AND s.secret = plugin_meta_key.secret;
  IF v_key IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  RETURN v_key;
END
$$;

-- ---------------------------------------------------------------- plugin proof

-- A plugin role proves who it is to core with its own secret, which row security lets only that
-- role read. Core uses the proof to find the plugin's meta key (draft_set_meta, draft_create_lines).
CREATE TABLE core.plugin_secret (
  db_role  name PRIMARY KEY,
  secret   bytea NOT NULL CHECK (length(secret) = 32)
);

ALTER TABLE core.plugin_secret ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

GRANT SELECT ON core.plugin_secret TO sync_engine,
  sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;

CREATE POLICY sync_engine_select ON core.plugin_secret FOR SELECT TO sync_engine USING (true);

DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep',
                           'sync_close', 'sync_home', 'sync_cmd'] LOOP
    EXECUTE format('CREATE POLICY %I ON core.plugin_secret FOR SELECT TO %I USING (db_role = %L)',
                   r || '_select', r, r);
  END LOOP;
END
$$;

-- ---------------------------------------------------------------- drafts from plugins

-- C7.22
-- `lines`: array of {account_no, party_id, label, tax_code, debit, credit}, numbered in array order;
-- `meta` is stored under the calling plugin's key. Runs as the plugin role, which reads its own proof.
CREATE FUNCTION core.draft_create_lines(journal text, date date, label text, piece_ref text, document_id uuid,
                                        lines jsonb, meta jsonb) RETURNS uuid
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s core.plugin_secret;
BEGIN
  SELECT x.* INTO v_s FROM core.plugin_secret x WHERE x.db_role = current_user;
  RETURN core.draft_lines_put(draft_create_lines.journal, draft_create_lines.date, draft_create_lines.label,
                              draft_create_lines.piece_ref, draft_create_lines.document_id,
                              draft_create_lines.lines, draft_create_lines.meta, v_s.db_role, v_s.secret);
END
$$;

CREATE FUNCTION core.draft_lines_put(journal text, date date, label text, piece_ref text, document_id uuid,
                                     lines jsonb, meta jsonb, db_role name, secret bytea) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_key text;
  v_me  uuid;
  v_id  uuid;
BEGIN
  v_me := core.me_as('accountant');
  v_key := core.plugin_meta_key(draft_lines_put.db_role, draft_lines_put.secret);
  IF jsonb_typeof(draft_lines_put.lines) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'lines must be a JSON array';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, document_id, meta, created_by)
  VALUES (draft_lines_put.journal, draft_lines_put.date, btrim(draft_lines_put.label),
          nullif(btrim(draft_lines_put.piece_ref), ''), draft_lines_put.document_id,
          CASE WHEN draft_lines_put.meta IS NULL OR draft_lines_put.meta = 'null'::jsonb THEN '{}'::jsonb
               ELSE jsonb_build_object(v_key, draft_lines_put.meta) END,
          v_me)
  RETURNING id INTO v_id;
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  SELECT v_id, x.n, x.l ->> 'account_no', (x.l ->> 'party_id')::uuid, x.l ->> 'label', x.l ->> 'tax_code',
         coalesce((x.l ->> 'debit')::numeric, 0), coalesce((x.l ->> 'credit')::numeric, 0)
    FROM jsonb_array_elements(draft_lines_put.lines) WITH ORDINALITY x(l, n);
  PERFORM core.audit('draft', 'draft_create', 'draft_entry', v_id::text, NULL, core.draft_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- C7.23
-- A null value removes the key. Runs as the plugin role, which reads its own proof.
CREATE FUNCTION core.draft_set_meta(draft_id uuid, value jsonb) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s core.plugin_secret;
BEGIN
  SELECT x.* INTO v_s FROM core.plugin_secret x WHERE x.db_role = current_user;
  PERFORM core.draft_meta_put(draft_set_meta.draft_id, draft_set_meta.value, v_s.db_role, v_s.secret);
END
$$;

-- The maker's own live draft only; the row trigger writes the audit row.
CREATE FUNCTION core.draft_meta_put(draft_id uuid, value jsonb, db_role name, secret bytea) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_key text;
  v_me  uuid;
  v_d   core.draft_entry;
BEGIN
  v_me := core.me_as('accountant');
  v_key := core.plugin_meta_key(draft_meta_put.db_role, draft_meta_put.secret);
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_meta_put.draft_id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  UPDATE core.draft_entry x
     SET meta = CASE WHEN draft_meta_put.value IS NULL OR draft_meta_put.value = 'null'::jsonb THEN x.meta - v_key
                     ELSE jsonb_set(x.meta, ARRAY[v_key], draft_meta_put.value) END
   WHERE x.id = v_d.id;
END
$$;

-- F8.13
-- year_id = the closed year; the draft opens the year that follows it. A rejected AN draft of that
-- year is discarded and built again; a draft or submitted one is refused.
CREATE FUNCTION core.draft_create_system(year_id int) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_y    core.fiscal_year;
  v_next core.fiscal_year;
  v_sys  uuid;
  v_old  core.draft_entry;
  v_id   uuid;
BEGIN
  v_me := core.me_as('finance_manager');
  SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = draft_create_system.year_id;
  IF v_y.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
  END IF;
  IF v_y.status <> 'closed' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  SELECT y.* INTO v_next FROM core.fiscal_year y WHERE y.starts_on = v_y.ends_on + 1;
  -- F8.13
  PERFORM pg_advisory_xact_lock(hashtext('an_draft:' || coalesce(v_next.id, 0)));
  IF v_next.id IS NULL OR v_next.status <> 'open' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'No open fiscal year for this date', HINT = 'SYNC-ECR-07';
  END IF;
  SELECT u.id INTO v_sys FROM core.app_user u WHERE u.role = 'system' ORDER BY u.created_at LIMIT 1;
  IF v_sys IS NULL THEN
    RAISE EXCEPTION 'the system user is missing';
  END IF;
  IF EXISTS (SELECT 1 FROM core.entry e WHERE e.journal_code = 'AN' AND e.fiscal_year_id = v_next.id) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;

  PERFORM set_config('sync.audited', 'on', true);
  FOR v_old IN SELECT x.* FROM core.draft_entry x
                WHERE x.journal_code = 'AN' AND x.status IN ('draft', 'submitted', 'rejected')
                  AND x.entry_date BETWEEN v_next.starts_on AND v_next.ends_on
                FOR UPDATE LOOP
    IF v_old.status <> 'rejected' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
    END IF;
    UPDATE core.draft_entry x
       SET status = 'discarded', discarded_by = v_me, discarded_at = clock_timestamp()
     WHERE x.id = v_old.id;
    PERFORM core.audit('draft', 'draft_discard', 'draft_entry', v_old.id::text,
                       jsonb_build_object('status', 'rejected'), jsonb_build_object('status', 'discarded'),
                       'Opening entries rebuilt');
  END LOOP;

  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, status, created_by)
  VALUES ('AN', v_next.starts_on, 'Opening entries ' || v_next.label, 'AN-' || v_next.label, 'draft', v_sys)
  RETURNING id INTO v_id;
  -- Classes 1 to 5: one line per account, or per party on collective accounts; then the result.
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, debit, credit)
  SELECT v_id, row_number() OVER (ORDER BY b.grp, b.account_no, b.party_name, b.party_id),
         b.account_no, b.party_id, greatest(b.bal, 0), greatest(-b.bal, 0)
    FROM (
      SELECT 1 AS grp, l.account_no, CASE WHEN a.needs_party THEN l.party_id END AS party_id,
             max(CASE WHEN a.needs_party THEN pa.name END) AS party_name, sum(l.debit - l.credit) AS bal
        FROM core.entry_line l
        JOIN core.entry e ON e.id = l.entry_id
        JOIN core.account a ON a.number = l.account_no
        LEFT JOIN core.party pa ON pa.id = l.party_id
       WHERE e.fiscal_year_id = v_y.id AND a.class BETWEEN 1 AND 5
       GROUP BY l.account_no, CASE WHEN a.needs_party THEN l.party_id END
      UNION ALL
      -- F8.12
      SELECT 2, '1181', NULL, NULL, sum(l.debit - l.credit)
        FROM core.entry_line l
        JOIN core.entry e ON e.id = l.entry_id
        JOIN core.account a ON a.number = l.account_no
       WHERE e.fiscal_year_id = v_y.id AND a.class IN (6, 7)) b
   WHERE b.bal <> 0;
  UPDATE core.draft_entry x SET status = 'submitted', submitted_at = clock_timestamp() WHERE x.id = v_id;
  PERFORM core.audit('draft', 'draft_create_system', 'draft_entry', v_id::text, NULL, core.draft_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- ---------------------------------------------------------------- owners and grants

-- P3.7
CREATE POLICY sync_owner_insert ON core.plugin_secret FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_owner_insert ON core.draft_check   FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_owner_insert ON core.close_check   FOR INSERT TO sync_owner WITH CHECK (true);

-- One secret per plugin owner role (N.15).
INSERT INTO core.plugin_secret (db_role, secret)
SELECT r, ext.gen_random_bytes(32)
  FROM unnest(ARRAY['sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep',
                    'sync_close', 'sync_home', 'sync_cmd']::name[]) r;

RESET ROLE;

ALTER FUNCTION core.plugin_meta_key(name, bytea) OWNER TO sync_engine;
ALTER FUNCTION core.draft_create_lines(text, date, text, text, uuid, jsonb, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_lines_put(text, date, text, text, uuid, jsonb, jsonb, name, bytea) OWNER TO sync_engine;
ALTER FUNCTION core.draft_set_meta(uuid, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_meta_put(uuid, jsonb, name, bytea) OWNER TO sync_engine;
ALTER FUNCTION core.draft_create_system(int) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- Plugin only (R.31): each plugin role reads its own proof and passes it on.
GRANT EXECUTE ON FUNCTION
  core.draft_create_lines(text, date, text, text, uuid, jsonb, jsonb),
  core.draft_lines_put(text, date, text, text, uuid, jsonb, jsonb, name, bytea),
  core.draft_set_meta(uuid, jsonb),
  core.draft_meta_put(uuid, jsonb, name, bytea)
  TO sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;
GRANT EXECUTE ON FUNCTION core.draft_create_system(int) TO sync_close;

-- migrate:down
