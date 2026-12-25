-- migrate:up

-- The last lines of each bank account's statements, for Settings to show how a file is read and what a rule would catch. It reads only.

SET LOCAL ROLE sync_bank;

-- F5.49 (as the caller). `matched`: the line has its entry already. A voided statement has no lines any more (F5.12).
CREATE FUNCTION bank.settings_lines() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
AS $$
  SELECT coalesce(json_agg(json_build_object('id', x.id, 'account_no', x.account_no, 'date', x.op_date, 'label', x.label, 'ref', x.ref, 'amount', x.amount::text, 'matched', x.matched) ORDER BY x.op_date DESC, x.id DESC), '[]')
    FROM (SELECT l.id, s.account_no, l.op_date, l.label, l.ref, l.amount, EXISTS (SELECT 1 FROM bank.match_member m WHERE m.statement_line_id = l.id AND NOT EXISTS (SELECT 1 FROM bank.unmatch u WHERE u.group_id = m.group_id)) AS matched,
                 row_number() OVER (PARTITION BY s.account_no ORDER BY l.op_date DESC, l.id DESC) AS n
            FROM bank.statement_line l JOIN bank.statement s ON s.id = l.statement_id WHERE s.voided_at IS NULL) x
   WHERE x.n <= 200
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION bank.settings_lines() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bank.settings_lines() TO finance_manager;

-- migrate:down
