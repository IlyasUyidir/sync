-- migrate:up

-- TVA codes and rates, posting templates. Rules: docs/build/core/rules-engine.md.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

-- C6.2
CREATE TABLE core.tva_code (
  code        text PRIMARY KEY CHECK (code ~ '^[A-Z0-9_]{2,12}$'),
  label       text NOT NULL,
  treatment   text NOT NULL CHECK (treatment IN (
                'taxable', 'exempt_with_deduction', 'exempt_without_deduction',
                'export', 'suspension', 'out_of_scope')),
  active      boolean NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by  uuid REFERENCES core.app_user
);

-- C6.5
CREATE TABLE core.tva_rate (
  id          int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code        text NOT NULL REFERENCES core.tva_code,
  rate        numeric(5,4) NOT NULL CHECK (rate >= 0 AND rate < 1),
  valid_from  date NOT NULL,
  label       text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by  uuid REFERENCES core.app_user,
  UNIQUE (code, valid_from)
);

CREATE TABLE core.template (
  code          text NOT NULL CHECK (code ~ '^[A-Z][A-Z0-9_]{1,19}$'),
  version       int NOT NULL CHECK (version >= 1),
  label         text NOT NULL,
  journal_code  text NOT NULL REFERENCES core.journal,
  active        boolean NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by    uuid REFERENCES core.app_user,
  PRIMARY KEY (code, version)
);

CREATE UNIQUE INDEX template_one_active_key ON core.template (code) WHERE active;

-- C6.13
CREATE TABLE core.template_line (
  template_code     text NOT NULL,
  template_version  int NOT NULL,
  line_no           smallint NOT NULL CHECK (line_no >= 1),
  side              char(1) NOT NULL CHECK (side IN ('D', 'C')),
  account_source    text NOT NULL CHECK (account_source IN ('fixed', 'param', 'journal')),
  account_no        text REFERENCES core.account,
  account_param     text CHECK (account_param ~ '^[a-z_]{1,20}$'),
  allowed_prefix    text CHECK (allowed_prefix ~ '^[1-8][0-9]{0,7}$'),
  amount_kind       text NOT NULL CHECK (amount_kind IN ('ht', 'tva', 'ttc', 'amount')),
  with_party        boolean NOT NULL DEFAULT false,
  PRIMARY KEY (template_code, template_version, line_no),
  FOREIGN KEY (template_code, template_version) REFERENCES core.template,
  CHECK ((account_source = 'fixed') = (account_no IS NOT NULL)),
  CHECK ((account_source = 'param') = (account_param IS NOT NULL)),
  CHECK ((account_source = 'param') = (allowed_prefix IS NOT NULL))
);

-- ---------------------------------------------------------------- grants

GRANT SELECT ON core.tva_code, core.tva_rate, core.template, core.template_line
  TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT (code, label, treatment) ON core.tva_code TO finance_manager;
GRANT UPDATE (label, active) ON core.tva_code TO finance_manager;
GRANT INSERT ON core.tva_rate, core.template, core.template_line TO sync_engine;
GRANT UPDATE (active) ON core.template TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.tva_code        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.tva_rate        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.template        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.template_line   ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- R.32
-- P3.7
CREATE POLICY sync_owner_insert ON core.tva_code FOR INSERT TO sync_owner WITH CHECK (true);
-- P3.7
-- The rate trigger reads the code of each seeded rate.
CREATE POLICY sync_owner_select ON core.tva_code FOR SELECT TO sync_owner USING (true);
CREATE POLICY sync_engine_select     ON core.tva_code FOR SELECT TO sync_engine USING (true);
CREATE POLICY accountant_select      ON core.tva_code FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.tva_code FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.tva_code FOR SELECT TO auditor USING (true);
CREATE POLICY finance_manager_insert ON core.tva_code FOR INSERT TO finance_manager WITH CHECK (true);
CREATE POLICY finance_manager_update ON core.tva_code FOR UPDATE TO finance_manager USING (true) WITH CHECK (true);

-- P3.7
CREATE POLICY sync_owner_insert ON core.tva_rate FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select     ON core.tva_rate FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.tva_rate FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.tva_rate FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.tva_rate FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.tva_rate FOR SELECT TO auditor USING (true);

-- P3.7
CREATE POLICY sync_owner_insert ON core.template FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select     ON core.template FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.template FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update     ON core.template FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.template FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.template FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.template FOR SELECT TO auditor USING (true);

-- P3.7
CREATE POLICY sync_owner_insert ON core.template_line FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select     ON core.template_line FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.template_line FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.template_line FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.template_line FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.template_line FOR SELECT TO auditor USING (true);

-- ---------------------------------------------------------------- helpers

-- C6.6
CREATE FUNCTION core.tva_rate_on(code text, on_date date) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT r.rate FROM core.tva_rate r
           WHERE r.code = tva_rate_on.code AND r.valid_from <= tva_rate_on.on_date
           ORDER BY r.valid_from DESC LIMIT 1);

-- ---------------------------------------------------------------- triggers

-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.tva_rate FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.tva_rate FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.tva_code    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.tva_rate    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.template    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();

-- C6.3, C6.10
CREATE FUNCTION core.t_tva_rate_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF NEW.rate > 0 AND NOT EXISTS (
       SELECT 1 FROM core.tva_code c WHERE c.code = NEW.code AND c.treatment = 'taxable') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Only taxable codes have a rate above 0', HINT = 'SYNC-RULE-06';
  END IF;
  -- Waits for a close that is running on a month from this date on.
  PERFORM 1 FROM core.period p WHERE p.ends_on >= NEW.valid_from AND p.status = 'open' FOR SHARE;
  IF NEW.valid_from <= (SELECT max(p.ends_on) FROM core.period p WHERE p.status = 'closed') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'A new rate can''t start inside a closed month', HINT = 'SYNC-RULE-03';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_insert BEFORE INSERT ON core.tva_rate FOR EACH ROW EXECUTE FUNCTION core.t_tva_rate_insert();

-- ---------------------------------------------------------------- TVA rates and templates

-- C6.45
CREATE FUNCTION core.tva_rate_add(code text, rate numeric, valid_from date, label text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_r    core.tva_rate;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    PERFORM pg_advisory_xact_lock(hashtext('tva_rate:' || tva_rate_add.code));
    IF EXISTS (SELECT 1 FROM core.tva_rate r
                WHERE r.code = tva_rate_add.code AND r.valid_from = tva_rate_add.valid_from) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    INSERT INTO core.tva_rate (code, rate, valid_from, label)
    VALUES (tva_rate_add.code, tva_rate_add.rate, tva_rate_add.valid_from, btrim(tva_rate_add.label))
    RETURNING * INTO v_r;
    PERFORM core.audit('rule', 'tva_rate_add', 'tva_rate', v_r.id::text, NULL, to_jsonb(v_r), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_r.id);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('tva_rate_add', 'tva_rate', tva_rate_add.code, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- C6.46
-- `lines`: array of {side, account_source, account_no, account_param, allowed_prefix, amount_kind, with_party}, in line order.
CREATE FUNCTION core.template_publish(code text, label text, journal text, lines jsonb) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud     text := current_setting('sync.audited', true);
  v_old     core.template;
  v_version int;
  v_jacc    text;
  v_bad     text;
  v_l       core.template_line;
  v_k       record;
  v_st      text;
  v_msg     text;
  v_hint    text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF jsonb_typeof(template_publish.lines) IS DISTINCT FROM 'array' THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'lines must be a JSON array';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext('template:' || template_publish.code));
    PERFORM 1 FROM core.template t WHERE t.code = template_publish.code FOR UPDATE;
    -- C6.17
    SELECT x.l ->> 'account_no' INTO v_bad
      FROM jsonb_array_elements(template_publish.lines) x(l)
     WHERE x.l ->> 'account_source' = 'fixed'
       AND NOT EXISTS (SELECT 1 FROM core.account a WHERE a.number = x.l ->> 'account_no') LIMIT 1;
    IF v_bad IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422',
        MESSAGE = format('Account %s can''t take entries (inactive or has sub-accounts)', v_bad), HINT = 'SYNC-ECR-03';
    END IF;
    -- C6.16
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(template_publish.lines) x(l)
                GROUP BY x.l ->> 'side', x.l ->> 'amount_kind' HAVING count(*) > 1)
       OR (EXISTS (SELECT 1 FROM jsonb_array_elements(template_publish.lines) x(l) WHERE x.l ->> 'amount_kind' = 'amount')
           AND EXISTS (SELECT 1 FROM jsonb_array_elements(template_publish.lines) x(l)
                        WHERE x.l ->> 'amount_kind' IN ('ht', 'tva', 'ttc'))) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422',
        MESSAGE = 'A template has one line per side and amount, and doesn''t mix items and amount', HINT = 'SYNC-RULE-07';
    END IF;
    SELECT t.* INTO v_old FROM core.template t WHERE t.code = template_publish.code AND t.active;
    SELECT coalesce(max(t.version), 0) + 1 INTO v_version FROM core.template t WHERE t.code = template_publish.code;

    PERFORM set_config('sync.audited', 'on', true);
    -- C6.14
    UPDATE core.template t SET active = false WHERE t.code = template_publish.code AND t.active;
    INSERT INTO core.template (code, version, label, journal_code)
    VALUES (template_publish.code, v_version, btrim(template_publish.label), template_publish.journal);
    INSERT INTO core.template_line (template_code, template_version, line_no, side, account_source, account_no,
                                    account_param, allowed_prefix, amount_kind, with_party)
    SELECT template_publish.code, v_version, x.n, x.l ->> 'side', x.l ->> 'account_source', x.l ->> 'account_no',
           x.l ->> 'account_param', x.l ->> 'allowed_prefix', x.l ->> 'amount_kind',
           coalesce((x.l ->> 'with_party')::boolean, false)
      FROM jsonb_array_elements(template_publish.lines) WITH ORDINALITY x(l, n);

    -- C6.17 (the fixed accounts are held until commit: a deactivation waits, then sees this template, C3.12)
    PERFORM 1 FROM core.account a
      WHERE a.number IN (SELECT tl.account_no FROM core.template_line tl
                          WHERE tl.template_code = template_publish.code AND tl.template_version = v_version
                            AND tl.account_source = 'fixed')
      FOR SHARE;
    SELECT j.account_no INTO v_jacc FROM core.journal j WHERE j.code = template_publish.journal;
    FOR v_l IN SELECT tl.* FROM core.template_line tl
                WHERE tl.template_code = template_publish.code AND tl.template_version = v_version
                ORDER BY tl.line_no LOOP
      IF v_l.account_source = 'fixed' AND NOT core.is_postable(v_l.account_no) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('Account %s can''t take entries (inactive or has sub-accounts)', v_l.account_no),
          HINT = 'SYNC-ECR-03';
      END IF;
      IF v_l.account_source = 'param' AND NOT EXISTS (
           SELECT 1 FROM core.account a
            WHERE a.active AND left(a.number, length(v_l.allowed_prefix)) = v_l.allowed_prefix) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('Account %s not allowed here (expects %s…)', v_l.allowed_prefix, v_l.allowed_prefix),
          HINT = 'SYNC-RULE-02';
      END IF;
      IF v_l.account_source = 'journal' AND v_jacc IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422',
          MESSAGE = format('Account {journal} not allowed here (expects a bank or cash journal…)'),
          HINT = 'SYNC-RULE-02';
      END IF;
    END LOOP;

    -- C6.16
    SELECT count(*) AS n,
           sum(CASE WHEN tl.amount_kind IN ('ht', 'ttc') THEN CASE tl.side WHEN 'D' THEN 1 ELSE -1 END ELSE 0 END) AS h,
           sum(CASE WHEN tl.amount_kind IN ('tva', 'ttc') THEN CASE tl.side WHEN 'D' THEN 1 ELSE -1 END ELSE 0 END) AS t,
           sum(CASE WHEN tl.amount_kind = 'amount' THEN CASE tl.side WHEN 'D' THEN 1 ELSE -1 END ELSE 0 END) AS a
      INTO v_k
      FROM core.template_line tl
     WHERE tl.template_code = template_publish.code AND tl.template_version = v_version;
    IF v_k.n < 2 OR v_k.h <> 0 OR v_k.t <> 0 OR v_k.a <> 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Template doesn''t balance', HINT = 'SYNC-RULE-04';
    END IF;

    PERFORM core.audit('rule', 'template_publish', 'template', template_publish.code || '/' || v_version,
      CASE WHEN v_old.code IS NOT NULL THEN jsonb_build_object('active_version', v_old.version) END,
      (SELECT to_jsonb(t) || jsonb_build_object('lines',
                (SELECT jsonb_agg(to_jsonb(tl) - 'template_code' - 'template_version' ORDER BY tl.line_no)
                   FROM core.template_line tl
                  WHERE tl.template_code = t.code AND tl.template_version = t.version))
         FROM core.template t WHERE t.code = template_publish.code AND t.version = v_version),
      NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN to_json(v_version);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('template_publish', 'template', template_publish.code, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- Retires the active version; no-op when none is active.
CREATE FUNCTION core.template_retire(code text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_ver  int;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF NOT EXISTS (SELECT 1 FROM core.template t WHERE t.code = template_retire.code) THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such template';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.template t SET active = false
     WHERE t.code = template_retire.code AND t.active
    RETURNING t.version INTO v_ver;
    IF v_ver IS NOT NULL THEN
      PERFORM core.audit('rule', 'template_retire', 'template', template_retire.code || '/' || v_ver,
                         jsonb_build_object('active', true), jsonb_build_object('active', false), NULL);
    END IF;
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('template_retire', 'template', template_retire.code, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.tva_rate_on(text, date) OWNER TO sync_engine;
ALTER FUNCTION core.tva_rate_add(text, numeric, date, text) OWNER TO sync_engine;
ALTER FUNCTION core.template_publish(text, text, text, jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.template_retire(text) OWNER TO sync_engine;

-- C11.4
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.tva_code    FOR EACH ROW EXECUTE FUNCTION core.audit_row('rule', 'code');
CREATE TRIGGER y_audit AFTER INSERT ON core.tva_rate              FOR EACH ROW EXECUTE FUNCTION core.audit_row('rule', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.template    FOR EACH ROW EXECUTE FUNCTION core.audit_row('rule', 'code');

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

GRANT EXECUTE ON FUNCTION core.tva_rate_add(text, numeric, date, text) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.template_publish(text, text, text, jsonb), core.template_retire(text) TO finance_manager;

-- migrate:down
