-- migrate:up

-- Ledger: tables, walls, validation, reversal, period close. Rules: docs/build/core/ledger.md.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

CREATE TABLE core.journal_counter (
  fiscal_year_id  int NOT NULL REFERENCES core.fiscal_year,
  journal_code    text NOT NULL REFERENCES core.journal,
  last_number     int NOT NULL DEFAULT 0 CHECK (last_number >= 0),
  PRIMARY KEY (fiscal_year_id, journal_code)
);

-- C9.6
CREATE TABLE core.entry (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  fiscal_year_id     int NOT NULL REFERENCES core.fiscal_year,
  journal_code       text NOT NULL REFERENCES core.journal,
  number             int NOT NULL CHECK (number >= 1),
  -- C8.22 (lpad cuts a longer number: 10000 stays whole)
  ref                text GENERATED ALWAYS AS (journal_code || '-' || CASE WHEN number < 10000 THEN lpad(number::text, 4, '0') ELSE number::text END) STORED,
  entry_date         date NOT NULL,
  label              text NOT NULL,
  piece_ref          text NOT NULL,
  document_id        uuid REFERENCES core.document,
  -- C9.7
  reverses_entry_id  bigint UNIQUE REFERENCES core.entry,
  draft_id           uuid NOT NULL UNIQUE REFERENCES core.draft_entry,
  template_code      text,
  template_version   int,
  meta               jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(meta) = 'object'),
  created_by         uuid NOT NULL REFERENCES core.app_user,
  validated_by       uuid NOT NULL REFERENCES core.app_user,
  validated_at       timestamptz NOT NULL,
  UNIQUE (fiscal_year_id, journal_code, number),
  FOREIGN KEY (template_code, template_version) REFERENCES core.template,
  -- C8.24
  CHECK (created_by <> validated_by),
  CHECK (reverses_entry_id IS NULL OR reverses_entry_id <> id)
);

CREATE TABLE core.entry_line (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  entry_id    bigint NOT NULL REFERENCES core.entry,
  -- C7.7
  line_no     smallint NOT NULL CHECK (line_no BETWEEN 1 AND 500),
  account_no  text NOT NULL REFERENCES core.account,
  party_id    uuid REFERENCES core.party,
  label       text,
  tax_code    text REFERENCES core.tva_code,
  debit       numeric(14,2) NOT NULL DEFAULT 0,
  credit      numeric(14,2) NOT NULL DEFAULT 0,
  CHECK (debit >= 0 AND credit >= 0 AND ((debit = 0) <> (credit = 0))),
  UNIQUE (entry_id, line_no)
);

CREATE TABLE core.entry_seal (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  entry_id   bigint NOT NULL UNIQUE REFERENCES core.entry,
  prev_hash  bytea CHECK (length(prev_hash) = 32),
  hash       bytea NOT NULL CHECK (length(hash) = 32),
  sealed_at  timestamptz NOT NULL DEFAULT clock_timestamp()
);
-- C12.19
CREATE UNIQUE INDEX entry_seal_prev_hash_key ON core.entry_seal (prev_hash) NULLS NOT DISTINCT;

-- C13.14
CREATE INDEX entry_line_account_idx ON core.entry_line (account_no);
CREATE INDEX entry_line_party_idx ON core.entry_line (party_id);
CREATE INDEX entry_line_entry_idx ON core.entry_line (entry_id);
CREATE INDEX entry_date_idx ON core.entry (entry_date);
CREATE INDEX entry_journal_idx ON core.entry (journal_code);
CREATE INDEX entry_year_date_idx ON core.entry (fiscal_year_id, entry_date);

-- Drafts and entries point at each other; the draft side is added once core.entry exists.
ALTER TABLE core.draft_entry
  ADD FOREIGN KEY (reverses_entry_id) REFERENCES core.entry,
  ADD FOREIGN KEY (posted_entry_id) REFERENCES core.entry;

-- C9.8
CREATE UNIQUE INDEX draft_entry_live_reversal ON core.draft_entry (reverses_entry_id)
  WHERE reverses_entry_id IS NOT NULL AND status IN ('draft', 'submitted', 'rejected');

-- ---------------------------------------------------------------- grants

GRANT SELECT, INSERT, UPDATE ON core.journal_counter TO sync_engine;
GRANT SELECT ON core.entry, core.entry_line, core.entry_seal TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT ON core.entry, core.entry_line, core.entry_seal TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.journal_counter ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.entry           ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.entry_line      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.entry_seal      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

CREATE POLICY sync_engine_select ON core.journal_counter FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.journal_counter FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.journal_counter FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);

-- R.32
CREATE POLICY sync_engine_select     ON core.entry FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.entry FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.entry FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.entry FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.entry FOR SELECT TO auditor USING (true);

CREATE POLICY sync_engine_select     ON core.entry_line FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.entry_line FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.entry_line FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.entry_line FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.entry_line FOR SELECT TO auditor USING (true);

CREATE POLICY sync_engine_select     ON core.entry_seal FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.entry_seal FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.entry_seal FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.entry_seal FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.entry_seal FOR SELECT TO auditor USING (true);

-- ---------------------------------------------------------------- helpers

-- An entry with its lines, for audit rows.
CREATE FUNCTION core.entry_json(id bigint) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT to_jsonb(e) || jsonb_build_object('lines', coalesce(
            (SELECT jsonb_agg(to_jsonb(l) - 'entry_id' ORDER BY l.line_no)
               FROM core.entry_line l WHERE l.entry_id = e.id), '[]'::jsonb))
            FROM core.entry e WHERE e.id = entry_json.id);

-- ---------------------------------------------------------------- triggers

-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.entry FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.entry FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.entry_line FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.entry_line FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.entry_seal FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.entry_seal FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- C8.28, C10.6
CREATE FUNCTION core.t_entry_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
DECLARE
  p core.period;
  y core.fiscal_year;
  first_open int;
BEGIN
  IF NEW.entry_date > core.today() THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Date is after today', HINT = 'SYNC-ECR-08';
  END IF;
  SELECT x.* INTO p FROM core.period x WHERE NEW.entry_date BETWEEN x.starts_on AND x.ends_on;
  SELECT f.* INTO y FROM core.fiscal_year f WHERE f.id = p.fiscal_year_id;
  IF p.id IS NULL OR y.status <> 'open' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'No open fiscal year for this date', HINT = 'SYNC-ECR-07';
  END IF;
  IF p.status <> 'open' THEN
    SELECT x.id INTO first_open FROM core.period x
     WHERE x.fiscal_year_id = y.id AND x.status = 'open' ORDER BY x.starts_on LIMIT 1;
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = format('Month %s is closed; date it in %s', core.fmt_period(p.id),
                       coalesce(core.fmt_period(first_open), 'the next fiscal year')),
      HINT = 'SYNC-ECR-06';
  END IF;
  IF NEW.fiscal_year_id <> y.id THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'No open fiscal year for this date', HINT = 'SYNC-ECR-07';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_insert BEFORE INSERT ON core.entry FOR EACH ROW EXECUTE FUNCTION core.t_entry_insert();

-- C8.29
CREATE FUNCTION core.t_entry_line_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF NOT core.is_postable(NEW.account_no) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Account %s can''t take entries (inactive or has sub-accounts)', NEW.account_no),
      HINT = 'SYNC-ECR-03';
  END IF;
  IF NEW.party_id IS NULL
     AND EXISTS (SELECT 1 FROM core.account a WHERE a.number = NEW.account_no AND a.needs_party) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Account %s needs a customer or supplier', NEW.account_no), HINT = 'SYNC-ECR-04';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_insert BEFORE INSERT ON core.entry_line FOR EACH ROW EXECUTE FUNCTION core.t_entry_line_insert();

-- C12.18 (a sealed entry takes no new line; last by name, after the plugin walls)
CREATE FUNCTION core.t_entry_line_sealed() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM core.entry_seal s WHERE s.entry_id = NEW.entry_id) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Validated records can''t change; use a reversal', HINT = 'SYNC-ECR-00';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER z_sealed BEFORE INSERT ON core.entry_line FOR EACH ROW EXECUTE FUNCTION core.t_entry_line_sealed();

-- C8.30, C5.11
CREATE FUNCTION core.t_entry_balance() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  n int;
  diff numeric(14,2);
  jacc text;
BEGIN
  SELECT count(*), coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0)
    INTO n, diff
    FROM core.entry_line l WHERE l.entry_id = NEW.id;
  IF n < 2 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'An entry needs at least two lines', HINT = 'SYNC-ECR-02';
  END IF;
  IF diff <> 0 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Debit and credit differ by %s', core.fmt_amount(abs(diff))), HINT = 'SYNC-ECR-01';
  END IF;
  SELECT j.account_no INTO jacc FROM core.journal j
   WHERE j.code = NEW.journal_code AND j.kind IN ('bank', 'cash');
  IF jacc IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM core.entry_line l
        WHERE l.entry_id = NEW.id AND (l.account_no = jacc OR l.account_no LIKE jacc || '%')) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('A bank or cash entry must use the journal''s account %s', jacc), HINT = 'SYNC-ECR-13';
  END IF;
  RETURN NULL;
END
$$;

CREATE CONSTRAINT TRIGGER a_balance AFTER INSERT ON core.entry
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.t_entry_balance();

-- ---------------------------------------------------------------- validation (checker)

-- C8.3, C8.4 GUARD, C8.26
CREATE FUNCTION core.draft_approve(id uuid, version int) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_d    core.draft_entry;
  v_p    core.period;
  v_pb   record;
  v_no   int;
  v_eid  bigint;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    -- C8.1, C8.5
    v_me := core.me_as('finance_manager');
    -- A caller's earlier SET CONSTRAINTS ALL IMMEDIATE would fire a_balance before the lines exist.
    SET CONSTRAINTS ALL DEFERRED;
    -- C8.15, C10.9
    SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_approve.id FOR UPDATE;
    IF v_d.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
    END IF;
    SELECT x.* INTO v_p FROM core.period x WHERE v_d.entry_date BETWEEN x.starts_on AND x.ends_on FOR SHARE;
    -- C8.16, C8.6
    IF v_d.status <> 'submitted' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    -- C8.2, C8.7
    IF v_d.version IS DISTINCT FROM draft_approve.version THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
    END IF;
    -- C8.8
    IF v_d.created_by = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403',
        MESSAGE = 'You wrote this draft; someone else must validate it', HINT = 'SYNC-PERM-02';
    END IF;
    -- Checks 5 to 9 (C8.9–C8.13), in order.
    SELECT p.* INTO v_pb FROM core.draft_core_problems(v_d.id) p WHERE p.severity = 'block' ORDER BY p.ord LIMIT 1;
    IF v_pb.code IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = v_pb.state, MESSAGE = v_pb.message, HINT = v_pb.code;
    END IF;
    -- C8.14
    SELECT c.* INTO v_pb FROM core.draft_plugin_checks(v_d.id, 'approve', true) c WHERE c.severity = 'block' LIMIT 1;
    IF v_pb.message IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Blocked by: ' || v_pb.message, HINT = 'SYNC-ECR-15';
    END IF;

    -- C8.17, C8.23 GUARD, C8.22
    INSERT INTO core.journal_counter AS c (fiscal_year_id, journal_code, last_number)
    VALUES (v_p.fiscal_year_id, v_d.journal_code, 1)
    ON CONFLICT (fiscal_year_id, journal_code) DO UPDATE SET last_number = c.last_number + 1
    RETURNING c.last_number INTO v_no;

    -- C8.18
    -- C16.4 (meta is copied to the entry at validation).
    INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, document_id,
                            reverses_entry_id, draft_id, template_code, template_version, meta,
                            created_by, validated_by, validated_at)
    VALUES (v_p.fiscal_year_id, v_d.journal_code, v_no, v_d.entry_date, v_d.label, btrim(v_d.piece_ref),
            v_d.document_id, v_d.reverses_entry_id, v_d.id, v_d.template_code, v_d.template_version, v_d.meta,
            v_d.created_by, v_me, clock_timestamp())
    RETURNING id INTO v_eid;
    INSERT INTO core.entry_line (entry_id, line_no, account_no, party_id, label, tax_code, debit, credit)
    SELECT v_eid, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit
      FROM core.draft_line l WHERE l.draft_id = v_d.id ORDER BY l.line_no;

    -- C8.19
    SET CONSTRAINTS ALL IMMEDIATE;

    -- C8.20
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.draft_entry x SET status = 'posted', posted_entry_id = v_eid WHERE x.id = v_d.id;
    -- C8.21
    PERFORM core.audit('ledger', 'entry_validate', 'entry', v_eid::text, NULL, core.entry_json(v_eid), NULL);

    -- Every deferrable constraint is initially deferred: this puts the transaction back as it was.
    SET CONSTRAINTS ALL DEFERRED;
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_eid);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('draft_approve', 'draft_entry', draft_approve.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- C8.27
CREATE FUNCTION core.draft_reject(id uuid, version int, reason text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_d    core.draft_entry;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('finance_manager');
    SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_reject.id FOR UPDATE;
    IF v_d.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
    END IF;
    IF v_d.status <> 'submitted' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    IF v_d.version IS DISTINCT FROM draft_reject.version THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
    END IF;
    IF v_d.created_by = v_me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403',
        MESSAGE = 'You wrote this draft; someone else must validate it', HINT = 'SYNC-PERM-02';
    END IF;
    IF char_length(coalesce(btrim(draft_reject.reason), '')) < 10 THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.draft_entry x
       SET status = 'rejected', rejected_by = v_me, rejected_at = clock_timestamp(),
           reject_reason = btrim(draft_reject.reason)
     WHERE x.id = v_d.id;
    PERFORM core.audit('draft', 'draft_reject', 'draft_entry', v_d.id::text,
                       jsonb_build_object('status', 'submitted', 'version', v_d.version),
                       jsonb_build_object('status', 'rejected'), btrim(draft_reject.reason));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('draft_reject', 'draft_entry', draft_reject.id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- reversal

-- C9.12, C9.1
CREATE FUNCTION core.entry_reverse(entry_id bigint) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_e    core.entry;
  v_kind text;
  v_id   uuid;
  v_pb   record;
  v_st   text;
  v_msg  text;
  v_hint text;
  v_cn   text;
BEGIN
  BEGIN
    v_me := core.me_as('accountant');
    SELECT x.* INTO v_e FROM core.entry x WHERE x.id = entry_reverse.entry_id;
    IF v_e.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such entry';
    END IF;
    SELECT j.kind INTO v_kind FROM core.journal j WHERE j.code = v_e.journal_code;
    -- C9.8
    IF EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = v_e.id)
       OR EXISTS (SELECT 1 FROM core.draft_entry d
                   WHERE d.reverses_entry_id = v_e.id AND d.status IN ('draft', 'submitted', 'rejected')) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already reversed, or a reversal is pending', HINT = 'SYNC-ECR-11';
    END IF;
    -- C9.9
    IF v_e.reverses_entry_id IS NOT NULL OR v_kind = 'opening' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422',
        MESSAGE = 'Reversals and opening entries can''t be reversed', HINT = 'SYNC-ECR-12';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    -- C9.2, C9.3
    INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, document_id, reverses_entry_id, created_by)
    VALUES (v_e.journal_code, core.today(), 'Reversal of ' || v_e.ref, v_e.piece_ref, v_e.document_id, v_e.id, v_me)
    RETURNING id INTO v_id;
    INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
    SELECT v_id, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.credit, l.debit
      FROM core.entry_line l WHERE l.entry_id = v_e.id ORDER BY l.line_no;
    -- C9.4
    SELECT c.* INTO v_pb FROM core.draft_plugin_checks(v_id, 'reverse', true) c WHERE c.severity = 'block' LIMIT 1;
    IF v_pb.message IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Blocked by: ' || v_pb.message, HINT = 'SYNC-ECR-15';
    END IF;
    PERFORM core.audit('ledger', 'entry_reverse', 'entry', v_e.id::text, NULL,
                       jsonb_build_object('reversal_draft_id', v_id, 'draft', core.draft_json(v_id)), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_id);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT,
                            v_cn = CONSTRAINT_NAME;
    -- C9.8
    IF v_st = '23505' AND v_cn = 'draft_entry_live_reversal' THEN
      v_st := 'PT409'; v_msg := 'Already reversed, or a reversal is pending'; v_hint := 'SYNC-ECR-11';
    END IF;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('entry_reverse', 'entry', entry_reverse.entry_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- periods

-- C10.10
-- Both lock the fiscal year row first, so closes and reopens of one year run one at a time.
-- C10.1
-- C10.5, C13.5
-- The messages of every plugin close check for the period, in check code order. Each check function
-- is executed by sync_engine: its plugin grants EXECUTE.
CREATE FUNCTION core.period_blockers(period_id int) RETURNS text[]
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_c record;
  v_m text;
  r   text[] := '{}';
BEGIN
  FOR v_c IN SELECT n.nspname, p.proname
               FROM core.close_check c
               JOIN pg_catalog.pg_proc p ON p.oid = c.fn
               JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
              ORDER BY c.code LOOP
    FOR v_m IN EXECUTE format('SELECT x FROM %I.%I($1) x', v_c.nspname, v_c.proname) USING period_blockers.period_id LOOP
      r := r || v_m;
    END LOOP;
  END LOOP;
  RETURN r;
END
$$;

CREATE FUNCTION core.period_close(period_id int) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  v_me     uuid;
  v_p      core.period;
  v_list   text;
  v_more   boolean;
  v_blocks text[];
  v_st     text;
  v_msg    text;
  v_hint   text;
BEGIN
  BEGIN
    v_me := core.me_as('finance_manager');
    PERFORM 1 FROM core.fiscal_year y
     WHERE y.id = (SELECT x.fiscal_year_id FROM core.period x WHERE x.id = period_close.period_id) FOR UPDATE;
    SELECT x.* INTO v_p FROM core.period x WHERE x.id = period_close.period_id FOR UPDATE;
    IF v_p.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such period';
    END IF;
    IF v_p.status <> 'open' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    -- C10.2 GUARD
    IF NOT v_p.ends_on < core.today() THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'This month has not ended yet', HINT = 'SYNC-PER-06';
    END IF;
    -- C10.3
    SELECT string_agg(format('%s (%s)', x.label, to_char(x.entry_date, 'DD/MM')), ', ' ORDER BY x.entry_date, x.label),
           bool_or(x.n > 10)
      INTO v_list, v_more
      FROM (SELECT d.label, d.entry_date, count(*) OVER () AS n
              FROM core.draft_entry d
             WHERE d.status IN ('draft', 'submitted', 'rejected')
               AND d.entry_date BETWEEN v_p.starts_on AND v_p.ends_on
             ORDER BY d.entry_date, d.label LIMIT 10) x;
    IF v_list IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Drafts still dated in this month: ' || v_list || CASE WHEN v_more THEN ', …' ELSE '' END,
        HINT = 'SYNC-PER-01';
    END IF;
    -- C10.4
    IF EXISTS (SELECT 1 FROM core.period x
                WHERE x.fiscal_year_id = v_p.fiscal_year_id AND x.starts_on < v_p.starts_on AND x.status = 'open') THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Close earlier months first', HINT = 'SYNC-PER-02';
    END IF;
    -- C10.5
    v_blocks := core.period_blockers(v_p.id);
    IF cardinality(v_blocks) > 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Blocked by: ' || array_to_string(v_blocks, '; '), HINT = 'SYNC-PER-05';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.period x SET status = 'closed', closed_at = clock_timestamp(), closed_by = v_me WHERE x.id = v_p.id;
    PERFORM core.audit('period', 'period_close', 'period', v_p.id::text,
                       jsonb_build_object('status', 'open'),
                       jsonb_build_object('status', 'closed', 'starts_on', v_p.starts_on, 'ends_on', v_p.ends_on), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('period_close', 'period', period_close.period_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- C10.7
-- "Most recently closed" = the latest closed period of the open fiscal year; a closed year has none.
CREATE FUNCTION core.period_reopen(period_id int, reason text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_p    core.period;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF coalesce(btrim(period_reopen.reason), '') = '' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    PERFORM 1 FROM core.fiscal_year y
     WHERE y.id = (SELECT x.fiscal_year_id FROM core.period x WHERE x.id = period_reopen.period_id) FOR UPDATE;
    SELECT x.* INTO v_p FROM core.period x WHERE x.id = period_reopen.period_id FOR UPDATE;
    IF v_p.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such period';
    END IF;
    IF v_p.status <> 'closed' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM core.fiscal_year y WHERE y.id = v_p.fiscal_year_id AND y.status = 'open')
       OR EXISTS (SELECT 1 FROM core.period x
                   WHERE x.fiscal_year_id = v_p.fiscal_year_id AND x.status = 'closed' AND x.starts_on > v_p.starts_on) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Only the latest closed month can reopen', HINT = 'SYNC-PER-03';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.period x SET status = 'open', closed_at = NULL, closed_by = NULL WHERE x.id = v_p.id;
    PERFORM core.audit('period', 'period_reopen', 'period', v_p.id::text,
                       jsonb_build_object('status', 'closed', 'closed_at', v_p.closed_at, 'closed_by', v_p.closed_by),
                       jsonb_build_object('status', 'open'), btrim(period_reopen.reason));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('period_reopen', 'period', period_reopen.period_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.t_entry_balance() OWNER TO sync_engine;
ALTER FUNCTION core.entry_json(bigint) OWNER TO sync_engine;
ALTER FUNCTION core.draft_approve(uuid, int) OWNER TO sync_engine;
ALTER FUNCTION core.draft_reject(uuid, int, text) OWNER TO sync_engine;
ALTER FUNCTION core.entry_reverse(bigint) OWNER TO sync_engine;
ALTER FUNCTION core.period_blockers(int) OWNER TO sync_engine;
ALTER FUNCTION core.period_close(int) OWNER TO sync_engine;
ALTER FUNCTION core.period_reopen(int, text) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.draft_approve(uuid, int), core.draft_reject(uuid, int, text) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.entry_reverse(bigint) TO accountant;
GRANT EXECUTE ON FUNCTION core.period_close(int), core.period_reopen(int, text) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.period_blockers(int) TO accountant, finance_manager, auditor;

-- migrate:down
