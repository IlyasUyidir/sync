-- migrate:up

-- Drafts: tables, checks, maker functions. Rules: docs/build/core/drafts.md (C7).

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

-- N.6
CREATE TYPE core.draft_status AS ENUM ('draft', 'submitted', 'rejected', 'posted', 'discarded');

CREATE TABLE core.draft_entry (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  journal_code       text NOT NULL REFERENCES core.journal,
  entry_date         date NOT NULL,
  label              text NOT NULL,
  piece_ref          text,
  document_id        uuid REFERENCES core.document,
  status             core.draft_status NOT NULL DEFAULT 'draft',
  version            int NOT NULL DEFAULT 1 CHECK (version >= 1),
  reverses_entry_id  bigint,
  template_code      text,
  template_version   int,
  meta               jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(meta) = 'object'),
  created_at         timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by         uuid NOT NULL REFERENCES core.app_user,
  updated_at         timestamptz,
  submitted_at       timestamptz,
  rejected_by        uuid REFERENCES core.app_user,
  rejected_at        timestamptz,
  reject_reason      text,
  discarded_by       uuid REFERENCES core.app_user,
  discarded_at       timestamptz,
  posted_entry_id    bigint,
  FOREIGN KEY (template_code, template_version) REFERENCES core.template,
  CHECK ((status = 'posted') = (posted_entry_id IS NOT NULL)),
  CHECK ((status = 'discarded') = (discarded_at IS NOT NULL))
);

CREATE INDEX draft_entry_live_date_idx ON core.draft_entry (entry_date)
  WHERE status IN ('draft', 'submitted', 'rejected');
CREATE INDEX draft_entry_maker_idx ON core.draft_entry (created_by);
CREATE INDEX draft_entry_reverses_idx ON core.draft_entry (reverses_entry_id)
  WHERE reverses_entry_id IS NOT NULL;

-- C7.8
CREATE TABLE core.draft_line (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  draft_id    uuid NOT NULL REFERENCES core.draft_entry ON DELETE CASCADE,
  line_no     smallint NOT NULL CHECK (line_no BETWEEN 1 AND 500),
  account_no  text NOT NULL REFERENCES core.account,
  party_id    uuid REFERENCES core.party,
  label       text,
  tax_code    text REFERENCES core.tva_code,
  -- C7.24 (no type modifier: trigger b_amounts sees 2.705 and refuses it)
  debit       numeric NOT NULL DEFAULT 0 CHECK (debit < 1e12),
  credit      numeric NOT NULL DEFAULT 0 CHECK (credit < 1e12),
  CHECK (debit >= 0 AND credit >= 0 AND ((debit = 0) <> (credit = 0))),
  UNIQUE (draft_id, line_no)
);

-- ---------------------------------------------------------------- grants

-- C7.4, C7.5
GRANT SELECT ON core.draft_entry, core.draft_line TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT (journal_code, entry_date, label, piece_ref, document_id) ON core.draft_entry TO accountant;
GRANT UPDATE (journal_code, entry_date, label, piece_ref, document_id) ON core.draft_entry TO accountant;
GRANT INSERT (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  ON core.draft_line TO accountant;
GRANT UPDATE (line_no, account_no, party_id, label, tax_code, debit, credit) ON core.draft_line TO accountant;
GRANT DELETE ON core.draft_line TO accountant;
GRANT INSERT, UPDATE ON core.draft_entry TO sync_engine;
GRANT INSERT, UPDATE, DELETE ON core.draft_line TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.draft_entry     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.draft_line      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- R.33
-- The caller is the token's `sub`; core.check_request has already matched it to a live session.
CREATE POLICY sync_engine_select     ON core.draft_entry FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.draft_entry FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update     ON core.draft_entry FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.draft_entry FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.draft_entry FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.draft_entry FOR SELECT TO auditor USING (true);
CREATE POLICY accountant_insert ON core.draft_entry FOR INSERT TO accountant
  WITH CHECK (
    created_by = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid
    AND status = 'draft'
    AND journal_code NOT IN (SELECT j.code FROM core.journal j WHERE j.system_only));
CREATE POLICY accountant_update ON core.draft_entry FOR UPDATE TO accountant
  USING (
    created_by = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid
    AND status IN ('draft', 'rejected'))
  WITH CHECK (
    created_by = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid
    AND status IN ('draft', 'rejected')
    AND journal_code NOT IN (SELECT j.code FROM core.journal j WHERE j.system_only));

CREATE POLICY sync_engine_select     ON core.draft_line FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.draft_line FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update     ON core.draft_line FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY sync_engine_delete     ON core.draft_line FOR DELETE TO sync_engine USING (true);
CREATE POLICY accountant_select      ON core.draft_line FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.draft_line FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.draft_line FOR SELECT TO auditor USING (true);
CREATE POLICY accountant_insert ON core.draft_line FOR INSERT TO accountant
  WITH CHECK (EXISTS (
    SELECT 1 FROM core.draft_entry d
    WHERE d.id = draft_id
      AND d.created_by = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid
      AND d.status IN ('draft', 'rejected')));
CREATE POLICY accountant_update ON core.draft_line FOR UPDATE TO accountant
  USING (EXISTS (
    SELECT 1 FROM core.draft_entry d
    WHERE d.id = draft_id
      AND d.created_by = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid
      AND d.status IN ('draft', 'rejected')))
  WITH CHECK (EXISTS (
    SELECT 1 FROM core.draft_entry d
    WHERE d.id = draft_id
      AND d.created_by = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid
      AND d.status IN ('draft', 'rejected')));
CREATE POLICY accountant_delete ON core.draft_line FOR DELETE TO accountant
  USING (EXISTS (
    SELECT 1 FROM core.draft_entry d
    WHERE d.id = draft_id
      AND d.created_by = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid
      AND d.status IN ('draft', 'rejected')));

-- ---------------------------------------------------------------- helpers

-- A draft with its lines, for audit rows.
CREATE FUNCTION core.draft_json(id uuid) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT to_jsonb(d) || jsonb_build_object('lines', coalesce(
            (SELECT jsonb_agg(to_jsonb(l) - 'draft_id' ORDER BY l.line_no)
               FROM core.draft_line l WHERE l.draft_id = d.id), '[]'::jsonb))
            FROM core.draft_entry d WHERE d.id = draft_json.id);

-- ---------------------------------------------------------------- triggers

CREATE TRIGGER b_created_by BEFORE INSERT ON core.draft_entry FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();

-- C5.12
CREATE FUNCTION core.t_draft_journal() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM core.journal j WHERE j.code = NEW.journal_code AND j.system_only)
     AND NOT EXISTS (SELECT 1 FROM core.app_user u WHERE u.id = NEW.created_by AND u.role = 'system') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_journal BEFORE INSERT OR UPDATE OF journal_code ON core.draft_entry
  FOR EACH ROW EXECUTE FUNCTION core.t_draft_journal();

-- C7.6
-- An edit of the draft is a change to its content; status changes made by functions keep the version.
CREATE FUNCTION core.t_draft_version() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF NEW.version = OLD.version
     AND (NEW.journal_code, NEW.entry_date, NEW.label, NEW.piece_ref, NEW.document_id, NEW.meta,
          NEW.template_code, NEW.template_version, NEW.reverses_entry_id)
         IS DISTINCT FROM
         (OLD.journal_code, OLD.entry_date, OLD.label, OLD.piece_ref, OLD.document_id, OLD.meta,
          OLD.template_code, OLD.template_version, OLD.reverses_entry_id) THEN
    NEW.version := OLD.version + 1;
  END IF;
  IF NEW.version <> OLD.version THEN
    NEW.updated_at := clock_timestamp();
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER d_version BEFORE UPDATE ON core.draft_entry FOR EACH ROW EXECUTE FUNCTION core.t_draft_version();

-- One bump per statement and draft, whoever edits the lines.
-- C7.3
CREATE FUNCTION core.t_draft_lines_version() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_ids uuid[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_ids := ARRAY(SELECT draft_id FROM new_rows);
  ELSIF TG_OP = 'DELETE' THEN
    v_ids := ARRAY(SELECT draft_id FROM old_rows);
  ELSE
    v_ids := ARRAY(SELECT draft_id FROM new_rows UNION SELECT draft_id FROM old_rows);
  END IF;
  UPDATE core.draft_entry d SET version = d.version + 1
   WHERE d.id = ANY (v_ids) AND d.status IN ('draft', 'rejected');
  -- A statement that waited for a concurrent submit finds the draft submitted: it fails and rolls back.
  IF EXISTS (SELECT 1 FROM core.draft_entry d WHERE d.id = ANY (v_ids) AND d.status NOT IN ('draft', 'rejected')) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER d_version_ins AFTER INSERT ON core.draft_line
  REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION core.t_draft_lines_version();
CREATE TRIGGER d_version_upd AFTER UPDATE ON core.draft_line
  REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION core.t_draft_lines_version();
CREATE TRIGGER d_version_del AFTER DELETE ON core.draft_line
  REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION core.t_draft_lines_version();

-- C7.7
CREATE FUNCTION core.t_draft_line_check() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF NEW.line_no > 500 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'At most 500 lines per entry', HINT = 'SYNC-ECR-14';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_check BEFORE INSERT OR UPDATE OF line_no ON core.draft_line
  FOR EACH ROW EXECUTE FUNCTION core.t_draft_line_check();

-- C7.24, G2.2 (at most 2 decimals: refused, never rounded; then stored with 2)
CREATE FUNCTION core.t_draft_line_amounts() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF scale(NEW.debit) > 2 OR scale(NEW.credit) > 2 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Amounts have at most 2 decimals', HINT = 'SYNC-ECR-18';
  END IF;
  NEW.debit := round(NEW.debit, 2);
  NEW.credit := round(NEW.credit, 2);
  RETURN NEW;
END
$$;

CREATE TRIGGER b_amounts BEFORE INSERT OR UPDATE OF debit, credit ON core.draft_line
  FOR EACH ROW EXECUTE FUNCTION core.t_draft_line_amounts();

-- ---------------------------------------------------------------- draft problems

-- Core problems of one draft, in validation check order (checks 5 to 9), then warnings.
-- `state` is the SQLSTATE a refusal on that problem raises.
CREATE FUNCTION core.draft_core_problems(id uuid)
  RETURNS TABLE (ord int, severity text, code text, state text, message text)
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d     core.draft_entry;
  v_n     int;
  v_diff  numeric;
  v_l     record;
  v_jacc  text;
  v_p     core.period;
  v_y     core.fiscal_year;
  v_first int;
  v_tgt   record;
  v_dup   text;
BEGIN
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_core_problems.id;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;

  -- C8.9, C7.9
  SELECT count(*), coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0) INTO v_n, v_diff
    FROM core.draft_line l WHERE l.draft_id = v_d.id;
  IF v_n < 2 THEN
    ord := 1; severity := 'block'; code := 'SYNC-ECR-02'; state := 'PT422';
    message := 'An entry needs at least two lines';
    RETURN NEXT;
  END IF;
  IF v_diff <> 0 THEN
    ord := 2; severity := 'block'; code := 'SYNC-ECR-01'; state := 'PT422';
    message := format('Debit and credit differ by %s', core.fmt_amount(abs(v_diff)));
    RETURN NEXT;
  END IF;

  -- C8.10
  FOR v_l IN SELECT l.line_no, l.account_no, l.party_id, a.needs_party, p.name AS party_name, p.active AS party_active
               FROM core.draft_line l LEFT JOIN core.account a ON a.number = l.account_no
               LEFT JOIN core.party p ON p.id = l.party_id
              WHERE l.draft_id = v_d.id ORDER BY l.line_no LOOP
    IF NOT core.is_postable(v_l.account_no) THEN
      ord := 3; severity := 'block'; code := 'SYNC-ECR-03'; state := 'PT422';
      message := format('Account %s can''t take entries (inactive or has sub-accounts)', v_l.account_no);
      RETURN NEXT;
    ELSIF v_l.needs_party AND v_l.party_id IS NULL THEN
      ord := 3; severity := 'block'; code := 'SYNC-ECR-04'; state := 'PT422';
      message := format('Account %s needs a customer or supplier', v_l.account_no);
      RETURN NEXT;
    ELSIF v_l.party_id IS NOT NULL AND NOT v_l.party_active THEN
      ord := 3; severity := 'block'; code := 'SYNC-ECR-17'; state := 'PT422';
      message := format('%s is inactive; reactivate it first', v_l.party_name);
      RETURN NEXT;
    END IF;
  END LOOP;
  SELECT j.account_no INTO v_jacc FROM core.journal j WHERE j.code = v_d.journal_code AND j.kind IN ('bank', 'cash');
  IF v_jacc IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM core.draft_line l
        WHERE l.draft_id = v_d.id AND left(l.account_no, length(v_jacc)) = v_jacc) THEN
    ord := 4; severity := 'block'; code := 'SYNC-ECR-13'; state := 'PT422';
    message := format('A bank or cash entry must use the journal''s account %s', v_jacc);
    RETURN NEXT;
  END IF;

  -- C8.11, C7.12
  IF nullif(btrim(v_d.piece_ref), '') IS NULL THEN
    ord := 5; severity := 'block'; code := 'SYNC-ECR-05'; state := 'PT422';
    message := 'Add the piece reference';
    RETURN NEXT;
  END IF;

  -- C8.12
  SELECT x.* INTO v_p FROM core.period x WHERE v_d.entry_date BETWEEN x.starts_on AND x.ends_on;
  SELECT f.* INTO v_y FROM core.fiscal_year f WHERE f.id = v_p.fiscal_year_id;
  IF v_d.entry_date > core.today() THEN
    ord := 6; severity := 'block'; code := 'SYNC-ECR-08'; state := 'PT422';
    message := 'Date is after today';
    RETURN NEXT;
  ELSIF v_p.id IS NULL OR v_y.status <> 'open' THEN
    ord := 6; severity := 'block'; code := 'SYNC-ECR-07'; state := 'PT409';
    message := 'No open fiscal year for this date';
    RETURN NEXT;
  ELSIF v_p.status <> 'open' THEN
    SELECT x.id INTO v_first FROM core.period x
     WHERE x.fiscal_year_id = v_y.id AND x.status = 'open' ORDER BY x.starts_on LIMIT 1;
    ord := 6; severity := 'block'; code := 'SYNC-ECR-06'; state := 'PT409';
    message := format('Month %s is closed; date it in %s', core.fmt_period(v_p.id),
                      coalesce(core.fmt_period(v_first), 'the next fiscal year'));
    RETURN NEXT;
  END IF;

  -- C8.13
  IF v_d.reverses_entry_id IS NOT NULL THEN
    SELECT e.reverses_entry_id, e.journal_code, j.kind INTO v_tgt
      FROM core.entry e JOIN core.journal j ON j.code = e.journal_code
     WHERE e.id = v_d.reverses_entry_id;
    IF EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = v_d.reverses_entry_id) THEN
      ord := 7; severity := 'block'; code := 'SYNC-ECR-11'; state := 'PT409';
      message := 'Already reversed, or a reversal is pending';
      RETURN NEXT;
    ELSIF v_tgt.reverses_entry_id IS NOT NULL OR v_tgt.kind = 'opening' THEN
      ord := 7; severity := 'block'; code := 'SYNC-ECR-12'; state := 'PT422';
      message := 'Reversals and opening entries can''t be reversed';
      RETURN NEXT;
    -- C9.2 (same journal, same lines with the sides swapped)
    ELSIF v_d.journal_code IS DISTINCT FROM v_tgt.journal_code OR EXISTS (
            (SELECT l.line_no, l.account_no, l.party_id, l.tax_code, l.credit, l.debit
               FROM core.entry_line l WHERE l.entry_id = v_d.reverses_entry_id
             EXCEPT ALL
             SELECT l.line_no, l.account_no, l.party_id, l.tax_code, l.debit, l.credit
               FROM core.draft_line l WHERE l.draft_id = v_d.id)
            UNION ALL
            (SELECT l.line_no, l.account_no, l.party_id, l.tax_code, l.debit, l.credit
               FROM core.draft_line l WHERE l.draft_id = v_d.id
             EXCEPT ALL
             SELECT l.line_no, l.account_no, l.party_id, l.tax_code, l.credit, l.debit
               FROM core.entry_line l WHERE l.entry_id = v_d.reverses_entry_id)) THEN
      ord := 7; severity := 'block'; code := 'SYNC-ECR-16'; state := 'PT422';
      message := 'A reversal keeps its entry''s journal and lines, sides swapped';
      RETURN NEXT;
    END IF;
  END IF;

  -- C7.14
  IF nullif(btrim(v_d.piece_ref), '') IS NOT NULL THEN
    SELECT coalesce(
      (SELECT e.ref FROM core.entry e JOIN core.entry_line el ON el.entry_id = e.id
        WHERE lower(btrim(e.piece_ref)) = lower(btrim(v_d.piece_ref))
          AND e.id IS DISTINCT FROM v_d.reverses_entry_id
          AND el.party_id IN (SELECT l.party_id FROM core.draft_line l WHERE l.draft_id = v_d.id)
        ORDER BY e.id LIMIT 1),
      (SELECT 'a draft' FROM core.draft_entry o JOIN core.draft_line ol ON ol.draft_id = o.id
        WHERE o.id <> v_d.id AND o.status IN ('draft', 'submitted', 'rejected')
          AND lower(btrim(o.piece_ref)) = lower(btrim(v_d.piece_ref))
          AND ol.party_id IN (SELECT l.party_id FROM core.draft_line l WHERE l.draft_id = v_d.id)
        LIMIT 1))
      INTO v_dup;
    IF v_dup IS NOT NULL THEN
      ord := 8; severity := 'warn'; code := NULL; state := NULL;
      message := format('Possible duplicate: piece %s for this party is already in %s', btrim(v_d.piece_ref), v_dup);
      RETURN NEXT;
    END IF;
  END IF;
END
$$;

-- Plugin draft checks (stud 6) for one draft and mode, in check code order; stops after the first
-- `block` when asked. Each check function is executed by sync_engine: its plugin grants EXECUTE.
CREATE FUNCTION core.draft_plugin_checks(id uuid, mode text, stop_on_block boolean DEFAULT false)
  RETURNS TABLE (source text, severity text, message text)
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_c record;
  v_r record;
BEGIN
  FOR v_c IN SELECT c.code, n.nspname, p.proname
               FROM core.draft_check c
               JOIN pg_catalog.pg_proc p ON p.oid = c.fn
               JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
              ORDER BY c.code LOOP
    FOR v_r IN EXECUTE format('SELECT x.severity, x.message FROM %I.%I($1, $2) x', v_c.nspname, v_c.proname)
               USING draft_plugin_checks.id, draft_plugin_checks.mode LOOP
      source := v_c.code; severity := v_r.severity;
      message := coalesce(v_r.message, CASE WHEN v_r.severity = 'block' THEN 'check ' || v_c.code END);
      RETURN NEXT;
      IF draft_plugin_checks.stop_on_block AND v_r.severity = 'block' THEN
        RETURN;
      END IF;
    END LOOP;
  END LOOP;
END
$$;

-- C13.3
-- The messages of the core problems of a draft, in their order.
CREATE FUNCTION core.draft_core_messages(id uuid) RETURNS text[]
  LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
  RETURN (SELECT coalesce(array_agg(p.message ORDER BY p.ord), '{}') FROM core.draft_core_problems(draft_core_messages.id) p);

-- Core problems, then plugin checks in mode `submit`; a plugin `block` carries SYNC-ECR-15.
CREATE FUNCTION core.draft_all_problems(id uuid)
  RETURNS TABLE (source text, severity text, code text, state text, message text)
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
  SELECT 'core'::text, p.severity, p.code, p.state, p.message
    FROM core.draft_core_problems(draft_all_problems.id) p
   ORDER BY p.ord;
  RETURN QUERY
  SELECT c.source, c.severity,
         CASE WHEN c.severity = 'block' THEN 'SYNC-ECR-15' END,
         CASE WHEN c.severity = 'block' THEN 'PT409' END,
         CASE WHEN c.severity = 'block' THEN 'Blocked by: ' || c.message ELSE c.message END
    FROM core.draft_plugin_checks(draft_all_problems.id, 'submit') c;
END
$$;

-- C7.16
CREATE FUNCTION core.draft_problems(id uuid)
  RETURNS TABLE (source text, severity text, code text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me();
  RETURN QUERY SELECT p.source, p.severity, p.code, p.message FROM core.draft_all_problems(draft_problems.id) p;
END
$$;

-- ---------------------------------------------------------------- drafts (maker)

-- C7.17
-- params: as core.engine_lines, plus label (default the template's), piece_ref, document_id.
CREATE FUNCTION core.draft_from_template(code text, params jsonb) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  p     jsonb := coalesce(draft_from_template.params, '{}'::jsonb);
  v_me  uuid;
  v_t   core.template;
  v_id  uuid;
BEGIN
  v_me := core.me_as('accountant');
  SELECT t.* INTO v_t FROM core.template t WHERE t.code = draft_from_template.code AND t.active;
  IF v_t.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No active template with this code';
  END IF;
  p := p || jsonb_build_object('journal', coalesce(p ->> 'journal', v_t.journal_code),
                               'date', coalesce((p ->> 'date')::date, core.today()));
  PERFORM set_config('sync.audited', 'on', true);
  -- C16.3 (drafts are made as the calling user).
  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, document_id,
                                template_code, template_version, created_by)
  VALUES (p ->> 'journal', (p ->> 'date')::date, coalesce(nullif(btrim(p ->> 'label'), ''), v_t.label),
          nullif(btrim(p ->> 'piece_ref'), ''), (p ->> 'document_id')::uuid, v_t.code, v_t.version, v_me)
  RETURNING id INTO v_id;
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  SELECT v_id, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit
    FROM core.engine_lines(v_t.code, v_t.version, p) l;
  PERFORM core.audit('draft', 'draft_create', 'draft_entry', v_id::text, NULL, core.draft_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- C7.18
-- Header fields given in params replace the draft's; the lines are rebuilt.
CREATE FUNCTION core.draft_regenerate(id uuid, version int, params jsonb) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  p        jsonb := coalesce(draft_regenerate.params, '{}'::jsonb);
  v_me     uuid;
  v_d      core.draft_entry;
  v_before jsonb;
  v_ver    int;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_regenerate.id FOR UPDATE;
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
  IF v_d.version IS DISTINCT FROM draft_regenerate.version THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
  END IF;
  IF v_d.template_code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'This draft was not made from a template';
  END IF;
  p := p || jsonb_build_object('journal', coalesce(p ->> 'journal', v_d.journal_code),
                               'date', coalesce((p ->> 'date')::date, v_d.entry_date));
  v_before := core.draft_json(v_d.id);
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x
     SET journal_code = p ->> 'journal',
         entry_date   = (p ->> 'date')::date,
         label        = CASE WHEN p ? 'label' THEN coalesce(nullif(btrim(p ->> 'label'), ''), x.label) ELSE x.label END,
         piece_ref    = CASE WHEN p ? 'piece_ref' THEN nullif(btrim(p ->> 'piece_ref'), '') ELSE x.piece_ref END,
         document_id  = CASE WHEN p ? 'document_id' THEN (p ->> 'document_id')::uuid ELSE x.document_id END
   WHERE x.id = v_d.id;
  DELETE FROM core.draft_line l WHERE l.draft_id = v_d.id;
  -- C6.15
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  SELECT v_d.id, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit
    FROM core.engine_lines(v_d.template_code, v_d.template_version, p) l;
  PERFORM core.audit('draft', 'draft_regenerate', 'draft_entry', v_d.id::text, v_before, core.draft_json(v_d.id), NULL);
  SELECT x.version INTO v_ver FROM core.draft_entry x WHERE x.id = v_d.id;
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_ver;
END
$$;

-- C7.1

-- C7.19
-- A refusal names the first blocker; DETAIL holds every problem as JSON.
CREATE FUNCTION core.draft_submit(id uuid) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud   text := current_setting('sync.audited', true);
  v_me    uuid;
  v_d     core.draft_entry;
  v_all   jsonb;
  v_first record;
  v_warn  jsonb;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_submit.id FOR UPDATE;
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
  -- C7.10
  SELECT coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) INTO v_all FROM core.draft_all_problems(v_d.id) p;
  -- C7.11
  SELECT w.value ->> 'code' AS code, w.value ->> 'state' AS state, w.value ->> 'message' AS message INTO v_first
    FROM jsonb_array_elements(v_all) WITH ORDINALITY w WHERE w.value ->> 'severity' = 'block'
   ORDER BY w.ordinality LIMIT 1;
  IF v_first.code IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = v_first.state, MESSAGE = v_first.message, HINT = v_first.code,
      DETAIL = (SELECT jsonb_agg(w - 'state') FROM jsonb_array_elements(v_all) w)::text;
  END IF;
  SELECT coalesce(jsonb_agg(w - 'state' - 'code'), '[]'::jsonb) INTO v_warn
    FROM jsonb_array_elements(v_all) w WHERE w ->> 'severity' = 'warn';
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x SET status = 'submitted', submitted_at = clock_timestamp() WHERE x.id = v_d.id;
  PERFORM core.audit('draft', 'draft_submit', 'draft_entry', v_d.id::text,
                     jsonb_build_object('status', v_d.status, 'version', v_d.version),
                     jsonb_build_object('status', 'submitted', 'version', v_d.version, 'warnings', v_warn,
                                        'draft', core.draft_json(v_d.id)), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_warn::json;
END
$$;

-- C7.20
CREATE FUNCTION core.draft_withdraw(id uuid) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_me  uuid;
  v_d   core.draft_entry;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_withdraw.id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status <> 'submitted' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x SET status = 'draft', submitted_at = NULL WHERE x.id = v_d.id;
  PERFORM core.audit('draft', 'draft_withdraw', 'draft_entry', v_d.id::text,
                     jsonb_build_object('status', 'submitted'), jsonb_build_object('status', 'draft'), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
END
$$;

-- C7.21
CREATE FUNCTION core.draft_discard(id uuid, reason text DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_me  uuid;
  v_d   core.draft_entry;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_discard.id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  -- C2.10
  IF v_d.created_by <> v_me
     AND EXISTS (SELECT 1 FROM core.app_user u WHERE u.id = v_d.created_by AND u.active) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x
     SET status = 'discarded', discarded_by = v_me, discarded_at = clock_timestamp()
   WHERE x.id = v_d.id;
  PERFORM core.audit('draft', 'draft_discard', 'draft_entry', v_d.id::text,
                     jsonb_build_object('status', v_d.status, 'created_by', v_d.created_by),
                     jsonb_build_object('status', 'discarded'), nullif(btrim(draft_discard.reason), ''));
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.t_draft_journal() OWNER TO sync_engine;
ALTER FUNCTION core.t_draft_lines_version() OWNER TO sync_engine;
ALTER FUNCTION core.draft_json(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_core_problems(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_plugin_checks(uuid, text, boolean) OWNER TO sync_engine;
ALTER FUNCTION core.draft_all_problems(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_problems(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_core_messages(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_from_template(text, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_regenerate(uuid, int, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_submit(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_withdraw(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.draft_discard(uuid, text) OWNER TO sync_engine;

-- C11.4
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.draft_entry FOR EACH ROW EXECUTE FUNCTION core.audit_row('draft', 'id');

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.draft_problems(uuid), core.draft_core_messages(uuid) TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION core.draft_from_template(text, jsonb), core.draft_regenerate(uuid, int, jsonb),
  core.draft_submit(uuid), core.draft_withdraw(uuid), core.draft_discard(uuid, text)
  TO accountant;

-- migrate:down
