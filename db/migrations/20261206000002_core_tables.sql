-- migrate:up

-- Core tables, constraints, indexes, grants and row security.
-- Triggers (walls, numbering helpers, audit) come in core_walls; functions in core_functions.
-- Policy names: <role>_<command>. Grants are column-level wherever a role may write only some columns.
-- Tables a user writes carry created_at and created_by; created_by is null only for rows seeded by a migration.

CREATE SCHEMA core AUTHORIZATION sync_owner;
SET LOCAL ROLE sync_owner;

GRANT USAGE ON SCHEMA core TO
  sync_engine, anon, accountant, finance_manager, auditor, sysadmin,
  sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd, sync_ops;

-- ---------------------------------------------------------------- types

-- N.1 (enum part): app roles of users.
CREATE TYPE core.app_role AS ENUM ('accountant', 'finance_manager', 'auditor', 'sysadmin', 'system');

-- N.6: Draft statuses (`core.draft_status`): `draft`, `submitted`, `rejected`, `posted`, `discarded`.
CREATE TYPE core.draft_status AS ENUM ('draft', 'submitted', 'rejected', 'posted', 'discarded');

-- C15.9: Export kinds: `trial_balance`, `general_ledger`, `journal`, `cpc`, `bilan`, `tva_return`, `aged_balance`, `bank_reconciliation`, `invoice`, `ledger_csv`, `inventory_book`, `party_data`, `audit_extract`, `security_log`.
CREATE DOMAIN core.export_kind AS text CHECK (VALUE IN (
  'trial_balance', 'general_ledger', 'journal', 'cpc', 'bilan', 'tva_return', 'aged_balance',
  'bank_reconciliation', 'invoice', 'ledger_csv', 'inventory_book', 'party_data', 'audit_extract',
  'security_log'));

-- ---------------------------------------------------------------- helpers used by constraints

-- C4.2: `core.ice_ok(ice)` = null, or 15 digits with `ice::numeric % 97 = 0`; used by `core.company` and `core.party`.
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

-- ---------------------------------------------------------------- 3.1 company

-- C5.1: `core.company` has exactly one row (`id = 1`).
-- C5.2: Company fields: name, legal form, address, city, ICE, IF, RC, TP, CNSS, capital, phone, email, `mode` (`live` or `demo`), `demo_today`.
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

-- ---------------------------------------------------------------- 3.2 users and sessions

-- R.1: Each user has exactly one role.
CREATE TABLE core.app_user (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email                 text NOT NULL,
  full_name             text NOT NULL,
  role                  core.app_role NOT NULL,
  password_hash         text NOT NULL,
  must_change_password  boolean NOT NULL DEFAULT true,
  password_changed_at   timestamptz,
  active                boolean NOT NULL DEFAULT true,
  created_at            timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by            uuid REFERENCES core.app_user
);
-- C2.16: `core.app_user.email` is unique on `lower(email)`.
CREATE UNIQUE INDEX app_user_email_key ON core.app_user (lower(email));

CREATE TABLE core.session (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id               uuid NOT NULL REFERENCES core.app_user,
  refresh_hash          bytea NOT NULL UNIQUE CHECK (length(refresh_hash) = 32),
  prev_refresh_hash     bytea CHECK (length(prev_refresh_hash) = 32),
  rotated_at            timestamptz,
  created_at            timestamptz NOT NULL DEFAULT clock_timestamp(),
  last_refresh_at       timestamptz NOT NULL DEFAULT clock_timestamp(),
  expires_at            timestamptz NOT NULL,
  must_change_password  boolean NOT NULL,
  revoked_at            timestamptz,
  revoked_reason        text CHECK (revoked_reason IN (
                          'logout', 'password_change', 'password_reset', 'role_change',
                          'deactivated', 'admin', 'refresh_reuse', 'superseded')),
  ip                    inet,
  user_agent            text CHECK (length(user_agent) <= 200),
  CHECK ((revoked_at IS NULL) = (revoked_reason IS NULL)),
  CHECK ((prev_refresh_hash IS NULL) = (rotated_at IS NULL))
);
CREATE INDEX session_user_live_idx ON core.session (user_id) WHERE revoked_at IS NULL;

CREATE TABLE core.login_guard (
  email_lower   text NOT NULL,
  ip            inet NOT NULL,
  failures      smallint NOT NULL CHECK (failures >= 0),
  window_start  timestamptz NOT NULL,
  locked_until  timestamptz,
  PRIMARY KEY (email_lower, ip)
);

CREATE TABLE core.jwt_key (
  id      smallint PRIMARY KEY CHECK (id = 1),
  secret  bytea NOT NULL CHECK (length(secret) >= 32)
);

-- ---------------------------------------------------------------- 3.3 chart of accounts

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

-- ---------------------------------------------------------------- 3.4 parties

-- C4.1: Party fields: kind (`customer`, `supplier`, `both`), name, professional yes/no, ICE, IF, RC, address, city, contact name, email, phone, payment terms in days, sector decree ref, active.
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
  CHECK (payment_terms_days <= 120 OR sector_decree_ref IS NOT NULL)
);
CREATE UNIQUE INDEX party_ice_active_key ON core.party (ice) WHERE active AND ice IS NOT NULL;

-- ---------------------------------------------------------------- 3.5 journals, fiscal years, periods

-- C5.8: Journal kinds: `purchases`, `sales`, `bank`, `cash`, `general`, `opening`.
-- C5.10: A journal of kind `bank` or `cash` has a default account; other kinds have none.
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

-- C5.15: A fiscal year lasts 1 to 24 months.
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
-- C5.17: At most one fiscal year is `open`.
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

CREATE TABLE core.journal_counter (
  fiscal_year_id  int NOT NULL REFERENCES core.fiscal_year,
  journal_code    text NOT NULL REFERENCES core.journal,
  last_number     int NOT NULL DEFAULT 0 CHECK (last_number >= 0),
  PRIMARY KEY (fiscal_year_id, journal_code)
);

-- ---------------------------------------------------------------- 3.6 rules

-- C6.2: Treatments: `taxable`, `exempt_with_deduction`, `exempt_without_deduction`, `export`, `suspension`, `out_of_scope`.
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

-- C6.5: Rates are rows of `core.tva_rate (code, rate, valid_from, label)`, unique per (code, valid_from).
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

-- C6.13: Template line: side `D` or `C`; account source `fixed` (an account), `journal` (the journal's account) or `param` (chosen by the user under `allowed_prefix`); amount kind `ht`, `tva`, `ttc` or `amount`; `with_party` yes/no.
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

-- ---------------------------------------------------------------- 3.7 documents

CREATE TABLE core.document (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  filename    text NOT NULL CHECK (length(filename) BETWEEN 1 AND 200),
  mime        text NOT NULL CHECK (mime IN ('application/pdf', 'image/jpeg', 'image/png')),
  size_bytes  int NOT NULL CHECK (size_bytes BETWEEN 1 AND 5242880),
  sha256      bytea NOT NULL UNIQUE CHECK (length(sha256) = 32),
  content     bytea NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by  uuid REFERENCES core.app_user,
  CHECK (octet_length(content) = size_bytes)
);

-- ---------------------------------------------------------------- 3.8 drafts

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

-- C7.8: Draft lines: one of debit or credit is above 0, the other is 0.
CREATE TABLE core.draft_line (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  draft_id    uuid NOT NULL REFERENCES core.draft_entry ON DELETE CASCADE,
  line_no     smallint NOT NULL CHECK (line_no BETWEEN 1 AND 500),
  account_no  text NOT NULL REFERENCES core.account,
  party_id    uuid REFERENCES core.party,
  label       text,
  tax_code    text REFERENCES core.tva_code,
  debit       numeric(14,2) NOT NULL DEFAULT 0,
  credit      numeric(14,2) NOT NULL DEFAULT 0,
  CHECK (debit >= 0 AND credit >= 0 AND ((debit = 0) <> (credit = 0))),
  UNIQUE (draft_id, line_no)
);

-- ---------------------------------------------------------------- 3.9 ledger

-- C9.6: "Reversed" is never stored: an entry is reversed when a `core.entry` row has `reverses_entry_id` = its id.
CREATE TABLE core.entry (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  fiscal_year_id     int NOT NULL REFERENCES core.fiscal_year,
  journal_code       text NOT NULL REFERENCES core.journal,
  number             int NOT NULL CHECK (number >= 1),
  ref                text GENERATED ALWAYS AS (journal_code || '-' || lpad(number::text, 4, '0')) STORED,
  entry_date         date NOT NULL,
  label              text NOT NULL,
  piece_ref          text NOT NULL,
  document_id        uuid REFERENCES core.document,
  -- C9.7: `core.entry.reverses_entry_id` is unique: at most one reversal per entry.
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
  -- C8.24: `core.entry.created_by` (maker) ≠ `core.entry.validated_by` (checker) by check constraint.
  CHECK (created_by <> validated_by),
  CHECK (reverses_entry_id IS NULL OR reverses_entry_id <> id)
);

CREATE TABLE core.entry_line (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  entry_id    bigint NOT NULL REFERENCES core.entry,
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

-- C13.14: Indexes: `core.entry_line (account_no)`, `(party_id)`, `(entry_id)`; `core.entry (entry_date)`, `(journal_code)`, `(fiscal_year_id, entry_date)`.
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

-- ---------------------------------------------------------------- 3.10 audit trail

-- N.14: Audit categories: `security`, `admin`, `referential`, `rule`, `draft`, `ledger`, `period`, `plugin`, `export`, `refusal`.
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
CREATE INDEX audit_log_at_idx ON core.audit_log (at);
CREATE INDEX audit_log_user_idx ON core.audit_log (user_id);
CREATE INDEX audit_log_action_idx ON core.audit_log (action);
CREATE INDEX audit_log_category_idx ON core.audit_log (category);
CREATE INDEX audit_log_object_idx ON core.audit_log (object_type, object_id);

-- ---------------------------------------------------------------- 3.11 exports

CREATE TABLE core.export_log (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at            timestamptz NOT NULL DEFAULT clock_timestamp(),
  user_id       uuid NOT NULL REFERENCES core.app_user,
  role          core.app_role NOT NULL,
  kind          core.export_kind NOT NULL,
  params        jsonb NOT NULL CHECK (jsonb_typeof(params) = 'object'),
  period_from   date,
  period_to     date,
  upto_seal_id  bigint REFERENCES core.entry_seal,
  head_hash     bytea CHECK (length(head_hash) = 32),
  copy_no       int NOT NULL DEFAULT 1 CHECK (copy_no >= 1),
  CHECK (period_from IS NULL OR period_to IS NULL OR period_from <= period_to)
);
CREATE INDEX export_log_user_idx ON core.export_log (user_id);

CREATE TABLE core.export_role (
  kind  core.export_kind NOT NULL,
  role  core.app_role NOT NULL CHECK (role <> 'system'),
  PRIMARY KEY (kind, role)
);

-- ---------------------------------------------------------------- 3.12 plugin registry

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

-- ================================================================ grants

-- C2.1: No user is ever deleted.
-- R.44: Only `sync_engine` reads `password_hash`, `refresh_hash`, `prev_refresh_hash` and every other `*_hash` column of `core.app_user` and `core.session`.
GRANT SELECT, INSERT, UPDATE ON core.app_user, core.session TO sync_engine;
GRANT SELECT, INSERT, UPDATE, DELETE ON core.login_guard TO sync_engine;
GRANT SELECT ON core.jwt_key TO sync_engine;

-- C5.4: Only `sync_owner` writes `mode` and `demo_today` (column grants).
GRANT SELECT ON core.company TO sync_engine, accountant, finance_manager, auditor;
GRANT UPDATE (name, legal_form, address, city, ice, if_number, rc_number, tp_number, cnss_number,
              capital, phone, email)
  ON core.company TO sync_engine;

-- C3.4: An account number never changes.
-- R.40: `core.party` and sub-accounts of `core.account`: INSERT and UPDATE by `accountant` and `finance_manager`.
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
GRANT INSERT, UPDATE ON core.journal, core.fiscal_year, core.period TO sync_engine;
GRANT SELECT, INSERT, UPDATE ON core.journal_counter TO sync_engine;

GRANT SELECT ON core.tva_code, core.tva_rate, core.template, core.template_line
  TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT (code, label, treatment) ON core.tva_code TO finance_manager;
GRANT UPDATE (label, active) ON core.tva_code TO finance_manager;
GRANT INSERT ON core.tva_rate, core.template, core.template_line TO sync_engine;
GRANT UPDATE (active) ON core.template TO sync_engine;

GRANT SELECT ON core.document TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT ON core.document TO sync_engine;

-- C7.4: `accountant` writes directly only `core.draft_entry` columns `journal_code`, `entry_date`, `label`, `piece_ref`, `document_id`, and `core.draft_line` rows, of own drafts in `draft` or `rejected`.
-- C7.5: `status`, `version`, `meta`, `posted_entry_id`, `reject_*`, `discarded_*` are written by functions only.
GRANT SELECT ON core.draft_entry, core.draft_line TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT (journal_code, entry_date, label, piece_ref, document_id) ON core.draft_entry TO accountant;
GRANT UPDATE (journal_code, entry_date, label, piece_ref, document_id) ON core.draft_entry TO accountant;
GRANT INSERT (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  ON core.draft_line TO accountant;
GRANT UPDATE (line_no, account_no, party_id, label, tax_code, debit, credit) ON core.draft_line TO accountant;
GRANT DELETE ON core.draft_line TO accountant;
GRANT INSERT, UPDATE ON core.draft_entry TO sync_engine;
GRANT INSERT, UPDATE, DELETE ON core.draft_line TO sync_engine;

GRANT SELECT ON core.entry, core.entry_line, core.entry_seal TO sync_engine, accountant, finance_manager, auditor;
GRANT INSERT ON core.entry, core.entry_line, core.entry_seal TO sync_engine;

GRANT SELECT ON core.audit_log TO sync_engine, auditor, sysadmin;
GRANT INSERT ON core.audit_log TO sync_engine;

GRANT SELECT ON core.export_log TO sync_engine, accountant, finance_manager, auditor, sysadmin;
GRANT INSERT ON core.export_log TO sync_engine;
GRANT SELECT ON core.export_role TO sync_engine, accountant, finance_manager, auditor, sysadmin;

GRANT SELECT ON core.plugin, core.draft_check, core.close_check TO sync_engine;

-- ================================================================ row security

ALTER TABLE core.company         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.app_user        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.session         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.login_guard     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.jwt_key         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.account         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.party           ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.journal         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.fiscal_year     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.period          ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.journal_counter ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.tva_code        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.tva_rate        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.template        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.template_line   ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.document        ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.draft_entry     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.draft_line      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.entry           ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.entry_line      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.entry_seal      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.audit_log       ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.export_log      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.export_role     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.plugin          ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.draft_check     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE core.close_check     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- sync_engine is reached only through functions that check their caller with core.me(),
-- so its policies admit every row; its grants above limit what it can do.

-- company: books readers read; functions update; the demo loader's function (owned by sync_owner) sets the clock.
CREATE POLICY sync_engine_select     ON core.company FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_update     ON core.company FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY sync_owner_select      ON core.company FOR SELECT TO sync_owner USING (true);
CREATE POLICY sync_owner_update      ON core.company FOR UPDATE TO sync_owner USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.company FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.company FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.company FOR SELECT TO auditor USING (true);

-- users, sessions, sign-in counters, signing key: functions only.
CREATE POLICY sync_engine_select ON core.app_user FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.app_user FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.app_user FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY sync_engine_select ON core.session FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.session FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.session FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY sync_engine_select ON core.login_guard FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.login_guard FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.login_guard FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY sync_engine_delete ON core.login_guard FOR DELETE TO sync_engine USING (true);
CREATE POLICY sync_engine_select ON core.jwt_key FOR SELECT TO sync_engine USING (true);

-- R.32: Row security on ledger, accounts, parties, journals, fiscal years, periods, rules, company: read by books readers; `sysadmin` none.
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

CREATE POLICY sync_engine_select ON core.journal_counter FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.journal_counter FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update ON core.journal_counter FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);

CREATE POLICY sync_engine_select     ON core.tva_code FOR SELECT TO sync_engine USING (true);
CREATE POLICY accountant_select      ON core.tva_code FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.tva_code FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.tva_code FOR SELECT TO auditor USING (true);
CREATE POLICY finance_manager_insert ON core.tva_code FOR INSERT TO finance_manager WITH CHECK (true);
CREATE POLICY finance_manager_update ON core.tva_code FOR UPDATE TO finance_manager USING (true) WITH CHECK (true);

CREATE POLICY sync_engine_select     ON core.tva_rate FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.tva_rate FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.tva_rate FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.tva_rate FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.tva_rate FOR SELECT TO auditor USING (true);

CREATE POLICY sync_engine_select     ON core.template FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.template FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY sync_engine_update     ON core.template FOR UPDATE TO sync_engine USING (true) WITH CHECK (true);
CREATE POLICY accountant_select      ON core.template FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.template FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.template FOR SELECT TO auditor USING (true);

CREATE POLICY sync_engine_select     ON core.template_line FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.template_line FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.template_line FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.template_line FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.template_line FOR SELECT TO auditor USING (true);

CREATE POLICY sync_engine_select     ON core.document FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert     ON core.document FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY accountant_select      ON core.document FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.document FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.document FOR SELECT TO auditor USING (true);

-- R.33: Row security on `core.draft_entry` and `core.draft_line`: `accountant` reads all and writes own drafts in `draft` or `rejected`; `finance_manager` and `auditor` read all; `sysadmin` none.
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

-- R.36: Row security on `core.audit_log`: `auditor` reads all; `sysadmin` reads categories `security` and `admin`; others none.
CREATE POLICY sync_engine_select ON core.audit_log FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.audit_log FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY auditor_select     ON core.audit_log FOR SELECT TO auditor USING (true);
CREATE POLICY sysadmin_select    ON core.audit_log FOR SELECT TO sysadmin
  USING (category IN ('security', 'admin'));

-- R.37: Row security on `core.export_log`: `auditor` reads all; other roles read their own rows.
CREATE POLICY sync_engine_select ON core.export_log FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_insert ON core.export_log FOR INSERT TO sync_engine WITH CHECK (true);
CREATE POLICY auditor_select     ON core.export_log FOR SELECT TO auditor USING (true);
CREATE POLICY accountant_select ON core.export_log FOR SELECT TO accountant
  USING (user_id = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid);
CREATE POLICY finance_manager_select ON core.export_log FOR SELECT TO finance_manager
  USING (user_id = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid);
CREATE POLICY sysadmin_select ON core.export_log FOR SELECT TO sysadmin
  USING (user_id = (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid);

CREATE POLICY sync_engine_select     ON core.export_role FOR SELECT TO sync_engine USING (true);
CREATE POLICY accountant_select      ON core.export_role FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON core.export_role FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON core.export_role FOR SELECT TO auditor USING (true);
CREATE POLICY sysadmin_select        ON core.export_role FOR SELECT TO sysadmin USING (true);

CREATE POLICY sync_engine_select ON core.plugin      FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_select ON core.draft_check FOR SELECT TO sync_engine USING (true);
CREATE POLICY sync_engine_select ON core.close_check FOR SELECT TO sync_engine USING (true);

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- dbmate records the migration in the same transaction, as the connecting superuser.
RESET ROLE;

-- migrate:down
