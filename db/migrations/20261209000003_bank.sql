-- migrate:up

-- Bank accounts, statement imports, matching and reconciliation. Rules: docs/build/features/bank.md.
-- Conventions as inv. Objects belong to sync_bank; functions run as sync_bank and reach core through its studs (C16.1):
-- reads (C16.2), drafts (C16.3), meta (C16.4), the reaction m_20_bank (C16.5), the draft check (C16.8)
-- and the close check (C16.9).

CREATE SCHEMA bank AUTHORIZATION sync_bank;
GRANT USAGE ON SCHEMA bank TO accountant, finance_manager, auditor, sync_engine;

-- ---------------------------------------------------------------- reads of core (stud 1)

-- C16.2
GRANT SELECT ON core.entry, core.entry_line, core.entry_seal, core.draft_entry, core.journal, core.account,
  core.fiscal_year, core.period, core.template, core.template_line
  TO sync_bank;
GRANT REFERENCES ON core.account, core.journal TO sync_bank;
CREATE POLICY sync_bank_select ON core.entry         FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.entry_line    FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.entry_seal    FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.draft_entry   FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.journal       FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.account       FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.fiscal_year   FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.period        FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.template      FOR SELECT TO sync_bank USING (true);
CREATE POLICY sync_bank_select ON core.template_line FOR SELECT TO sync_bank USING (true);
-- C16.2 (C13.12 for the reconciliation)
GRANT EXECUTE ON FUNCTION core.is_postable(text), core.account_balance(text, date, date, bigint) TO sync_bank;
-- C16.16
GRANT EXECUTE ON FUNCTION core.draft_from_template(text, jsonb) TO sync_bank;

SET LOCAL ROLE sync_bank;

-- ---------------------------------------------------------------- helpers used by the tables

-- F5.2
CREATE FUNCTION bank.rib_key_ok(rib text) RETURNS boolean
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = bank, pg_temp
  RETURN rib ~ '^[0-9]{24}$' AND right(rib, 2)::int = 97 - ((left(rib, 22)::numeric * 100) % 97);

-- ---------------------------------------------------------------- tables

-- F5.1, F5.2. No foreign keys to append-only tables: a key check on one of their rows would need UPDATE (G7.5).
CREATE TABLE bank.account (
  account_no    text PRIMARY KEY REFERENCES core.account CHECK (account_no LIKE '5141%'),
  journal_code  text NOT NULL UNIQUE REFERENCES core.journal,
  bank_name     text NOT NULL CHECK (btrim(bank_name) <> ''),
  rib           char(24) NOT NULL CHECK (rib ~ '^[0-9]{24}$' AND bank.rib_key_ok(rib)),
  active        boolean NOT NULL DEFAULT true
);

-- F5.3, F5.4
CREATE TABLE bank.import_profile (
  id           serial PRIMARY KEY,
  account_no   text NOT NULL REFERENCES bank.account,
  name         text NOT NULL CHECK (btrim(name) <> ''),
  delimiter    text NOT NULL CHECK (delimiter IN (',', ';', E'\t')),
  encoding     text NOT NULL CHECK (encoding IN ('utf-8', 'windows-1252')),
  date_format  text NOT NULL CHECK (date_format IN ('dd/mm/yyyy', 'yyyy-mm-dd', 'dd-mm-yyyy')),
  decimal_sep  text NOT NULL CHECK (decimal_sep IN (',', '.')),
  header_rows  smallint NOT NULL DEFAULT 1 CHECK (header_rows >= 0),
  col_date     smallint NOT NULL,
  col_label    smallint NOT NULL,
  col_ref      smallint,
  -- a signed amount, or both debit and credit
  col_amount   smallint,
  col_debit    smallint,
  col_credit   smallint,
  CHECK ((col_debit IS NULL) = (col_credit IS NULL)),
  CHECK ((col_amount IS NULL) <> (col_debit IS NULL))
);

-- F5.7, F5.9, F5.13 (only voided_at, voided_by and void_reason ever change: trigger c_void_only)
CREATE TABLE bank.statement (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  account_no       text NOT NULL REFERENCES bank.account,
  date_from        date NOT NULL,
  date_to          date NOT NULL,
  opening_balance  numeric(14,2) NOT NULL,
  closing_balance  numeric(14,2) NOT NULL,
  filename         text NOT NULL,
  file_sha256      bytea NOT NULL,
  voided_at        timestamptz,
  voided_by        uuid,
  void_reason      text,
  CHECK (date_from <= date_to),
  CHECK ((voided_at IS NULL) = (voided_by IS NULL) AND (voided_at IS NULL) = (void_reason IS NULL)),
  -- F5.9 (backstop)
  EXCLUDE USING gist (account_no WITH =, daterange(date_from, date_to, '[]') WITH &&) WHERE (voided_at IS NULL)
);

-- F5.12, F5.13 (append-only)
CREATE TABLE bank.statement_line (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  statement_id  bigint NOT NULL REFERENCES bank.statement,
  line_no       int NOT NULL,
  op_date       date NOT NULL,
  label         text NOT NULL,
  ref           text,
  -- + money in, − money out
  amount        numeric(14,2) NOT NULL CHECK (amount <> 0),
  UNIQUE (statement_id, line_no)
);
CREATE INDEX statement_line_date ON bank.statement_line (op_date);

-- F5.15 (append-only)
CREATE TABLE bank.match_group (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  account_no  text NOT NULL REFERENCES bank.account,
  note        text,
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by  uuid NOT NULL
);

-- F5.15 (append-only)
CREATE TABLE bank.match_member (
  group_id           bigint NOT NULL,
  statement_line_id  bigint,
  entry_line_id      bigint,
  CHECK ((statement_line_id IS NULL) <> (entry_line_id IS NULL)),
  UNIQUE (group_id, statement_line_id),
  UNIQUE (group_id, entry_line_id)
);
CREATE INDEX match_member_statement_line ON bank.match_member (statement_line_id) WHERE statement_line_id IS NOT NULL;
CREATE INDEX match_member_entry_line ON bank.match_member (entry_line_id) WHERE entry_line_id IS NOT NULL;

-- F5.16, F5.18 (append-only)
CREATE TABLE bank.unmatch (
  group_id    bigint PRIMARY KEY,
  reason      text NOT NULL CHECK (btrim(reason) <> ''),
  created_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by  uuid NOT NULL
);

-- F5.21, F5.22
CREATE TABLE bank.rule (
  id             serial PRIMARY KEY,
  -- case-insensitive substring of the label
  pattern        text NOT NULL CHECK (btrim(pattern) <> ''),
  template_code  text NOT NULL,
  -- for the template's param
  account_no     text REFERENCES core.account,
  priority       int NOT NULL DEFAULT 100,
  active         boolean NOT NULL DEFAULT true
);

-- ---------------------------------------------------------------- grants

-- G7.5
REVOKE UPDATE, DELETE, TRUNCATE ON bank.statement_line, bank.match_group, bank.match_member, bank.unmatch FROM sync_bank;
-- F5.13, F5.36 (settings change in place, statements are only voided; nothing is deleted, G8.2)
REVOKE DELETE, TRUNCATE ON bank.account, bank.import_profile, bank.statement, bank.rule FROM sync_bank;
-- R.35
GRANT SELECT ON ALL TABLES IN SCHEMA bank TO accountant, finance_manager, auditor;

-- ---------------------------------------------------------------- row security

ALTER TABLE bank.account         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE bank.import_profile  ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE bank.statement       ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE bank.statement_line  ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE bank.match_group     ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE bank.match_member    ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE bank.unmatch         ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE bank.rule            ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- sync_bank is reached only through functions that check their caller with core.me().
-- R.35, R.42
DO $$
DECLARE
  t text;
  r text;
BEGIN
  FOREACH t IN ARRAY ARRAY['account', 'import_profile', 'statement', 'statement_line', 'match_group', 'match_member',
                           'unmatch', 'rule'] LOOP
    EXECUTE format('CREATE POLICY sync_bank_select ON bank.%I FOR SELECT TO sync_bank USING (true)', t);
    EXECUTE format('CREATE POLICY sync_bank_insert ON bank.%I FOR INSERT TO sync_bank WITH CHECK (true)', t);
    FOREACH r IN ARRAY ARRAY['accountant', 'finance_manager', 'auditor'] LOOP
      EXECUTE format('CREATE POLICY %I ON bank.%I FOR SELECT TO %I USING (true)', r || '_select', t, r);
    END LOOP;
  END LOOP;
  FOREACH t IN ARRAY ARRAY['account', 'import_profile', 'statement', 'rule'] LOOP
    EXECUTE format('CREATE POLICY sync_bank_update ON bank.%I FOR UPDATE TO sync_bank USING (true) WITH CHECK (true)', t);
  END LOOP;
END
$$;

-- ---------------------------------------------------------------- helpers

-- G6.3 (the HTTP status of each code of SYNC-BNK, and of the shared codes bank raises)
CREATE FUNCTION bank.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = bank, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-BNK-03', 'SYNC-BNK-04', 'SYNC-BNK-06', 'SYNC-BNK-07', 'SYNC-BNK-12', 'SYNC-BNK-15',
                                 'SYNC-BNK-16', 'SYNC-BNK-18', 'SYNC-REF-02', 'SYNC-ECR-10') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

CREATE FUNCTION bank.bad_input(message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = bank, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = message;
END
$$;

-- F5.17 (the transaction lock of one bank account)
CREATE FUNCTION bank.lock(account_no text) RETURNS void
  LANGUAGE sql
  SET search_path = bank, pg_temp
  RETURN pg_advisory_xact_lock(hashtext('bank:' || account_no));

-- F5.16
CREATE FUNCTION bank.is_active(group_id bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN NOT EXISTS (SELECT 1 FROM bank.unmatch u WHERE u.group_id = is_active.group_id);

-- The active group of a statement line, or of an entry line (null: none).
CREATE FUNCTION bank.group_of_statement_line(line_id bigint) RETURNS bigint
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT m.group_id FROM bank.match_member m
           WHERE m.statement_line_id = group_of_statement_line.line_id AND bank.is_active(m.group_id) LIMIT 1);

CREATE FUNCTION bank.group_of_entry_line(line_id bigint) RETURNS bigint
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT m.group_id FROM bank.match_member m
           WHERE m.entry_line_id = group_of_entry_line.line_id AND bank.is_active(m.group_id) LIMIT 1);

-- The account's first non-voided statement (S0, F5.25) and its latest one (F5.9, F5.10).
CREATE FUNCTION bank.first_statement(account_no text) RETURNS bank.statement
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT s FROM bank.statement s WHERE s.account_no = first_statement.account_no AND s.voided_at IS NULL
           ORDER BY s.date_from LIMIT 1);

CREATE FUNCTION bank.latest_statement(account_no text) RETURNS bank.statement
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT s FROM bank.statement s WHERE s.account_no = latest_statement.account_no AND s.voided_at IS NULL
           ORDER BY s.date_to DESC LIMIT 1);

-- F5.17, F5.38: an entry line that can join a group of the account: validated, on the account, dated on or after
-- its first non-voided statement's date_from; opening entries carry a balance, not a bank movement.
CREATE FUNCTION bank.entry_line_ok(account_no text, line_id bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.journal j ON j.code = e.journal_code
                  WHERE l.id = entry_line_ok.line_id AND l.account_no = entry_line_ok.account_no AND j.kind <> 'opening'
                    AND e.entry_date >= (bank.first_statement(entry_line_ok.account_no)).date_from);

-- F5.17 (an entry reversed, or with a reversal draft under way)
CREATE FUNCTION bank.being_reversed(entry_id bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = being_reversed.entry_id)
      OR EXISTS (SELECT 1 FROM core.draft_entry d WHERE d.reverses_entry_id = being_reversed.entry_id
                    AND d.status IN ('draft', 'submitted', 'rejected'));

-- The ledger balance of the account at the end of day d (C13.12, within d's fiscal year, its opening entries included).
CREATE FUNCTION bank.ledger_at(account_no text, d date, upto_seal bigint) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN coalesce((SELECT b.closing FROM core.fiscal_year y CROSS JOIN LATERAL core.account_balance(ledger_at.account_no, y.starts_on,
                                                                                                    ledger_at.d, ledger_at.upto_seal) b
                    WHERE ledger_at.d BETWEEN y.starts_on AND y.ends_on), 0);

-- F5.21, F5.22: the first active rule whose pattern is in the label, by priority then id.
CREATE FUNCTION bank.rule_for(label text) RETURNS bank.rule
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT r FROM bank.rule r WHERE r.active AND strpos(lower(rule_for.label), lower(r.pattern)) > 0
           ORDER BY r.priority, r.id LIMIT 1);

CREATE FUNCTION bank.account_json(account_no text) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT to_jsonb(a) FROM bank.account a WHERE a.account_no = account_json.account_no);

CREATE FUNCTION bank.group_json(group_id bigint) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT to_jsonb(g) || jsonb_build_object(
                   'statement_line_ids', (SELECT coalesce(jsonb_agg(m.statement_line_id ORDER BY m.statement_line_id), '[]')
                                            FROM bank.match_member m WHERE m.group_id = g.id AND m.statement_line_id IS NOT NULL),
                   'entry_line_ids', (SELECT coalesce(jsonb_agg(m.entry_line_id ORDER BY m.entry_line_id), '[]')
                                        FROM bank.match_member m WHERE m.group_id = g.id AND m.entry_line_id IS NOT NULL))
            FROM bank.match_group g WHERE g.id = group_json.group_id);

-- F5.15, F5.16, F5.17, F5.19: checks a group of lines of one account, then writes it; returns its id.
-- The caller holds the account's lock.
CREATE FUNCTION bank.make_group(account_no text, statement_line_ids bigint[], entry_line_ids bigint[], note text, by_user uuid)
  RETURNS bigint
  LANGUAGE plpgsql
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s     bigint[] := coalesce(make_group.statement_line_ids, '{}');
  v_e     bigint[] := coalesce(make_group.entry_line_ids, '{}');
  v_id    bigint;
  v_g     bigint;
  v_bank  numeric;
  v_book  numeric;
  v_pair  boolean;
  v_ents  bigint[];
BEGIN
  -- F5.15 (a line appears once in a group)
  IF cardinality(v_s) <> (SELECT count(DISTINCT x) FROM unnest(v_s) x) OR cardinality(v_e) <> (SELECT count(DISTINCT x) FROM unnest(v_e) x)
     OR array_position(v_s, NULL) IS NOT NULL OR array_position(v_e, NULL) IS NOT NULL THEN
    PERFORM bank.bad_input('A line appears once in a group');
  END IF;
  -- F5.15, F5.19 (one-to-one, one-to-many, many-to-one; or an entry and its reversal)
  IF cardinality(v_e) = 0 OR (cardinality(v_s) > 1 AND cardinality(v_e) > 1) THEN
    PERFORM bank.raise('SYNC-BNK-14', 'A group needs bank and book lines, with one side a single line');
  END IF;
  -- F5.17 (statement lines: on the account, not voided)
  FOREACH v_id IN ARRAY v_s LOOP
    IF NOT EXISTS (SELECT 1 FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id
                    WHERE l.id = v_id AND s.account_no = make_group.account_no) THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = format('No statement line %s on this bank account', v_id);
    END IF;
    IF (SELECT s.voided_at FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id WHERE l.id = v_id) IS NOT NULL THEN
      PERFORM bank.raise('SYNC-BNK-12', format('Line %s is on a voided statement', v_id));
    END IF;
  END LOOP;
  -- F5.17, F5.38 (entry lines)
  FOREACH v_id IN ARRAY v_e LOOP
    IF NOT bank.entry_line_ok(make_group.account_no, v_id) THEN
      PERFORM bank.raise('SYNC-BNK-13', format('Entry line %s is not a validated line of this bank account from its first statement on', v_id));
    END IF;
    IF cardinality(v_s) > 0 AND bank.being_reversed((SELECT l.entry_id FROM core.entry_line l WHERE l.id = v_id)) THEN
      PERFORM bank.raise('SYNC-BNK-18', format('Entry line %s is reversed or being reversed', v_id));
    END IF;
  END LOOP;
  -- F5.16
  SELECT g INTO v_g FROM (SELECT bank.group_of_statement_line(x) g FROM unnest(v_s) x
                          UNION ALL SELECT bank.group_of_entry_line(x) FROM unnest(v_e) x) y WHERE g IS NOT NULL LIMIT 1;
  IF v_g IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-06', format('Line already matched in group %s', v_g));
  END IF;
  -- F5.15
  SELECT coalesce(sum(l.amount), 0) INTO v_bank FROM bank.statement_line l WHERE l.id = ANY (v_s);
  SELECT coalesce(sum(l.debit - l.credit), 0) INTO v_book FROM core.entry_line l WHERE l.id = ANY (v_e);
  IF cardinality(v_s) = 0 THEN
    -- F5.19 (lines of one entry and of its reversal, nothing else)
    SELECT array_agg(DISTINCT l.entry_id) INTO v_ents FROM core.entry_line l WHERE l.id = ANY (v_e);
    v_pair := cardinality(v_ents) = 2
              AND EXISTS (SELECT 1 FROM core.entry r WHERE r.id = ANY (v_ents) AND r.reverses_entry_id = ANY (v_ents));
    IF NOT coalesce(v_pair, false) OR v_book <> 0 THEN
      PERFORM bank.raise('SYNC-BNK-05', format('Group doesn''t balance (difference %s)', core.fmt_amount(v_book)));
    END IF;
  ELSIF v_bank <> v_book THEN
    PERFORM bank.raise('SYNC-BNK-05', format('Group doesn''t balance (difference %s)', core.fmt_amount(v_bank - v_book)));
  END IF;
  INSERT INTO bank.match_group (account_no, note, created_by)
  VALUES (make_group.account_no, nullif(btrim(make_group.note), ''), make_group.by_user) RETURNING id INTO v_g;
  INSERT INTO bank.match_member (group_id, statement_line_id) SELECT v_g, x FROM unnest(v_s) x;
  INSERT INTO bank.match_member (group_id, entry_line_id) SELECT v_g, x FROM unnest(v_e) x;
  RETURN v_g;
END
$$;

-- ---------------------------------------------------------------- table triggers

-- F5.1 (the account takes entries; its journal is a bank journal with it as default account)
CREATE FUNCTION bank.t_account_check() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = bank, pg_temp
AS $$
BEGIN
  IF NOT core.is_postable(NEW.account_no) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Account %s can''t take entries (inactive or has sub-accounts)', NEW.account_no), HINT = 'SYNC-ECR-03';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.journal j WHERE j.code = NEW.journal_code AND j.kind = 'bank' AND j.account_no = NEW.account_no) THEN
    PERFORM bank.bad_input(format('Journal %s must be a bank journal with account %s', NEW.journal_code, NEW.account_no));
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_check BEFORE INSERT OR UPDATE ON bank.account FOR EACH ROW EXECUTE FUNCTION bank.t_account_check();

-- F5.13 (a statement is only voided, once)
CREATE FUNCTION bank.t_statement_void_only() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = bank, pg_temp
AS $$
BEGIN
  IF OLD.voided_at IS NOT NULL OR NEW.voided_at IS NULL
     OR (NEW.id, NEW.account_no, NEW.date_from, NEW.date_to, NEW.opening_balance, NEW.closing_balance, NEW.filename, NEW.file_sha256)
        IS DISTINCT FROM (OLD.id, OLD.account_no, OLD.date_from, OLD.date_to, OLD.opening_balance, OLD.closing_balance, OLD.filename, OLD.file_sha256) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Validated records can''t change; use a reversal', HINT = 'SYNC-ECR-00';
  END IF;
  RETURN NEW;
END
$$;
CREATE TRIGGER c_void_only BEFORE UPDATE ON bank.statement FOR EACH ROW EXECUTE FUNCTION bank.t_statement_void_only();

-- ---------------------------------------------------------------- settings (finance manager)

-- F5.36, F5.1, F5.2, F5.37, F5.17
CREATE FUNCTION bank.account_set(account_no text, journal_code text, bank_name text, rib text, active boolean DEFAULT true) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_old bank.account;
BEGIN
  PERFORM core.me_as('finance_manager');
  IF account_set.account_no IS NULL OR account_set.account_no NOT LIKE '5141%' THEN
    PERFORM bank.bad_input('A bank account is 5141 or a sub-account of it');
  END IF;
  IF coalesce(btrim(account_set.bank_name), '') = '' OR account_set.journal_code IS NULL THEN
    PERFORM bank.bad_input('The journal and the bank name are required');
  END IF;
  -- F5.2
  IF account_set.rib IS NULL OR NOT bank.rib_key_ok(account_set.rib) THEN
    PERFORM bank.raise('SYNC-BNK-01', 'RIB key is wrong');
  END IF;
  PERFORM bank.lock(account_set.account_no);
  SELECT a.* INTO v_old FROM bank.account a WHERE a.account_no = account_set.account_no;
  -- F5.1 (one bank account per journal)
  IF EXISTS (SELECT 1 FROM bank.account a WHERE a.journal_code = account_set.journal_code AND a.account_no <> account_set.account_no) THEN
    PERFORM bank.raise('SYNC-REF-02', 'Already exists');
  END IF;
  -- F5.37
  IF v_old.active AND NOT coalesce(account_set.active, true)
     AND EXISTS (SELECT 1 FROM bank.statement s JOIN bank.statement_line l ON l.statement_id = s.id
                  WHERE s.account_no = v_old.account_no AND s.voided_at IS NULL AND bank.group_of_statement_line(l.id) IS NULL) THEN
    PERFORM bank.raise('SYNC-BNK-16', 'Bank account still has unmatched statement lines; match them first');
  END IF;
  INSERT INTO bank.account AS a (account_no, journal_code, bank_name, rib, active)
  VALUES (account_set.account_no, account_set.journal_code, btrim(account_set.bank_name), account_set.rib, coalesce(account_set.active, true))
  ON CONFLICT (account_no) DO UPDATE SET journal_code = EXCLUDED.journal_code, bank_name = EXCLUDED.bank_name,
                                         rib = EXCLUDED.rib, active = EXCLUDED.active;
  -- C11
  PERFORM core.audit('referential', 'bank_account_set', 'bank_account', account_set.account_no,
                     CASE WHEN v_old.account_no IS NOT NULL THEN to_jsonb(v_old) END, bank.account_json(account_set.account_no), NULL);
END
$$;

-- F5.36, F5.3, F5.4
CREATE FUNCTION bank.profile_set(id int, profile jsonb) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p     jsonb := coalesce(profile_set.profile, '{}');
  v_old bank.import_profile;
  v_new bank.import_profile;
BEGIN
  PERFORM core.me_as('finance_manager');
  IF profile_set.id IS NOT NULL THEN
    SELECT x.* INTO v_old FROM bank.import_profile x WHERE x.id = profile_set.id;
    IF v_old.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such import profile';
    END IF;
  END IF;
  BEGIN
    v_new := jsonb_populate_record(v_old, p - 'id');
  EXCEPTION WHEN data_exception THEN
    PERFORM bank.bad_input('The profile has a field of the wrong type');
  END;
  IF NOT EXISTS (SELECT 1 FROM bank.account a WHERE a.account_no = v_new.account_no) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such bank account';
  END IF;
  IF coalesce(btrim(v_new.name), '') = '' OR v_new.delimiter IS NULL OR v_new.delimiter NOT IN (',', ';', E'\t')
     OR v_new.encoding IS NULL OR v_new.encoding NOT IN ('utf-8', 'windows-1252')
     OR v_new.date_format IS NULL OR v_new.date_format NOT IN ('dd/mm/yyyy', 'yyyy-mm-dd', 'dd-mm-yyyy')
     OR v_new.decimal_sep IS NULL OR v_new.decimal_sep NOT IN (',', '.') OR v_new.col_date IS NULL OR v_new.col_label IS NULL THEN
    PERFORM bank.bad_input('The profile needs a name, a delimiter (, ; tab), an encoding (utf-8, windows-1252), a date format, a decimal separator, and the date and label columns');
  END IF;
  -- F5.4
  IF (v_new.col_debit IS NULL) <> (v_new.col_credit IS NULL) OR (v_new.col_amount IS NULL) = (v_new.col_debit IS NULL) THEN
    PERFORM bank.bad_input('Use one amount column, or both a debit and a credit column');
  END IF;
  v_new.header_rows := coalesce(v_new.header_rows, 1);
  IF v_old.id IS NULL THEN
    INSERT INTO bank.import_profile (account_no, name, delimiter, encoding, date_format, decimal_sep, header_rows,
                                     col_date, col_label, col_ref, col_amount, col_debit, col_credit)
    VALUES (v_new.account_no, btrim(v_new.name), v_new.delimiter, v_new.encoding, v_new.date_format, v_new.decimal_sep, v_new.header_rows,
            v_new.col_date, v_new.col_label, v_new.col_ref, v_new.col_amount, v_new.col_debit, v_new.col_credit)
    RETURNING * INTO v_new;
  ELSE
    UPDATE bank.import_profile x
       SET account_no = v_new.account_no, name = btrim(v_new.name), delimiter = v_new.delimiter, encoding = v_new.encoding,
           date_format = v_new.date_format, decimal_sep = v_new.decimal_sep, header_rows = v_new.header_rows,
           col_date = v_new.col_date, col_label = v_new.col_label, col_ref = v_new.col_ref,
           col_amount = v_new.col_amount, col_debit = v_new.col_debit, col_credit = v_new.col_credit
     WHERE x.id = v_old.id
    RETURNING * INTO v_new;
  END IF;
  -- C11
  PERFORM core.audit('referential', 'bank_profile_set', 'bank_import_profile', v_new.id::text,
                     CASE WHEN v_old.id IS NOT NULL THEN to_jsonb(v_old) END, to_jsonb(v_new), NULL);
  RETURN v_new.id;
END
$$;

-- F5.36, F5.21, F5.22
CREATE FUNCTION bank.rule_set(id int, pattern text, template_code text, account_no text DEFAULT NULL, priority int DEFAULT 100,
                              active boolean DEFAULT true) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_old bank.rule;
  v_new bank.rule;
BEGIN
  PERFORM core.me_as('finance_manager');
  IF rule_set.id IS NOT NULL THEN
    SELECT x.* INTO v_old FROM bank.rule x WHERE x.id = rule_set.id;
    IF v_old.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such bank rule';
    END IF;
  END IF;
  IF coalesce(btrim(rule_set.pattern), '') = '' THEN
    PERFORM bank.bad_input('The pattern is required');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.template t WHERE t.code = rule_set.template_code AND t.active) THEN
    PERFORM bank.bad_input(format('No active template %s', rule_set.template_code));
  END IF;
  IF rule_set.account_no IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.account a WHERE a.number = rule_set.account_no) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such account';
  END IF;
  IF v_old.id IS NULL THEN
    INSERT INTO bank.rule (pattern, template_code, account_no, priority, active)
    VALUES (btrim(rule_set.pattern), rule_set.template_code, rule_set.account_no, coalesce(rule_set.priority, 100), coalesce(rule_set.active, true))
    RETURNING * INTO v_new;
  ELSE
    UPDATE bank.rule x SET pattern = btrim(rule_set.pattern), template_code = rule_set.template_code, account_no = rule_set.account_no,
                           priority = coalesce(rule_set.priority, 100), active = coalesce(rule_set.active, true)
     WHERE x.id = v_old.id
    RETURNING * INTO v_new;
  END IF;
  -- C11
  PERFORM core.audit('rule', 'bank_rule_set', 'bank_rule', v_new.id::text,
                     CASE WHEN v_old.id IS NOT NULL THEN to_jsonb(v_old) END, to_jsonb(v_new), NULL);
  RETURN v_new.id;
END
$$;

-- ---------------------------------------------------------------- statements (accountant)

-- F5.29, F5.5–F5.12, F5.17
CREATE FUNCTION bank.statement_import(account_no text, profile_id int, filename text, sha256 bytea, date_from date, date_to date,
                                      opening numeric, closing numeric, lines jsonb) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_n      int;
  v_last   bank.statement;
  v_sum    numeric := 0;
  v_close  numeric;
  v_l      jsonb;
  v_i      int := 0;
  v_date   date;
  v_amt    numeric;
  v_id     bigint;
BEGIN
  PERFORM core.me_as('accountant');
  IF NOT EXISTS (SELECT 1 FROM bank.account a WHERE a.account_no = statement_import.account_no) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such bank account';
  END IF;
  -- F5.17
  PERFORM bank.lock(statement_import.account_no);
  -- F5.11
  IF NOT EXISTS (SELECT 1 FROM bank.import_profile p WHERE p.id = statement_import.profile_id) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such import profile';
  END IF;
  IF (SELECT p.account_no FROM bank.import_profile p WHERE p.id = statement_import.profile_id) <> statement_import.account_no THEN
    PERFORM bank.raise('SYNC-BNK-10', 'This import profile belongs to another bank account');
  END IF;
  IF statement_import.date_from IS NULL OR statement_import.date_to IS NULL OR statement_import.date_from > statement_import.date_to
     OR statement_import.opening IS NULL OR statement_import.opening <> round(statement_import.opening, 2)
     OR statement_import.closing <> round(statement_import.closing, 2)
     OR coalesce(btrim(statement_import.filename), '') = '' OR octet_length(statement_import.sha256) IS DISTINCT FROM 32
     OR jsonb_typeof(statement_import.lines) IS DISTINCT FROM 'array' THEN
    PERFORM bank.bad_input('The statement needs its dates (from ≤ to), an opening balance, the file name, its SHA-256 and its lines');
  END IF;
  -- F5.6
  v_n := jsonb_array_length(statement_import.lines);
  IF v_n > 1000 THEN
    PERFORM bank.raise('SYNC-BNK-08', format('At most 1 000 lines per import (this one has %s)', v_n));
  END IF;
  -- F5.5 (every row checked again), F5.11, F5.12
  FOR v_l IN SELECT x FROM jsonb_array_elements(statement_import.lines) x LOOP
    v_i := v_i + 1;
    BEGIN
      v_date := (v_l ->> 'op_date')::date;
      v_amt := (v_l ->> 'amount')::numeric;
    EXCEPTION WHEN data_exception THEN
      PERFORM bank.bad_input(format('Line %s has a wrong date or amount', v_i));
    END;
    IF v_date IS NULL OR v_amt IS NULL OR coalesce(btrim(v_l ->> 'label'), '') = '' OR v_amt <> round(v_amt, 2) OR abs(v_amt) >= 1e12 THEN
      PERFORM bank.bad_input(format('Line %s needs a date, a label and an amount with at most 2 decimals', v_i));
    END IF;
    IF v_date NOT BETWEEN statement_import.date_from AND statement_import.date_to THEN
      PERFORM bank.raise('SYNC-BNK-09', format('Line %s is dated outside the statement''s dates', v_i));
    END IF;
    IF v_amt = 0 THEN
      PERFORM bank.raise('SYNC-BNK-11', format('Line %s has a zero amount', v_i));
    END IF;
    v_sum := v_sum + v_amt;
  END LOOP;
  -- F5.9
  v_last := bank.latest_statement(statement_import.account_no);
  IF v_last.id IS NOT NULL AND statement_import.date_from <= v_last.date_to THEN
    PERFORM bank.raise('SYNC-BNK-03', format('Statements go in date order: this one must start after %s', core.fmt_date(v_last.date_to)));
  END IF;
  -- F5.10
  IF v_last.id IS NOT NULL AND statement_import.opening <> v_last.closing_balance THEN
    PERFORM bank.raise('SYNC-BNK-04', format('Opening differs from the latest statement''s closing by %s',
                                             core.fmt_amount(statement_import.opening - v_last.closing_balance)));
  END IF;
  -- F5.7
  IF statement_import.closing IS NULL THEN
    IF v_n <> 1000 THEN
      PERFORM bank.raise('SYNC-BNK-17', 'Type the closing balance from the bank''s document');
    END IF;
    v_close := statement_import.opening + v_sum;
  ELSE
    v_close := statement_import.closing;
  END IF;
  -- F5.8
  IF statement_import.opening + v_sum <> v_close THEN
    PERFORM bank.raise('SYNC-BNK-02', format('Opening + lines ≠ closing (difference %s)', core.fmt_amount(v_close - statement_import.opening - v_sum)));
  END IF;
  INSERT INTO bank.statement (account_no, date_from, date_to, opening_balance, closing_balance, filename, file_sha256)
  VALUES (statement_import.account_no, statement_import.date_from, statement_import.date_to, statement_import.opening, v_close,
          btrim(statement_import.filename), statement_import.sha256)
  RETURNING id INTO v_id;
  INSERT INTO bank.statement_line (statement_id, line_no, op_date, label, ref, amount)
  SELECT v_id, x.n, (x.l ->> 'op_date')::date, btrim(x.l ->> 'label'), nullif(btrim(x.l ->> 'ref'), ''), (x.l ->> 'amount')::numeric
    FROM jsonb_array_elements(statement_import.lines) WITH ORDINALITY x(l, n);
  PERFORM core.audit('plugin', 'bank_statement_import', 'bank_statement', v_id::text, NULL,
                     (SELECT to_jsonb(s) - 'file_sha256' || jsonb_build_object('lines', v_n, 'sha256', encode(s.file_sha256, 'hex'))
                        FROM bank.statement s WHERE s.id = v_id), NULL);
  RETURN json_build_object('statement_id', v_id, 'closing', v_close);
END
$$;

-- F5.30, F5.13, F5.14 GUARD, F5.17
CREATE FUNCTION bank.statement_void(id bigint, reason text) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me uuid;
  v_s  bank.statement;
  v_g  bigint;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = statement_void.id;
  IF v_s.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such statement';
  END IF;
  PERFORM bank.lock(v_s.account_no);
  IF coalesce(btrim(statement_void.reason), '') = '' THEN
    PERFORM bank.bad_input('The reason is required');
  END IF;
  IF v_s.voided_at IS NOT NULL THEN
    PERFORM bank.raise('SYNC-ECR-10', 'Wrong state for this action (e.g. already validated)');
  END IF;
  -- F5.14 GUARD
  IF (bank.latest_statement(v_s.account_no)).id <> v_s.id THEN
    PERFORM bank.raise('SYNC-BNK-15', 'Only the latest statement of an account can be voided');
  END IF;
  SELECT bank.group_of_statement_line(l.id) INTO v_g FROM bank.statement_line l
   WHERE l.statement_id = v_s.id AND bank.group_of_statement_line(l.id) IS NOT NULL LIMIT 1;
  IF v_g IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-07', 'Statement has matched lines; unmatch them first');
  END IF;
  UPDATE bank.statement x SET voided_at = clock_timestamp(), voided_by = v_me, void_reason = btrim(statement_void.reason)
   WHERE x.id = v_s.id;
  PERFORM core.audit('plugin', 'bank_statement_void', 'bank_statement', v_s.id::text,
                     jsonb_build_object('voided_at', NULL), (SELECT jsonb_build_object('voided_at', s.voided_at, 'voided_by', s.voided_by)
                                                               FROM bank.statement s WHERE s.id = v_s.id), btrim(statement_void.reason));
END
$$;

-- ---------------------------------------------------------------- matching (accountant)

-- F5.31, F5.15–F5.19
CREATE FUNCTION bank.match(statement_line_ids bigint[], entry_line_ids bigint[], note text DEFAULT NULL) RETURNS bigint
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me  uuid;
  v_acc text;
  v_g   bigint;
BEGIN
  v_me := core.me_as('accountant');
  -- the account: of the statement lines, else of the first entry line
  IF cardinality(match.statement_line_ids) > 0 THEN
    SELECT s.account_no INTO v_acc FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id
     WHERE l.id = match.statement_line_ids[1];
    IF v_acc IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = format('No statement line %s', match.statement_line_ids[1]);
    END IF;
  ELSIF cardinality(match.entry_line_ids) > 0 THEN
    SELECT a.account_no INTO v_acc FROM core.entry_line l JOIN bank.account a ON a.account_no = l.account_no
     WHERE l.id = match.entry_line_ids[1];
    IF v_acc IS NULL THEN
      PERFORM bank.raise('SYNC-BNK-13', format('Entry line %s is not a validated line of this bank account from its first statement on',
                                               match.entry_line_ids[1]));
    END IF;
  ELSE
    PERFORM bank.raise('SYNC-BNK-14', 'A group needs bank and book lines, with one side a single line');
  END IF;
  -- F5.17
  PERFORM bank.lock(v_acc);
  v_g := bank.make_group(v_acc, match.statement_line_ids, match.entry_line_ids, match.note, v_me);
  PERFORM core.audit('plugin', 'bank_match', 'bank_match_group', v_g::text, NULL, bank.group_json(v_g), NULL);
  RETURN v_g;
END
$$;

-- F5.31, F5.18, F5.17
CREATE FUNCTION bank.unmatch(group_id bigint, reason text) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me uuid;
  v_g  bank.match_group;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_g FROM bank.match_group x WHERE x.id = unmatch.group_id;
  IF v_g.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such match group';
  END IF;
  PERFORM bank.lock(v_g.account_no);
  IF coalesce(btrim(unmatch.reason), '') = '' THEN
    PERFORM bank.bad_input('The reason is required');
  END IF;
  IF NOT bank.is_active(v_g.id) THEN
    PERFORM bank.raise('SYNC-ECR-10', 'Wrong state for this action (e.g. already validated)');
  END IF;
  INSERT INTO bank.unmatch (group_id, reason, created_by) VALUES (v_g.id, btrim(unmatch.reason), v_me);
  PERFORM core.audit('plugin', 'bank_unmatch', 'bank_match_group', v_g.id::text, bank.group_json(v_g.id), NULL, btrim(unmatch.reason));
END
$$;

-- F5.32, F5.20: ledger lines of the same amount within ±5 days, nearest first; then the first bank rule.
CREATE FUNCTION bank.suggest(statement_line_id bigint) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_l   bank.statement_line;
  v_acc text;
  v_r   bank.rule;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_l FROM bank.statement_line x WHERE x.id = suggest.statement_line_id;
  IF v_l.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such statement line';
  END IF;
  SELECT s.account_no INTO v_acc FROM bank.statement s WHERE s.id = v_l.statement_id;
  v_r := bank.rule_for(v_l.label);
  RETURN json_build_object(
    'ledger_lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('entry_line_id', l.id, 'entry_id', e.id, 'ref', e.ref, 'entry_date', e.entry_date,
                                                                  'label', coalesce(l.label, e.label), 'amount', l.debit - l.credit)
                                               ORDER BY abs(e.entry_date - v_l.op_date), e.entry_date, l.id), '[]')
                       FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
                      WHERE l.account_no = v_acc AND l.debit - l.credit = v_l.amount AND abs(e.entry_date - v_l.op_date) <= 5
                        AND bank.entry_line_ok(v_acc, l.id) AND bank.group_of_entry_line(l.id) IS NULL
                        AND NOT bank.being_reversed(e.id)),
    'rule', CASE WHEN v_r.id IS NOT NULL THEN to_jsonb(v_r) END);
END
$$;

-- F5.33, F5.23, F5.17: a draft from a statement line, prefilled from the bank rules.
CREATE FUNCTION bank.draft_from_line(statement_line_id bigint, template_code text DEFAULT NULL, params jsonb DEFAULT '{}') RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_l    bank.statement_line;
  v_s    bank.statement;
  v_a    bank.account;
  v_r    bank.rule;
  v_tpl  text;
  v_g    bigint;
  p      jsonb := coalesce(draft_from_line.params, '{}');
  v_d    uuid;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_l FROM bank.statement_line x WHERE x.id = draft_from_line.statement_line_id;
  IF v_l.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such statement line';
  END IF;
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = v_l.statement_id;
  SELECT x.* INTO v_a FROM bank.account x WHERE x.account_no = v_s.account_no;
  PERFORM bank.lock(v_a.account_no);
  IF v_s.voided_at IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-12', format('Line %s is on a voided statement', v_l.id));
  END IF;
  v_g := bank.group_of_statement_line(v_l.id);
  IF v_g IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-06', format('Line already matched in group %s', v_g));
  END IF;
  IF EXISTS (SELECT 1 FROM core.draft_entry d WHERE d.meta -> 'bank' ->> 'statement_line_id' = v_l.id::text
                AND d.status IN ('draft', 'submitted', 'rejected')) THEN
    PERFORM bank.raise('SYNC-BNK-06', 'Line already matched by an open draft; finish or discard it first');
  END IF;
  -- F5.21, F5.22 (the rule's account only for its own template)
  v_r := bank.rule_for(v_l.label);
  v_tpl := coalesce(draft_from_line.template_code, v_r.template_code);
  IF v_tpl IS NULL THEN
    PERFORM bank.bad_input('Choose a template: no bank rule matches this line');
  END IF;
  p := jsonb_build_object('date', v_l.op_date, 'journal', v_a.journal_code, 'label', v_l.label) || jsonb_strip_nulls(jsonb_build_object('piece_ref', v_l.ref)) || p;
  IF NOT (p ? 'amount' OR p ? 'items')
     AND EXISTS (SELECT 1 FROM core.template t JOIN core.template_line tl ON tl.template_code = t.code AND tl.template_version = t.version
                  WHERE t.code = v_tpl AND t.active AND tl.amount_kind = 'amount') THEN
    p := p || jsonb_build_object('amount', abs(v_l.amount));
  END IF;
  IF v_r.template_code = v_tpl AND v_r.account_no IS NOT NULL AND NOT p ? 'accounts' THEN
    p := p || jsonb_build_object('accounts', (SELECT jsonb_object_agg(tl.account_param, v_r.account_no)
                                                FROM core.template t JOIN core.template_line tl ON tl.template_code = t.code AND tl.template_version = t.version
                                               WHERE t.code = v_tpl AND t.active AND tl.account_source = 'param'));
  END IF;
  p := jsonb_strip_nulls(p);
  PERFORM set_config('sync.audited', 'on', true);
  v_d := core.draft_from_template(v_tpl, p);
  -- F5.23, C16.4
  PERFORM core.draft_set_meta(v_d, jsonb_build_object('statement_line_id', v_l.id));
  PERFORM core.audit('plugin', 'bank_draft_from_line', 'draft_entry', v_d::text, NULL,
                     jsonb_build_object('statement_line_id', v_l.id, 'template', v_tpl, 'params', p), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_d;
END
$$;

-- ---------------------------------------------------------------- the reaction, the checks

-- C16.5, F5.24 (stud 4, the reaction m_20_bank)
CREATE FUNCTION bank.t_reaction() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
DECLARE
  m      jsonb := NEW.meta -> 'bank';
  v_l    bank.statement_line;
  v_s    bank.statement;
  v_g    bigint;
  v_ids  bigint[];
BEGIN
  -- F5.24 GUARD: a reversal has no meta (C9.2)
  IF m IS NULL OR jsonb_typeof(m) <> 'object' OR NOT m ? 'statement_line_id' THEN
    RETURN NULL;
  END IF;
  SELECT x.* INTO v_l FROM bank.statement_line x WHERE x.id = (m ->> 'statement_line_id')::bigint;
  IF v_l.id IS NULL THEN
    RAISE EXCEPTION 'meta.bank.statement_line_id names no statement line';
  END IF;
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = v_l.statement_id;
  -- F5.17
  PERFORM bank.lock(v_s.account_no);
  IF v_s.voided_at IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-12', format('Line %s is on a voided statement', v_l.id));
  END IF;
  v_g := bank.group_of_statement_line(v_l.id);
  IF v_g IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-06', format('Line already matched in group %s', v_g));
  END IF;
  -- the sums are checked by bank.make_group
  SELECT array_agg(l.id ORDER BY l.line_no) INTO v_ids FROM core.entry_line l WHERE l.entry_id = NEW.id AND l.account_no = v_s.account_no;
  IF v_ids IS NULL THEN
    PERFORM bank.raise('SYNC-BNK-05', format('Group doesn''t balance (difference %s)', core.fmt_amount(v_l.amount)));
  END IF;
  -- C12.10, F5.24 (no audit row in a reaction)
  PERFORM bank.make_group(v_s.account_no, ARRAY[v_l.id], v_ids, NULL, (SELECT x.user_id FROM core.me() x));
  RETURN NULL;
END
$$;

-- F5.28 (stud 6, mode reverse): a line of the target entry is in an active group.
CREATE FUNCTION bank.check_reverse(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_g bigint;
BEGIN
  PERFORM core.me();
  -- F5.28 (in mode approve, again for a reversal draft: a match may have come after the request)
  IF check_reverse.mode NOT IN ('reverse', 'approve') THEN
    RETURN;
  END IF;
  SELECT bank.group_of_entry_line(l.id) INTO v_g
    FROM core.draft_entry d JOIN core.entry_line l ON l.entry_id = d.reverses_entry_id
   WHERE d.id = check_reverse.draft_id AND bank.group_of_entry_line(l.id) IS NOT NULL
   ORDER BY l.line_no LIMIT 1;
  IF v_g IS NOT NULL THEN
    severity := 'block';
    message := format('Line already matched in group %s; unmatch it first (SYNC-BNK-06)', v_g);
    RETURN NEXT;
  END IF;
END
$$;

-- F5.26, F5.27 (stud 7)
CREATE FUNCTION bank.check_matched(period_id int) RETURNS SETOF text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p core.period;
  v_a record;
  v_n bigint;
BEGIN
  PERFORM core.me();
  SELECT x.* INTO v_p FROM core.period x WHERE x.id = check_matched.period_id;
  IF v_p.id IS NULL THEN
    RETURN;
  END IF;
  FOR v_a IN SELECT a.account_no, a.bank_name FROM bank.account a JOIN core.journal j ON j.code = a.journal_code
              WHERE a.active AND (j.created_at AT TIME ZONE 'Africa/Casablanca')::date <= v_p.ends_on
              ORDER BY a.account_no LOOP
    IF NOT EXISTS (SELECT 1 FROM bank.statement s WHERE s.account_no = v_a.account_no AND s.voided_at IS NULL AND s.date_to >= v_p.ends_on) THEN
      RETURN NEXT format('Bank statement of %s (%s) missing up to %s', v_a.bank_name, v_a.account_no, core.fmt_date(v_p.ends_on));
    END IF;
    SELECT count(*) INTO v_n FROM bank.statement s JOIN bank.statement_line l ON l.statement_id = s.id
     WHERE s.account_no = v_a.account_no AND s.voided_at IS NULL AND l.op_date <= v_p.ends_on AND bank.group_of_statement_line(l.id) IS NULL;
    IF v_n > 0 THEN
      RETURN NEXT format('%s bank line(s) of %s (%s) up to %s not matched', v_n, v_a.bank_name, v_a.account_no, core.fmt_date(v_p.ends_on));
    END IF;
  END LOOP;
END
$$;

-- ---------------------------------------------------------------- reconciliation (books readers)

CREATE FUNCTION bank.check_reader() RETURNS void
  LANGUAGE plpgsql STABLE
  SET search_path = bank, pg_temp
AS $$
BEGIN
  IF (SELECT m.role FROM core.me() m) NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    PERFORM bank.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
END
$$;

-- F5.34, F5.25, F5.38, F5.39 GUARD: lines of groups wholly ≤ as_of (and sealed ≤ upto_seal) cancel out; every other line
-- dated ≤ as_of counts on its own side. No row before S0 or with no statement.
CREATE FUNCTION bank.reconciliation(account_no text, as_of date, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (statement_balance numeric, ledger_balance numeric, start_difference numeric,
                 unmatched_statement_total numeric, unmatched_ledger_total numeric, holds boolean,
                 unmatched_statement jsonb, unmatched_ledger jsonb)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s0 bank.statement;
BEGIN
  PERFORM bank.check_reader();
  v_s0 := bank.first_statement(reconciliation.account_no);
  IF v_s0.id IS NULL OR reconciliation.as_of IS NULL OR reconciliation.as_of < v_s0.date_from THEN
    RETURN;
  END IF;
  RETURN QUERY
  WITH done AS (
    -- groups whose every line is dated ≤ as_of, and with upto_seal whose every entry line is sealed ≤ it
    SELECT g.id FROM bank.match_group g
     WHERE g.account_no = reconciliation.account_no AND bank.is_active(g.id)
       AND NOT EXISTS (SELECT 1 FROM bank.match_member m JOIN bank.statement_line l ON l.id = m.statement_line_id
                        WHERE m.group_id = g.id AND l.op_date > reconciliation.as_of)
       AND NOT EXISTS (SELECT 1 FROM bank.match_member m JOIN core.entry_line l ON l.id = m.entry_line_id
                         JOIN core.entry e ON e.id = l.entry_id LEFT JOIN core.entry_seal z ON z.entry_id = e.id
                        WHERE m.group_id = g.id AND (e.entry_date > reconciliation.as_of
                                                     OR (reconciliation.upto_seal IS NOT NULL AND (z.id IS NULL OR z.id > reconciliation.upto_seal))))),
  st AS (
    SELECT l.id, l.op_date, l.label, l.ref, l.amount,
           EXISTS (SELECT 1 FROM bank.match_member m JOIN done d ON d.id = m.group_id WHERE m.statement_line_id = l.id) AS matched
      FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id
     WHERE s.account_no = reconciliation.account_no AND s.voided_at IS NULL AND l.op_date <= reconciliation.as_of),
  bk AS (
    -- the ledger lines the balance counts from S0 on (opening entries carry the balance, they are not movements)
    SELECT l.id, e.id AS entry_id, e.ref, e.entry_date, coalesce(l.label, e.label) AS label, l.debit - l.credit AS amount,
           EXISTS (SELECT 1 FROM bank.match_member m JOIN done d ON d.id = m.group_id WHERE m.entry_line_id = l.id) AS matched
      FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.entry_seal z ON z.entry_id = e.id
      JOIN core.journal j ON j.code = e.journal_code
     WHERE l.account_no = reconciliation.account_no AND j.kind <> 'opening'
       AND e.entry_date BETWEEN v_s0.date_from AND reconciliation.as_of
       AND (reconciliation.upto_seal IS NULL OR z.id <= reconciliation.upto_seal)),
  f AS (
    SELECT v_s0.opening_balance + coalesce((SELECT sum(x.amount) FROM st x), 0) AS sb,
           bank.ledger_at(reconciliation.account_no, reconciliation.as_of, reconciliation.upto_seal) AS lb,
           -- F5.38
           bank.ledger_at(reconciliation.account_no, v_s0.date_from - 1, reconciliation.upto_seal) - v_s0.opening_balance AS sd,
           coalesce((SELECT sum(x.amount) FROM st x WHERE NOT x.matched), 0) AS us,
           coalesce((SELECT sum(x.amount) FROM bk x WHERE NOT x.matched), 0) AS ul)
  SELECT f.sb, f.lb, f.sd, f.us, f.ul, f.lb - f.sd + f.us - f.ul = f.sb,
         (SELECT coalesce(jsonb_agg(jsonb_build_object('statement_line_id', x.id, 'op_date', x.op_date, 'label', x.label, 'ref', x.ref,
                                                       'amount', x.amount) ORDER BY x.op_date, x.id), '[]') FROM st x WHERE NOT x.matched),
         (SELECT coalesce(jsonb_agg(jsonb_build_object('entry_line_id', x.id, 'entry_id', x.entry_id, 'ref', x.ref, 'entry_date', x.entry_date,
                                                       'label', x.label, 'amount', x.amount) ORDER BY x.entry_date, x.id), '[]') FROM bk x WHERE NOT x.matched)
    FROM f;
END
$$;

RESET ROLE;

-- ---------------------------------------------------------------- triggers, reaction, checks

-- Created by the migration role: sync_bank does not execute core.t_forbid_change.
-- G7.6
DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['statement_line', 'match_group', 'match_member', 'unmatch'] LOOP
    EXECUTE format('CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON bank.%I FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change()', t);
    EXECUTE format('CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON bank.%I FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change()', t);
  END LOOP;
END
$$;
-- F5.13 (a statement is voided, never deleted)
CREATE TRIGGER a_forbid_delete BEFORE DELETE ON bank.statement FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON bank.statement FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- C16.5, C16.6 GUARD
CREATE CONSTRAINT TRIGGER m_20_bank AFTER INSERT ON core.entry
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION bank.t_reaction();

-- C16.8, C16.9
INSERT INTO core.draft_check (code, plugin, fn) VALUES
  ('bank_reverse', 'bank', 'bank.check_reverse(uuid, text)');
INSERT INTO core.close_check (code, plugin, fn, label) VALUES
  ('bank_matched', 'bank', 'bank.check_matched(int)', 'Bank statements imported and matched');

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA bank FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
  bank.account_set(text, text, text, text, boolean), bank.profile_set(int, jsonb), bank.rule_set(int, text, text, text, int, boolean)
  TO finance_manager;
GRANT EXECUTE ON FUNCTION
  bank.statement_import(text, int, text, bytea, date, date, numeric, numeric, jsonb), bank.statement_void(bigint, text),
  bank.match(bigint[], bigint[], text), bank.unmatch(bigint, text), bank.suggest(bigint), bank.draft_from_line(bigint, text, jsonb)
  TO accountant;
GRANT EXECUTE ON FUNCTION bank.reconciliation(text, date, bigint) TO accountant, finance_manager, auditor;
-- C16.15
GRANT EXECUTE ON FUNCTION bank.check_reverse(uuid, text), bank.check_matched(int) TO sync_engine;

-- migrate:down
