-- migrate:up

-- Bank: lines belong to the nearest registered account, locks before reads, money-only balances,
-- reversal checks under the account locks, a reconciliation that adds up after a first statement is replaced.
-- Rules: docs/build/features/bank.md.

SET LOCAL ROLE sync_bank;

-- G6.3 (SYNC-INV-10 is raised by bank_reverse, C9.10)
CREATE OR REPLACE FUNCTION bank.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = bank, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-BNK-03', 'SYNC-BNK-04', 'SYNC-BNK-06', 'SYNC-BNK-07', 'SYNC-BNK-12', 'SYNC-BNK-15',
                                 'SYNC-BNK-16', 'SYNC-BNK-18', 'SYNC-BNK-19', 'SYNC-REF-02', 'SYNC-ECR-10', 'SYNC-INV-10') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

-- F5.5, F5.7 (an amount of money: finite, below 10^12, at most 2 decimals as given)
CREATE FUNCTION bank.money_ok(x numeric) RETURNS boolean
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = bank, pg_temp
  RETURN coalesce(abs(x) < 1e12 AND scale(x) <= 2, false);

-- F5.40 (the registered bank account a ledger account belongs to; null: none)
CREATE FUNCTION bank.account_of(ledger_account text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT a.account_no FROM bank.account a WHERE account_of.ledger_account LIKE a.account_no || '%'
           ORDER BY length(a.account_no) DESC LIMIT 1);

-- F5.40 (the registered bank account a bank account sits under; null: none)
CREATE FUNCTION bank.parent_bank(account_no text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT a.account_no FROM bank.account a WHERE parent_bank.account_no LIKE a.account_no || '%'
             AND a.account_no <> parent_bank.account_no
           ORDER BY length(a.account_no) DESC LIMIT 1);

-- F5.17, F5.38, F5.40: an entry line that can join a group of the account: validated, its account belongs to the bank
-- account, dated on or after its first non-voided statement's date_from (AN carries a balance, C5.8).
CREATE OR REPLACE FUNCTION bank.entry_line_ok(account_no text, line_id bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.journal j ON j.code = e.journal_code
                  WHERE l.id = entry_line_ok.line_id AND bank.account_of(l.account_no) = entry_line_ok.account_no AND j.kind <> 'opening'
                    AND e.entry_date >= (bank.first_statement(entry_line_ok.account_no)).date_from);

-- C13.12 (the balance of the account and its sub-accounts at the end of day d, within d's fiscal year, its opening
-- entries included; null when no fiscal year holds d)
CREATE OR REPLACE FUNCTION bank.ledger_at(account_no text, d date, upto_seal bigint) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN (SELECT b.closing FROM core.fiscal_year y CROSS JOIN LATERAL core.account_balance(ledger_at.account_no, y.starts_on,
                                                                                         ledger_at.d, ledger_at.upto_seal) b
           WHERE ledger_at.d BETWEEN y.starts_on AND y.ends_on);

-- F5.25, F5.40 (the ledger balance of a bank account: its accounts, less the bank accounts registered under it)
CREATE FUNCTION bank.own_ledger(account_no text, d date, upto_seal bigint) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
  RETURN bank.ledger_at(own_ledger.account_no, own_ledger.d, own_ledger.upto_seal)
         - coalesce((SELECT sum(bank.ledger_at(c.account_no, own_ledger.d, own_ledger.upto_seal)) FROM bank.account c
                      WHERE bank.parent_bank(c.account_no) = own_ledger.account_no), 0);

-- F5.1, F5.40
CREATE OR REPLACE FUNCTION bank.t_account_check() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = bank, pg_temp
AS $$
DECLARE
  v_up text;
BEGIN
  -- a new bank account (an upsert of an existing one fires this trigger too)
  IF TG_OP = 'INSERT' AND NOT EXISTS (SELECT 1 FROM bank.account a WHERE a.account_no = NEW.account_no) THEN
    IF NOT EXISTS (SELECT 1 FROM core.account a WHERE a.number = NEW.account_no AND a.active) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422',
        MESSAGE = format('Account %s can''t take entries (inactive or has sub-accounts)', NEW.account_no), HINT = 'SYNC-ECR-03';
    END IF;
    -- F5.40 (lines already counted by the bank account above it never move to this one)
    v_up := bank.parent_bank(NEW.account_no);
    IF v_up IS NOT NULL AND EXISTS (SELECT 1 FROM core.entry_line l WHERE l.account_no LIKE NEW.account_no || '%') THEN
      PERFORM bank.raise('SYNC-BNK-19', format('Account %s already has entries of bank account %s; register a new sub-account instead',
                                               NEW.account_no, v_up));
    END IF;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.journal j WHERE j.code = NEW.journal_code AND j.kind = 'bank' AND j.account_no = NEW.account_no) THEN
    PERFORM bank.bad_input(format('Journal %s must be a bank journal with account %s', NEW.journal_code, NEW.account_no));
  END IF;
  RETURN NEW;
END
$$;

-- F5.36, F5.3, F5.4 (the old row is read under its row lock, so the audit shows what the change replaced)
CREATE OR REPLACE FUNCTION bank.profile_set(id int, profile jsonb) RETURNS int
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
    SELECT x.* INTO v_old FROM bank.import_profile x WHERE x.id = profile_set.id FOR UPDATE;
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

-- F5.36, F5.21, F5.22 (the old row is read under its row lock)
CREATE OR REPLACE FUNCTION bank.rule_set(id int, pattern text, template_code text, account_no text DEFAULT NULL, priority int DEFAULT 100,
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
    SELECT x.* INTO v_old FROM bank.rule x WHERE x.id = rule_set.id FOR UPDATE;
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

-- F5.29, F5.5–F5.12, F5.17
CREATE OR REPLACE FUNCTION bank.statement_import(account_no text, profile_id int, filename text, sha256 bytea, date_from date, date_to date,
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
  -- F5.7
  IF statement_import.date_from IS NULL OR statement_import.date_to IS NULL OR statement_import.date_from > statement_import.date_to
     OR NOT bank.money_ok(statement_import.opening)
     OR (statement_import.closing IS NOT NULL AND NOT bank.money_ok(statement_import.closing))
     OR coalesce(btrim(statement_import.filename), '') = '' OR octet_length(statement_import.sha256) IS DISTINCT FROM 32
     OR jsonb_typeof(statement_import.lines) IS DISTINCT FROM 'array' THEN
    PERFORM bank.bad_input('The statement needs its dates (from ≤ to), its balances (at most 2 decimals), the file name, its SHA-256 and its lines');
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
    IF v_date IS NULL OR coalesce(btrim(v_l ->> 'label'), '') = '' OR NOT bank.money_ok(v_amt) THEN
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
    IF NOT bank.money_ok(v_close) THEN
      PERFORM bank.bad_input('The computed closing balance is out of range');
    END IF;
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

-- F5.30, F5.13, F5.14 GUARD, F5.17 (the account is read first, it never changes; the statement after the lock)
CREATE OR REPLACE FUNCTION bank.statement_void(id bigint, reason text) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me  uuid;
  v_acc text;
  v_s   bank.statement;
  v_g   bigint;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.account_no INTO v_acc FROM bank.statement x WHERE x.id = statement_void.id;
  IF v_acc IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such statement';
  END IF;
  PERFORM bank.lock(v_acc);
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = statement_void.id;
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

-- F5.31, F5.15–F5.19, F5.40
CREATE OR REPLACE FUNCTION bank.match(statement_line_ids bigint[], entry_line_ids bigint[], note text DEFAULT NULL) RETURNS bigint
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
  -- the account: of the statement lines, else the bank account of the first entry line
  IF cardinality(match.statement_line_ids) > 0 THEN
    SELECT s.account_no INTO v_acc FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id
     WHERE l.id = match.statement_line_ids[1];
    IF v_acc IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = format('No statement line %s', match.statement_line_ids[1]);
    END IF;
  ELSIF cardinality(match.entry_line_ids) > 0 THEN
    v_acc := bank.account_of((SELECT l.account_no FROM core.entry_line l WHERE l.id = match.entry_line_ids[1]));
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

-- F5.32, F5.20, F5.13, F5.40: ledger lines of the same amount within ±5 days, nearest first; then the first bank rule.
CREATE OR REPLACE FUNCTION bank.suggest(statement_line_id bigint) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_l   bank.statement_line;
  v_s   bank.statement;
  v_r   bank.rule;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_l FROM bank.statement_line x WHERE x.id = suggest.statement_line_id;
  IF v_l.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such statement line';
  END IF;
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = v_l.statement_id;
  -- F5.13
  IF v_s.voided_at IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-12', format('Line %s is on a voided statement', v_l.id));
  END IF;
  v_r := bank.rule_for(v_l.label);
  RETURN json_build_object(
    'ledger_lines', (SELECT coalesce(jsonb_agg(jsonb_build_object('entry_line_id', l.id, 'entry_id', e.id, 'ref', e.ref, 'entry_date', e.entry_date,
                                                                  'label', coalesce(l.label, e.label), 'amount', l.debit - l.credit)
                                               ORDER BY abs(e.entry_date - v_l.op_date), e.entry_date, l.id), '[]')
                       FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
                      WHERE l.account_no LIKE v_s.account_no || '%' AND l.debit - l.credit = v_l.amount
                        AND abs(e.entry_date - v_l.op_date) <= 5
                        AND bank.entry_line_ok(v_s.account_no, l.id) AND bank.group_of_entry_line(l.id) IS NULL
                        AND NOT bank.being_reversed(e.id)),
    'rule', CASE WHEN v_r.id IS NOT NULL THEN to_jsonb(v_r) END);
END
$$;

-- F5.33, F5.23, F5.17: a draft from a statement line, prefilled from the bank rules. Its creation's audit row is core's (C11.5).
CREATE OR REPLACE FUNCTION bank.draft_from_line(statement_line_id bigint, template_code text DEFAULT NULL, params jsonb DEFAULT '{}') RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_acc  text;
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
  SELECT s.account_no INTO v_acc FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id
   WHERE l.id = draft_from_line.statement_line_id;
  IF v_acc IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such statement line';
  END IF;
  -- F5.17 (the statement and the account are read after the lock)
  PERFORM bank.lock(v_acc);
  SELECT x.* INTO v_l FROM bank.statement_line x WHERE x.id = draft_from_line.statement_line_id;
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = v_l.statement_id;
  SELECT x.* INTO v_a FROM bank.account x WHERE x.account_no = v_acc;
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
  v_d := core.draft_from_template(v_tpl, p);
  -- F5.23, C16.4 (C11.5: the meta is no second action)
  PERFORM set_config('sync.audited', 'on', true);
  PERFORM core.draft_set_meta(v_d, jsonb_build_object('statement_line_id', v_l.id));
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_d;
END
$$;

-- C16.5, F5.24, F5.40 (stud 4, the reaction m_20_bank)
CREATE OR REPLACE FUNCTION bank.t_reaction() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
DECLARE
  m      jsonb := NEW.meta -> 'bank';
  v_acc  text;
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
  SELECT x.account_no INTO v_acc FROM bank.statement x WHERE x.id = v_l.statement_id;
  -- F5.17 (the statement is read after the lock)
  PERFORM bank.lock(v_acc);
  SELECT x.* INTO v_s FROM bank.statement x WHERE x.id = v_l.statement_id;
  IF v_s.voided_at IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-12', format('Line %s is on a voided statement', v_l.id));
  END IF;
  v_g := bank.group_of_statement_line(v_l.id);
  IF v_g IS NOT NULL THEN
    PERFORM bank.raise('SYNC-BNK-06', format('Line already matched in group %s', v_g));
  END IF;
  -- the sums are checked by bank.make_group
  SELECT array_agg(l.id ORDER BY l.line_no) INTO v_ids FROM core.entry_line l
   WHERE l.entry_id = NEW.id AND bank.account_of(l.account_no) = v_acc;
  IF v_ids IS NULL THEN
    PERFORM bank.raise('SYNC-BNK-05', format('Group doesn''t balance (difference %s)', core.fmt_amount(v_l.amount)));
  END IF;
  -- C12.10, F5.24 (no audit row in a reaction)
  PERFORM bank.make_group(v_acc, ARRAY[v_l.id], v_ids, NULL, (SELECT x.user_id FROM core.me() x));
  RETURN NULL;
END
$$;

-- F5.28, C9.10 (stud 6, mode reverse): a line of the target entry is in an active group. The locks of the target's bank
-- accounts, in account order, come first: a match under way is seen, and a match that waits sees the reversal draft.
CREATE OR REPLACE FUNCTION bank.check_reverse(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_target bigint;
  v_acc    text;
  v_g      bigint;
BEGIN
  PERFORM core.me();
  -- F5.28 (in mode approve, again for a reversal draft: a match may have come after the request)
  IF check_reverse.mode NOT IN ('reverse', 'approve') THEN
    RETURN;
  END IF;
  SELECT d.reverses_entry_id INTO v_target FROM core.draft_entry d WHERE d.id = check_reverse.draft_id;
  IF v_target IS NULL THEN
    RETURN;
  END IF;
  -- F5.17
  FOR v_acc IN SELECT DISTINCT bank.account_of(l.account_no) a FROM core.entry_line l
                WHERE l.entry_id = v_target AND bank.account_of(l.account_no) IS NOT NULL ORDER BY a LOOP
    PERFORM bank.lock(v_acc);
  END LOOP;
  SELECT bank.group_of_entry_line(l.id) INTO v_g FROM core.entry_line l
   WHERE l.entry_id = v_target AND bank.group_of_entry_line(l.id) IS NOT NULL
   ORDER BY l.line_no LIMIT 1;
  IF v_g IS NOT NULL THEN
    PERFORM bank.raise('SYNC-INV-10', format('Line is matched (bank group %s); unmatch it first', v_g));
  END IF;
END
$$;

-- F5.26, F5.27, F5.40 (stud 7). The locks of every bank account, in account order, come first: a void, an import or a
-- match under way is waited for, and every read after them sees one state.
CREATE OR REPLACE FUNCTION bank.check_matched(period_id int) RETURNS SETOF text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p   core.period;
  v_a   record;
  v_acc text;
  v_n   bigint;
BEGIN
  PERFORM core.me();
  SELECT x.* INTO v_p FROM core.period x WHERE x.id = check_matched.period_id;
  IF v_p.id IS NULL THEN
    RETURN;
  END IF;
  -- F5.17
  FOR v_acc IN SELECT a.account_no FROM bank.account a ORDER BY a.account_no LOOP
    PERFORM bank.lock(v_acc);
  END LOOP;
  -- an account not yet in use by the period end (no ledger line, no statement) is exempt
  FOR v_a IN SELECT a.account_no, a.bank_name FROM bank.account a
              WHERE a.active
                AND (EXISTS (SELECT 1 FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
                              WHERE l.account_no LIKE a.account_no || '%' AND bank.account_of(l.account_no) = a.account_no
                                AND e.entry_date <= v_p.ends_on)
                     OR EXISTS (SELECT 1 FROM bank.statement s
                                 WHERE s.account_no = a.account_no AND s.voided_at IS NULL AND s.date_from <= v_p.ends_on))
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

-- F5.34, F5.25, F5.38, F5.39 GUARD, F5.40: lines of groups wholly ≤ as_of, after S0's start (and sealed ≤ upto_seal), cancel
-- out; every other line of the account dated ≤ as_of counts on its own side. No row before S0 or with no statement.
CREATE OR REPLACE FUNCTION bank.reconciliation(account_no text, as_of date, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (statement_balance numeric, ledger_balance numeric, start_difference numeric,
                 unmatched_statement_total numeric, unmatched_ledger_total numeric, holds boolean,
                 unmatched_statement jsonb, unmatched_ledger jsonb)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_s0 bank.statement;
  v_lb numeric;
BEGIN
  PERFORM bank.check_reader();
  v_s0 := bank.first_statement(reconciliation.account_no);
  IF v_s0.id IS NULL OR reconciliation.as_of IS NULL OR reconciliation.as_of < v_s0.date_from THEN
    RETURN;
  END IF;
  -- C13.12 (a date in no fiscal year has no ledger balance)
  v_lb := bank.own_ledger(reconciliation.account_no, reconciliation.as_of, reconciliation.upto_seal);
  IF v_lb IS NULL THEN
    PERFORM bank.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
  RETURN QUERY
  WITH done AS (
    -- groups whose every line is dated ≤ as_of and no entry line before S0, and with upto_seal whose every entry line
    -- is sealed ≤ it
    SELECT g.id FROM bank.match_group g
     WHERE g.account_no = reconciliation.account_no AND bank.is_active(g.id)
       AND NOT EXISTS (SELECT 1 FROM bank.match_member m JOIN bank.statement_line l ON l.id = m.statement_line_id
                        WHERE m.group_id = g.id AND l.op_date > reconciliation.as_of)
       AND NOT EXISTS (SELECT 1 FROM bank.match_member m JOIN core.entry_line l ON l.id = m.entry_line_id
                         JOIN core.entry e ON e.id = l.entry_id LEFT JOIN core.entry_seal z ON z.entry_id = e.id
                        WHERE m.group_id = g.id AND (e.entry_date > reconciliation.as_of OR e.entry_date < v_s0.date_from
                                                     OR (reconciliation.upto_seal IS NOT NULL AND (z.id IS NULL OR z.id > reconciliation.upto_seal))))),
  st AS (
    SELECT l.id, l.op_date, l.label, l.ref, l.amount,
           EXISTS (SELECT 1 FROM bank.match_member m JOIN done d ON d.id = m.group_id WHERE m.statement_line_id = l.id) AS matched
      FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id
     WHERE s.account_no = reconciliation.account_no AND s.voided_at IS NULL AND l.op_date <= reconciliation.as_of),
  bk AS (
    -- the ledger lines of the bank account the balance counts from S0 on (AN carries the balance, it is no movement)
    SELECT l.id, e.id AS entry_id, e.ref, e.entry_date, coalesce(l.label, e.label) AS label, l.debit - l.credit AS amount,
           EXISTS (SELECT 1 FROM bank.match_member m JOIN done d ON d.id = m.group_id WHERE m.entry_line_id = l.id) AS matched
      FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.entry_seal z ON z.entry_id = e.id
      JOIN core.journal j ON j.code = e.journal_code
     WHERE l.account_no LIKE reconciliation.account_no || '%' AND bank.account_of(l.account_no) = reconciliation.account_no
       AND j.kind <> 'opening'
       AND e.entry_date BETWEEN v_s0.date_from AND reconciliation.as_of
       AND (reconciliation.upto_seal IS NULL OR z.id <= reconciliation.upto_seal)),
  f AS (
    SELECT v_s0.opening_balance + coalesce((SELECT sum(x.amount) FROM st x), 0) AS sb,
           v_lb AS lb,
           -- F5.38 (no fiscal year yet before S0: the books started at 0)
           coalesce(bank.own_ledger(reconciliation.account_no, v_s0.date_from - 1, reconciliation.upto_seal), 0)
             - v_s0.opening_balance AS sd,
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

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA bank FROM PUBLIC;

-- migrate:down
