-- migrate:up

-- The bank close check exempts an account by its ledger, not by when its journal was created. Rules: docs/build/features/bank.md.

SET LOCAL ROLE sync_bank;

-- F5.26, F5.27 (stud 7)
CREATE OR REPLACE FUNCTION bank.check_matched(period_id int) RETURNS SETOF text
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
  -- an account not yet in use by the period end (no ledger line, no statement) is exempt
  FOR v_a IN SELECT a.account_no, a.bank_name FROM bank.account a
              WHERE a.active
                AND (EXISTS (SELECT 1 FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
                              WHERE l.account_no = a.account_no AND e.entry_date <= v_p.ends_on)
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

RESET ROLE;

-- migrate:down
