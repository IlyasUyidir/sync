-- migrate:up

-- Bank: a sub-account registered while its first entry is validated. Both take the lock of the bank account the lines
-- belong to, so one waits for the other. Rules: docs/build/features/bank.md.

SET LOCAL ROLE sync_bank;

-- F5.36, F5.1, F5.2, F5.37, F5.17, F5.40
CREATE OR REPLACE FUNCTION bank.account_set(account_no text, journal_code text, bank_name text, rib text, active boolean DEFAULT true) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = bank, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_old bank.account;
  v_up  text;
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
  -- F5.40 (the bank account above it first, in account order: a validation on one of its sub-accounts holds that lock
  -- until it commits, so the lines are read once it has)
  v_up := bank.parent_bank(account_set.account_no);
  IF v_up IS NOT NULL THEN
    PERFORM bank.lock(v_up);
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
  -- F5.40 (every validation on a bank account takes the locks of the bank accounts its lines belong to, in account order,
  -- so a registration under way is waited for, and a registration that waits then sees these lines)
  FOR v_acc IN SELECT DISTINCT bank.account_of(l.account_no) a FROM core.entry_line l
                WHERE l.entry_id = NEW.id AND bank.account_of(l.account_no) IS NOT NULL ORDER BY a LOOP
    PERFORM bank.lock(v_acc);
  END LOOP;
  v_acc := NULL;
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

RESET ROLE;

-- migrate:down
