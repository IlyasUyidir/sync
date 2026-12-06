-- migrate:up

-- Triggers on core tables: append-only walls, ledger checks, balance and seal, referential checks,
-- draft versions, audit of row changes. Refusals follow G6.3: ERRCODE 'PT' || HTTP status,
-- MESSAGE = the sentence of section E, HINT = the code.
-- Trigger names start with a letter that sets their firing order (same timing fires in name order).
-- Functions are created as sync_owner; those that must act as sync_engine change owner at the end.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- helpers

-- G3.3: `core.today()` = `coalesce(core.company.demo_today, (now() at time zone 'Africa/Casablanca')::date)`.
CREATE FUNCTION core.today() RETURNS date
  LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
  RETURN coalesce((SELECT c.demo_today FROM core.company c WHERE c.id = 1),
                  (now() AT TIME ZONE 'Africa/Casablanca')::date);

-- C3.8: `core.is_postable(number)` = active and has no sub-account.
CREATE FUNCTION core.is_postable(number text) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.account a WHERE a.number = $1 AND a.active)
     AND NOT EXISTS (SELECT 1 FROM core.account c WHERE c.parent = $1);

-- Amounts in messages: 2 700,00 and −2 700,00 (G2.1).
CREATE FUNCTION core.fmt_amount(a numeric) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN CASE WHEN a < 0 THEN '−' ELSE '' END
      || regexp_replace(split_part(to_char(abs(a), 'FM999999999990.00'), '.', 1), '(\d)(?=(\d{3})+$)', '\1 ', 'g')
      || ',' || split_part(to_char(abs(a), 'FM999999999990.00'), '.', 2);

-- Month of a period in messages: 06/2025.
CREATE FUNCTION core.fmt_period(p_id int) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT to_char(p.starts_on, 'MM/YYYY') FROM core.period p WHERE p.id = p_id);

-- ---------------------------------------------------------------- append-only walls

CREATE FUNCTION core.t_forbid_change() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING ERRCODE = 'PT403',
    MESSAGE = 'Validated records can''t change; use a reversal', HINT = 'SYNC-ECR-00';
END
$$;

-- Core append-only tables (G7.6); plugin tables get the same pair in their own migration.
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.entry FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.entry FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.entry_line FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.entry_line FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.entry_seal FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.entry_seal FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.audit_log FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.audit_log FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.export_log FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.export_log FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.document FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.document FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON core.tva_rate FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON core.tva_rate FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- ---------------------------------------------------------------- created_by

-- A runtime insert takes its maker from the token; a function may name another maker (the system user);
-- rows seeded by a migration keep null.
CREATE FUNCTION core.t_set_created_by() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF NEW.created_by IS NULL THEN
    NEW.created_by := (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER b_created_by BEFORE INSERT ON core.app_user    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.account     FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.party       FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.journal     FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.fiscal_year FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.tva_code    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.tva_rate    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.template    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.document    FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.draft_entry FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();

-- ---------------------------------------------------------------- company

-- C5.5: `demo_today` is set only when `mode = 'demo'` (`SYNC-REF-08`).
CREATE FUNCTION core.t_company_check() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF NEW.demo_today IS NOT NULL AND NEW.mode <> 'demo' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Demo date only in demo mode', HINT = 'SYNC-REF-08';
  END IF;
  IF NOT core.ice_ok(NEW.ice::text) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'ICE key is wrong', HINT = 'SYNC-REF-09';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_check BEFORE INSERT OR UPDATE ON core.company FOR EACH ROW EXECUTE FUNCTION core.t_company_check();

-- ---------------------------------------------------------------- accounts

-- C3.3: An account number matches `^[1-8][0-9]{3,7}$` and is unique (`SYNC-REF-01`, `SYNC-REF-02`).
-- C3.5: `parent` is set by trigger: the longest existing account number that is a prefix of the new one.
-- C3.6: A number longer than 4 digits needs an existing parent (`SYNC-REF-10`).
-- C3.7: A sub-account inherits `needs_party` from its parent.
CREATE FUNCTION core.t_account_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
DECLARE
  p core.account;
BEGIN
  IF NEW.number IS NULL OR NEW.number !~ '^[1-8][0-9]{3,7}$' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Account number must be 4–8 digits, classes 1–8', HINT = 'SYNC-REF-01';
  END IF;
  IF EXISTS (SELECT 1 FROM core.account a WHERE a.number = NEW.number) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
  SELECT a.* INTO p FROM core.account a
   WHERE NEW.number LIKE a.number || '%' AND a.number <> NEW.number
   ORDER BY length(a.number) DESC LIMIT 1;
  IF p.number IS NULL AND length(NEW.number) > 4 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Add the parent account of %s first', NEW.number), HINT = 'SYNC-REF-10';
  END IF;
  NEW.parent := p.number;
  IF p.number IS NOT NULL THEN
    NEW.needs_party := p.needs_party;
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_insert BEFORE INSERT ON core.account FOR EACH ROW EXECUTE FUNCTION core.t_account_insert();

-- A new account placed between an account and its sub-accounts becomes their parent.
CREATE FUNCTION core.t_account_reparent() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
BEGIN
  UPDATE core.account a
     SET parent = NEW.number
   WHERE a.parent IS NOT DISTINCT FROM NEW.parent
     AND a.number LIKE NEW.number || '%'
     AND a.number <> NEW.number;
  RETURN NULL;
END
$$;
CREATE TRIGGER d_reparent AFTER INSERT ON core.account FOR EACH ROW EXECUTE FUNCTION core.t_account_reparent();

-- ---------------------------------------------------------------- parties

-- C4.3: ICE with a wrong key → `SYNC-REF-09`.
-- C4.4: A professional party needs an ICE (`SYNC-REF-03`).
-- C4.5: ICE is unique among active parties; a duplicate is refused with a message naming the existing party.
-- C4.7: Payment terms default 60 days; 0–120 allowed; 121–180 only with `sector_decree_ref` set (`SYNC-REF-06`).
CREATE FUNCTION core.t_party_check() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
DECLARE
  other text;
BEGIN
  IF (NEW.is_professional AND NEW.ice IS NULL)
     OR (NEW.ice IS NOT NULL AND NEW.ice::text !~ '^[0-9]{15}$') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'ICE must be 15 digits for a professional party', HINT = 'SYNC-REF-03';
  END IF;
  IF NOT core.ice_ok(NEW.ice::text) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'ICE key is wrong', HINT = 'SYNC-REF-09';
  END IF;
  IF NEW.payment_terms_days IS NULL OR NEW.payment_terms_days NOT BETWEEN 0 AND 180
     OR (NEW.payment_terms_days > 120 AND NEW.sector_decree_ref IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Payment terms must be 0 to 120 days, or up to 180 with a sector decree', HINT = 'SYNC-REF-06';
  END IF;
  IF NEW.active AND NEW.ice IS NOT NULL THEN
    SELECT p.name INTO other FROM core.party p
     WHERE p.active AND p.ice = NEW.ice AND p.id <> NEW.id
     LIMIT 1;
    IF other IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = format('Already exists: %s has this ICE', other), HINT = 'SYNC-REF-02';
    END IF;
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_check BEFORE INSERT OR UPDATE ON core.party FOR EACH ROW EXECUTE FUNCTION core.t_party_check();

-- ---------------------------------------------------------------- fiscal years and periods

-- C5.16: Fiscal years never overlap; a new year starts the day after the latest year ends (`SYNC-REF-07`).
CREATE FUNCTION core.t_fiscal_year_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
DECLARE
  last_end date;
BEGIN
  SELECT max(f.ends_on) INTO last_end FROM core.fiscal_year f;
  IF last_end IS NOT NULL AND NEW.starts_on <> last_end + 1 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Fiscal years must follow each other without gap', HINT = 'SYNC-REF-07';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_insert BEFORE INSERT ON core.fiscal_year FOR EACH ROW EXECUTE FUNCTION core.t_fiscal_year_insert();

-- C5.19: Periods of a year never overlap, lie inside the year and tile it with no gap (constraint trigger).
-- Checked at commit, once the function that opens a year has written all its periods.
CREATE FUNCTION core.t_periods_tile() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  y core.fiscal_year;
  covered date;
  p record;
BEGIN
  -- NEW has different columns on the two tables: read the year id through jsonb.
  SELECT f.* INTO y FROM core.fiscal_year f
   WHERE f.id = (to_jsonb(NEW) ->> CASE TG_TABLE_NAME WHEN 'fiscal_year' THEN 'id' ELSE 'fiscal_year_id' END)::int;
  covered := y.starts_on - 1;
  FOR p IN SELECT starts_on, ends_on FROM core.period WHERE fiscal_year_id = y.id ORDER BY starts_on LOOP
    IF p.starts_on <> covered + 1 OR p.ends_on > y.ends_on THEN
      RAISE EXCEPTION 'periods of fiscal year % do not tile it (at %)', y.label, p.starts_on;
    END IF;
    covered := p.ends_on;
  END LOOP;
  IF covered <> y.ends_on THEN
    RAISE EXCEPTION 'periods of fiscal year % stop at %, before %', y.label, covered, y.ends_on;
  END IF;
  RETURN NULL;
END
$$;
CREATE CONSTRAINT TRIGGER c_periods_tile AFTER INSERT ON core.fiscal_year
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.t_periods_tile();
CREATE CONSTRAINT TRIGGER c_periods_tile AFTER INSERT OR UPDATE OF fiscal_year_id, starts_on, ends_on ON core.period
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.t_periods_tile();

-- ---------------------------------------------------------------- rules

-- C6.3: Only `taxable` codes have a rate above 0 (`SYNC-RULE-06`).
-- C6.10: A new rate's `valid_from` must be after `ends_on` of the latest closed period (`SYNC-RULE-03`); future dates are allowed.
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
  IF NEW.valid_from <= (SELECT max(p.ends_on) FROM core.period p WHERE p.status = 'closed') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'A new rate can''t start inside a closed month', HINT = 'SYNC-RULE-03';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_insert BEFORE INSERT ON core.tva_rate FOR EACH ROW EXECUTE FUNCTION core.t_tva_rate_insert();

-- ---------------------------------------------------------------- drafts

-- C5.12: Only the `system` user writes drafts in journal `AN`.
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

-- C7.6: A trigger adds 1 to `version` on every edit of the draft or its lines.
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
CREATE FUNCTION core.t_draft_lines_version() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    UPDATE core.draft_entry d SET version = d.version + 1 WHERE d.id IN (SELECT draft_id FROM new_rows);
  ELSIF TG_OP = 'DELETE' THEN
    UPDATE core.draft_entry d SET version = d.version + 1 WHERE d.id IN (SELECT draft_id FROM old_rows);
  ELSE
    UPDATE core.draft_entry d SET version = d.version + 1
     WHERE d.id IN (SELECT draft_id FROM new_rows UNION SELECT draft_id FROM old_rows);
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

-- C7.7: A draft has at most 500 lines (`SYNC-ECR-14`).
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

-- ---------------------------------------------------------------- ledger

-- C8.28: Ledger trigger `BEFORE INSERT ON core.entry`: date ≤ today, period open, fiscal year open (`SYNC-ECR-08`, `SYNC-ECR-06`, `SYNC-ECR-07`).
-- C10.6: A closed period takes no new entry, whatever the caller (`SYNC-ECR-06`).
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
    RAISE EXCEPTION 'entry dated % belongs to fiscal year %, not %', NEW.entry_date, y.id, NEW.fiscal_year_id;
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_insert BEFORE INSERT ON core.entry FOR EACH ROW EXECUTE FUNCTION core.t_entry_insert();

-- C8.29: Ledger trigger `BEFORE INSERT ON core.entry_line`: account postable; party present when `needs_party`.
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

-- C8.30: Deferred constraint trigger `a_balance` (`AFTER INSERT ON core.entry DEFERRABLE INITIALLY DEFERRED`): ≥ 2 lines, debit = credit, bank or cash journal touches its account.
-- C5.11: An entry in a bank or cash journal has at least one line on that journal's account or one of its sub-accounts (`SYNC-ECR-13`).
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

-- C12.4: The seal is written by deferred constraint trigger `z_seal` on `AFTER INSERT ON core.entry`, after all the entry's lines exist and after `a_balance`; it runs last by name order.
-- C12.5: `z_seal` takes the seal lock, reads the last seal and inserts `core.entry_seal` with its hash per C12.2 over `core.entry_canonical(entry_id)`.
-- Advisory lock keys (C12.9): seal = (1, 1), audit = (1, 2).
CREATE FUNCTION core.t_entry_seal() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  prev bytea;
BEGIN
  PERFORM pg_advisory_xact_lock(1, 1);
  SELECT s.hash INTO prev FROM core.entry_seal s ORDER BY s.id DESC LIMIT 1;
  INSERT INTO core.entry_seal (entry_id, prev_hash, hash)
  VALUES (NEW.id, prev, sha256(coalesce(prev, ''::bytea) || core.entry_canonical(NEW.id)));
  RETURN NULL;
END
$$;
CREATE CONSTRAINT TRIGGER z_seal AFTER INSERT ON core.entry
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.t_entry_seal();

-- ---------------------------------------------------------------- audit of row changes

-- C11.4: The generic trigger `core.audit_row()` on referential, rule, user, fiscal year, period and draft tables calls `core.audit` with `to_jsonb(OLD)` and `to_jsonb(NEW)` minus every `*_hash` column.
-- C4.9: Every party edit is audited with before and after values.
-- C3.2: `accountant` and `finance_manager` add sub-accounts, edit labels (audited) and deactivate accounts.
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
    SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}') INTO b
      FROM jsonb_each(to_jsonb(OLD)) e WHERE e.key NOT LIKE '%\_hash';
  END IF;
  IF TG_OP <> 'DELETE' THEN
    SELECT coalesce(jsonb_object_agg(e.key, e.value), '{}') INTO a
      FROM jsonb_each(to_jsonb(NEW)) e WHERE e.key NOT LIKE '%\_hash';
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

CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.company     FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.account     FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'number');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.party       FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.journal     FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'code');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.tva_code    FOR EACH ROW EXECUTE FUNCTION core.audit_row('rule', 'code');
CREATE TRIGGER y_audit AFTER INSERT ON core.tva_rate              FOR EACH ROW EXECUTE FUNCTION core.audit_row('rule', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.template    FOR EACH ROW EXECUTE FUNCTION core.audit_row('rule', 'code');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.app_user    FOR EACH ROW EXECUTE FUNCTION core.audit_row('admin', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.fiscal_year FOR EACH ROW EXECUTE FUNCTION core.audit_row('period', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.period      FOR EACH ROW EXECUTE FUNCTION core.audit_row('period', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.draft_entry FOR EACH ROW EXECUTE FUNCTION core.audit_row('draft', 'id');

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.today() OWNER TO sync_engine;
ALTER FUNCTION core.t_account_reparent() OWNER TO sync_engine;
ALTER FUNCTION core.t_draft_journal() OWNER TO sync_engine;
ALTER FUNCTION core.t_periods_tile() OWNER TO sync_engine;
ALTER FUNCTION core.t_draft_lines_version() OWNER TO sync_engine;
ALTER FUNCTION core.t_entry_balance() OWNER TO sync_engine;
ALTER FUNCTION core.t_entry_seal() OWNER TO sync_engine;
ALTER FUNCTION core.audit_row() OWNER TO sync_engine;

-- Helpers called inside trigger functions run with the caller's privileges.
GRANT EXECUTE ON FUNCTION core.is_postable(text), core.fmt_amount(numeric), core.fmt_period(int) TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- migrate:down
