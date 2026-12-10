-- migrate:up

-- Company, accounts, parties, journals, fiscal years, periods. Rules: docs/build/core/referentials.md.

SET LOCAL ROLE sync_owner;

-- ---------------------------------------------------------------- tables

-- C4.2
-- (CASE, not AND: SQL does not promise AND evaluates left to right, and ''::numeric would raise.)
CREATE FUNCTION core.ice_ok(ice text) RETURNS boolean
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN CASE
    WHEN ice IS NULL THEN true
    WHEN ice ~ '^[0-9]{15}$' THEN ice::numeric % 97 = 0
    ELSE false
  END;

-- Check constraints run with the inserting role's privileges.
GRANT EXECUTE ON FUNCTION core.ice_ok(text) TO sync_engine, accountant, finance_manager;

-- C5.1, C5.2
CREATE TABLE core.company (
  id            smallint PRIMARY KEY CHECK (id = 1),
  name          text NOT NULL,
  legal_form    text,
  address       text,
  city          text,
  ice           char(15) CHECK (core.ice_ok(ice)),
  if_number     text,
  rc_number     text,
  tp_number     text,
  cnss_number   text,
  capital       numeric(14,2) CHECK (capital >= 0),
  phone         text,
  email         text,
  mode          text NOT NULL DEFAULT 'live' CHECK (mode IN ('live', 'demo')),
  demo_today    date,
  CHECK (mode = 'demo' OR demo_today IS NULL)
);

CREATE TABLE core.account (
  number       text PRIMARY KEY CHECK (number ~ '^[1-8][0-9]{3,7}$'),
  label        text NOT NULL,
  class        smallint GENERATED ALWAYS AS (left(number, 1)::smallint) STORED,
  parent       text REFERENCES core.account,
  needs_party  boolean NOT NULL DEFAULT false,
  active       boolean NOT NULL DEFAULT true,
  created_at   timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by   uuid REFERENCES core.app_user,
  CHECK (parent IS NULL OR (number LIKE parent || '%' AND number <> parent))
);

CREATE INDEX account_parent_idx ON core.account (parent);

-- C4.1
CREATE TABLE core.party (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind                text NOT NULL CHECK (kind IN ('customer', 'supplier', 'both')),
  name                text NOT NULL,
  is_professional     boolean NOT NULL DEFAULT true,
  ice                 char(15) CHECK (core.ice_ok(ice)),
  if_number           text,
  rc_number           text,
  address             text,
  city                text,
  contact_name        text,
  email               text,
  phone               text,
  payment_terms_days  int NOT NULL DEFAULT 60 CHECK (payment_terms_days BETWEEN 0 AND 180),
  sector_decree_ref   text,
  active              boolean NOT NULL DEFAULT true,
  created_at          timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by          uuid REFERENCES core.app_user,
  CHECK (NOT is_professional OR ice IS NOT NULL),
  CHECK (payment_terms_days <= 120 OR nullif(btrim(sector_decree_ref), '') IS NOT NULL)
);

CREATE UNIQUE INDEX party_ice_active_key ON core.party (ice) WHERE active AND ice IS NOT NULL;

-- C5.8, C5.10
CREATE TABLE core.journal (
  code         text PRIMARY KEY CHECK (code ~ '^[A-Z]{2,4}$'),
  label        text NOT NULL,
  kind         text NOT NULL CHECK (kind IN ('purchases', 'sales', 'bank', 'cash', 'general', 'opening')),
  account_no   text REFERENCES core.account,
  system_only  boolean NOT NULL DEFAULT false,
  active       boolean NOT NULL DEFAULT true,
  created_at   timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by   uuid REFERENCES core.app_user,
  CHECK ((kind IN ('bank', 'cash')) = (account_no IS NOT NULL))
);

-- C5.15
CREATE TABLE core.fiscal_year (
  id          int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  label       text NOT NULL UNIQUE,
  starts_on   date NOT NULL,
  ends_on     date NOT NULL,
  status      text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  closed_at   timestamptz,
  closed_by   uuid REFERENCES core.app_user,
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by  uuid REFERENCES core.app_user,
  CHECK (ends_on >= (starts_on + interval '1 month' - interval '1 day')::date),
  CHECK (ends_on <  (starts_on + interval '24 months')::date),
  CHECK ((status = 'closed') = (closed_at IS NOT NULL)),
  EXCLUDE USING gist (daterange(starts_on, ends_on, '[]') WITH &&)
);

-- C5.17
CREATE UNIQUE INDEX fiscal_year_one_open_key ON core.fiscal_year (status) WHERE status = 'open';

CREATE TABLE core.period (
  id              int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  fiscal_year_id  int NOT NULL REFERENCES core.fiscal_year,
  starts_on       date NOT NULL,
  ends_on         date NOT NULL,
  status          text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  closed_at       timestamptz,
  closed_by       uuid REFERENCES core.app_user,
  CHECK (ends_on >= starts_on),
  UNIQUE (fiscal_year_id, starts_on),
  EXCLUDE USING gist (daterange(starts_on, ends_on, '[]') WITH &&)
);

-- ---------------------------------------------------------------- grants

-- C5.4
GRANT SELECT ON core.company TO sync_engine, accountant, finance_manager, auditor;
GRANT UPDATE (name, legal_form, address, city, ice, if_number, rc_number, tp_number, cnss_number,
              capital, phone, email)
  ON core.company TO sync_engine;

-- C3.4, R.40
GRANT SELECT ON core.account, core.party TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT (number, label) ON core.account TO accountant, finance_manager;
GRANT UPDATE (label, active) ON core.account TO accountant, finance_manager;
GRANT UPDATE (parent) ON core.account TO sync_engine;
GRANT INSERT (kind, name, is_professional, ice, if_number, rc_number, address, city, contact_name,
              email, phone, payment_terms_days, sector_decree_ref)
  ON core.party TO accountant, finance_manager;
GRANT UPDATE (kind, name, is_professional, ice, if_number, rc_number, address, city, contact_name,
              email, phone, payment_terms_days, sector_decree_ref, active)
  ON core.party TO accountant, finance_manager;
GRANT SELECT ON core.journal, core.fiscal_year, core.period
  TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT ON core.journal, core.fiscal_year, core.period TO sync_engine;
GRANT UPDATE (label, active) ON core.journal TO sync_engine;
GRANT UPDATE (status, closed_at, closed_by) ON core.fiscal_year, core.period TO sync_engine;

-- ---------------------------------------------------------------- row security

ALTER TABLE core.company         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.account         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.party           ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.journal         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.fiscal_year     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.period          ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- company: books readers read; functions update; the demo loader's function (owned by sync_owner) sets the clock.
-- P3.7
CREATE POLICY sync_owner_insert ON core.company FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select     ON core.company FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_update     ON core.company FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY sync_owner_select      ON core.company FOR SELECT TO sync_owner USING (true);
CREATE POLICY sync_owner_update      ON core.company FOR UPDATE TO sync_owner USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.company FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.company FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.company FOR SELECT TO auditor USING (true);

-- R.32
-- P3.7
CREATE POLICY sync_owner_insert ON core.account FOR INSERT TO sync_owner WITH CHECK (true);
-- P3.7
-- The insert trigger reads the tree to find the parent of each seeded account.
CREATE POLICY sync_owner_select ON core.account FOR SELECT TO sync_owner USING (true);
CREATE POLICY sync_engine_select     ON core.account FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_update     ON core.account FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.account FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.account FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.account FOR SELECT TO auditor USING (true);
CREATE POLICY accountant_insert      ON core.account FOR INSERT TO accountant WITH CHECK (length(number) > 4);
CREATE POLICY finance_manager_insert ON core.account FOR INSERT TO finance_manager WITH CHECK (length(number) > 4);
CREATE POLICY accountant_update      ON core.account FOR UPDATE TO accountant USING (true) WITH CHECK (true);
CREATE POLICY finance_manager_update ON core.account FOR UPDATE TO finance_manager USING (true) WITH CHECK (true);

CREATE POLICY sync_engine_select     ON core.party FOR SELECT TO sync_engine USING (true);
CREATE POLICY accountant_select      ON core.party FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.party FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.party FOR SELECT TO auditor USING (true);
CREATE POLICY accountant_insert      ON core.party FOR INSERT TO accountant WITH CHECK (true);
CREATE POLICY finance_manager_insert ON core.party FOR INSERT TO finance_manager WITH CHECK (true);
CREATE POLICY accountant_update      ON core.party FOR UPDATE TO accountant USING (true) WITH CHECK (true);
CREATE POLICY finance_manager_update ON core.party FOR UPDATE TO finance_manager USING (true) WITH CHECK (true);

-- P3.7
CREATE POLICY sync_owner_insert ON core.journal FOR INSERT TO sync_owner WITH CHECK (true);
CREATE POLICY sync_engine_select     ON core.journal FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.journal FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update     ON core.journal FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.journal FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.journal FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.journal FOR SELECT TO auditor USING (true);

CREATE POLICY sync_engine_select     ON core.fiscal_year FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.fiscal_year FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update     ON core.fiscal_year FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.fiscal_year FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.fiscal_year FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.fiscal_year FOR SELECT TO auditor USING (true);

CREATE POLICY sync_engine_select     ON core.period FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.period FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update     ON core.period FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.period FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.period FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.period FOR SELECT TO auditor USING (true);

-- ---------------------------------------------------------------- helpers

-- G3.3
CREATE FUNCTION core.today() RETURNS date
  LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
  RETURN coalesce((SELECT c.demo_today FROM core.company c WHERE c.id = 1),
                  (now() AT TIME ZONE 'Africa/Casablanca')::date);

-- C3.8
CREATE FUNCTION core.is_postable(number text) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.account a WHERE a.number = $1 AND a.active)
     AND NOT EXISTS (SELECT 1 FROM core.account c WHERE c.parent = $1);

-- Month of a period in messages: 06/2025.
CREATE FUNCTION core.fmt_period(p_id int) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN (SELECT to_char(p.starts_on, 'MM/YYYY') FROM core.period p WHERE p.id = p_id);

-- ---------------------------------------------------------------- triggers

CREATE TRIGGER b_created_by BEFORE INSERT ON core.account     FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.party       FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.journal     FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();
CREATE TRIGGER b_created_by BEFORE INSERT ON core.fiscal_year FOR EACH ROW EXECUTE FUNCTION core.t_set_created_by();

-- C5.5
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

-- C3.3, C3.5, C3.6, C3.7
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
  -- C3.3, C3.5
  PERFORM pg_advisory_xact_lock(hashtext('account_tree'));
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

-- C4.3, C4.4, C4.5, C4.7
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
     OR (NEW.payment_terms_days > 120 AND nullif(btrim(NEW.sector_decree_ref), '') IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Payment terms must be 0 to 120 days, or up to 180 with a sector decree', HINT = 'SYNC-REF-06';
  END IF;
  IF NEW.active AND NEW.ice IS NOT NULL THEN
    -- C4.5
    PERFORM pg_advisory_xact_lock(hashtext('party_ice:' || NEW.ice::text));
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

-- C5.16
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

-- C5.19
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

-- ---------------------------------------------------------------- company and journals

-- C5.23
CREATE FUNCTION core.company_update(fields jsonb) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  f jsonb := company_update.fields;
  k text;
BEGIN
  PERFORM core.me_as('finance_manager');
  IF jsonb_typeof(f) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'fields must be a JSON object';
  END IF;
  FOR k IN SELECT jsonb_object_keys(f) LOOP
    IF k IN ('mode', 'demo_today') THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
    ELSIF k NOT IN ('name', 'legal_form', 'address', 'city', 'ice', 'if_number', 'rc_number', 'tp_number',
                    'cnss_number', 'capital', 'phone', 'email') THEN
      RAISE EXCEPTION USING ERRCODE = 'undefined_column', MESSAGE = format('Unknown company field %s', k);
    END IF;
  END LOOP;
  -- C5.3
  -- Blank text becomes null; the row trigger writes the audit row.
  UPDATE core.company c SET
    name        = CASE WHEN f ? 'name'        THEN nullif(btrim(f ->> 'name'), '')        ELSE c.name END,
    legal_form  = CASE WHEN f ? 'legal_form'  THEN nullif(btrim(f ->> 'legal_form'), '')  ELSE c.legal_form END,
    address     = CASE WHEN f ? 'address'     THEN nullif(btrim(f ->> 'address'), '')     ELSE c.address END,
    city        = CASE WHEN f ? 'city'        THEN nullif(btrim(f ->> 'city'), '')        ELSE c.city END,
    ice         = CASE WHEN f ? 'ice'         THEN nullif(btrim(f ->> 'ice'), '')         ELSE c.ice END,
    if_number   = CASE WHEN f ? 'if_number'   THEN nullif(btrim(f ->> 'if_number'), '')   ELSE c.if_number END,
    rc_number   = CASE WHEN f ? 'rc_number'   THEN nullif(btrim(f ->> 'rc_number'), '')   ELSE c.rc_number END,
    tp_number   = CASE WHEN f ? 'tp_number'   THEN nullif(btrim(f ->> 'tp_number'), '')   ELSE c.tp_number END,
    cnss_number = CASE WHEN f ? 'cnss_number' THEN nullif(btrim(f ->> 'cnss_number'), '') ELSE c.cnss_number END,
    capital     = CASE WHEN f ? 'capital'     THEN (f ->> 'capital')::numeric             ELSE c.capital END,
    phone       = CASE WHEN f ? 'phone'       THEN nullif(btrim(f ->> 'phone'), '')       ELSE c.phone END,
    email       = CASE WHEN f ? 'email'       THEN nullif(btrim(f ->> 'email'), '')       ELSE c.email END
   WHERE c.id = 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No company profile';
  END IF;
END
$$;

-- C5.6
CREATE FUNCTION core.company_ready_for_sales() RETURNS SETOF text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT x.field
    FROM (VALUES (1, 'ICE'), (2, 'IF'), (3, 'RC'), (4, 'address')) x(n, field)
    LEFT JOIN core.company c ON c.id = 1
   WHERE nullif(btrim(CASE x.field WHEN 'ICE' THEN c.ice::text WHEN 'IF' THEN c.if_number
                                   WHEN 'RC' THEN c.rc_number ELSE c.address END), '') IS NULL
   ORDER BY x.n;
$$;

-- C5.22
CREATE FUNCTION core.journal_create(code text, label text, kind text, account_no text DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  -- C5.9
  INSERT INTO core.journal (code, label, kind, account_no)
  VALUES (journal_create.code, btrim(journal_create.label), journal_create.kind, journal_create.account_no)
  ON CONFLICT (code) DO NOTHING;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
END
$$;

-- Null arguments keep the current value.
CREATE FUNCTION core.journal_update(code text, label text DEFAULT NULL, active boolean DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('finance_manager');
  UPDATE core.journal j
     SET label  = coalesce(nullif(btrim(journal_update.label), ''), j.label),
         active = coalesce(journal_update.active, j.active)
   WHERE j.code = journal_update.code;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such journal';
  END IF;
END
$$;

-- ---------------------------------------------------------------- fiscal years

-- C5.21
CREATE FUNCTION core.fiscal_year_open(label text, starts_on date, ends_on date) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_id  int;
  v_s   date;
  v_e   date;
  v_n   int := 0;
BEGIN
  PERFORM core.me_as('finance_manager');
  -- C5.13
  PERFORM pg_advisory_xact_lock(hashtext('fiscal_year_open'));
  IF EXISTS (SELECT 1 FROM core.fiscal_year) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
  PERFORM set_config('sync.audited', 'on', true);
  INSERT INTO core.fiscal_year (label, starts_on, ends_on)
  VALUES (btrim(fiscal_year_open.label), fiscal_year_open.starts_on, fiscal_year_open.ends_on)
  RETURNING id INTO v_id;
  -- C5.20, C5.18
  v_s := fiscal_year_open.starts_on;
  WHILE v_s <= fiscal_year_open.ends_on LOOP
    v_e := least((date_trunc('month', v_s) + interval '1 month' - interval '1 day')::date, fiscal_year_open.ends_on);
    INSERT INTO core.period (fiscal_year_id, starts_on, ends_on) VALUES (v_id, v_s, v_e);
    v_n := v_n + 1;
    v_s := v_e + 1;
  END LOOP;
  PERFORM core.audit('period', 'fiscal_year_open', 'fiscal_year', v_id::text, NULL,
                     jsonb_build_object('label', btrim(fiscal_year_open.label), 'starts_on', fiscal_year_open.starts_on,
                                        'ends_on', fiscal_year_open.ends_on, 'periods', v_n), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- ---------------------------------------------------------------- deactivation checks

-- C3.12 (balance, template lines and journal defaults; a bank account is its journal's default, F5.35).
-- Sub-accounts count with the account: their balance rolls up by number prefix.
CREATE FUNCTION core.t_account_deactivate() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_bal  numeric;
  v_used text;
BEGIN
  -- C3.12, C8.15
  PERFORM 1 FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id AND y.status = 'open'
   ORDER BY p.id FOR UPDATE OF p;
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_bal
    FROM core.entry_line l
    JOIN core.entry e ON e.id = l.entry_id
    JOIN core.fiscal_year y ON y.id = e.fiscal_year_id AND y.status = 'open'
   WHERE left(l.account_no, length(NEW.number)) = NEW.number;
  IF v_bal <> 0 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = format('Account still has a balance of %s', core.fmt_amount(v_bal)), HINT = 'SYNC-REF-04';
  END IF;
  SELECT 'template ' || tl.template_code INTO v_used
    FROM core.template_line tl
    JOIN core.template t ON t.code = tl.template_code AND t.version = tl.template_version AND t.active
   WHERE tl.account_no = NEW.number OR tl.allowed_prefix = NEW.number
   ORDER BY tl.template_code LIMIT 1;
  IF v_used IS NULL THEN
    SELECT 'journal ' || j.code INTO v_used FROM core.journal j WHERE j.account_no = NEW.number ORDER BY j.code LIMIT 1;
  END IF;
  IF v_used IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = format('Account is in use by %s', v_used), HINT = 'SYNC-REF-04';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_deactivate BEFORE UPDATE OF active ON core.account
  FOR EACH ROW WHEN (OLD.active AND NOT NEW.active) EXECUTE FUNCTION core.t_account_deactivate();

-- ---------------------------------------------------------------- reports

CREATE FUNCTION core.t_party_deactivate() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_bal numeric;
BEGIN
  -- C4.8, C8.15
  PERFORM 1 FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id AND y.status = 'open'
   ORDER BY p.id FOR UPDATE OF p;
  SELECT b.balance INTO v_bal FROM core.party_balance(NEW.id, core.today()) b
   WHERE b.balance <> 0 ORDER BY b.account_no LIMIT 1;
  IF v_bal IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = format('Party still has a balance of %s', core.fmt_amount(v_bal)), HINT = 'SYNC-REF-05';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER c_deactivate BEFORE UPDATE OF active ON core.party
  FOR EACH ROW WHEN (OLD.active AND NOT NEW.active) EXECUTE FUNCTION core.t_party_deactivate();

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

ALTER FUNCTION core.today() OWNER TO sync_engine;
ALTER FUNCTION core.t_account_reparent() OWNER TO sync_engine;
ALTER FUNCTION core.t_periods_tile() OWNER TO sync_engine;
ALTER FUNCTION core.company_update(jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.company_ready_for_sales() OWNER TO sync_engine;
ALTER FUNCTION core.journal_create(text, text, text, text) OWNER TO sync_engine;
ALTER FUNCTION core.journal_update(text, text, boolean) OWNER TO sync_engine;
ALTER FUNCTION core.fiscal_year_open(text, date, date) OWNER TO sync_engine;
ALTER FUNCTION core.t_account_deactivate() OWNER TO sync_engine;
ALTER FUNCTION core.t_party_deactivate() OWNER TO sync_engine;

-- C11.4
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.company     FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.account     FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'number');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.party       FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.journal     FOR EACH ROW EXECUTE FUNCTION core.audit_row('referential', 'code');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.fiscal_year FOR EACH ROW EXECUTE FUNCTION core.audit_row('period', 'id');
CREATE TRIGGER y_audit AFTER INSERT OR UPDATE ON core.period      FOR EACH ROW EXECUTE FUNCTION core.audit_row('period', 'id');

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- Helpers called inside trigger functions run with the caller's privileges.
GRANT EXECUTE ON FUNCTION core.is_postable(text), core.fmt_period(int) TO sync_engine;
GRANT EXECUTE ON FUNCTION core.company_update(jsonb) TO finance_manager;
GRANT EXECUTE ON FUNCTION core.company_ready_for_sales() TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION core.journal_create(text, text, text, text), core.journal_update(text, text, boolean)
  TO finance_manager;
GRANT EXECUTE ON FUNCTION core.fiscal_year_open(text, date, date) TO finance_manager;

-- migrate:down
