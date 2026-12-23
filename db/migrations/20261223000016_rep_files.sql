-- migrate:up

-- The ledger and a journal as one answer each: an answer in rows stops at the 5 000th without a word. Rules:
-- docs/build/features/reports.md (F7.33).

SET LOCAL ROLE sync_rep;

-- F7.33 (the lines of rep.general_ledger, all or the first ones, with their count; exact: that account without its sub-accounts)
CREATE FUNCTION rep.ledger_lines(account_from text, account_to text, date_from date, date_to date, upto_seal bigint DEFAULT NULL, exact boolean DEFAULT false, most int DEFAULT NULL) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
AS $$
  WITH g AS MATERIALIZED (
    SELECT row_number() OVER (ORDER BY x.o) AS n, x.account_no, x.entry_id, x.ref, x.entry_date, x.journal_code, x.label, x.party_name, x.line_no, x.debit, x.credit, x.balance
      FROM rep.general_ledger(ledger_lines.account_from, ledger_lines.account_to, ledger_lines.date_from, ledger_lines.date_to, ledger_lines.upto_seal)
           WITH ORDINALITY AS x(account_no, entry_id, ref, entry_date, journal_code, label, party_name, line_no, debit, credit, balance, o)
     WHERE NOT ledger_lines.exact OR x.account_no = ledger_lines.account_from)
  SELECT json_build_object('count', (SELECT count(*) FROM g),
                           'rows', (SELECT coalesce(json_agg(g ORDER BY g.n), '[]') FROM g WHERE ledger_lines.most IS NULL OR g.n <= ledger_lines.most))
$$;

-- F7.33 (the entries of rep.journal_report and their total)
CREATE FUNCTION rep.journal_lines(journal text, date_from date, date_to date, upto_seal bigint DEFAULT NULL) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
AS $$
  SELECT coalesce(json_agg(x ORDER BY x.n), '[]')
    FROM rep.journal_report(journal_lines.journal, journal_lines.date_from, journal_lines.date_to, journal_lines.upto_seal)
         WITH ORDINALITY AS x(entry_id, number, ref, entry_date, label, debit, credit, n)
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION rep.ledger_lines(text, text, date, date, bigint, boolean, int), rep.journal_lines(text, date, date, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION rep.ledger_lines(text, text, date, date, bigint, boolean, int), rep.journal_lines(text, date, date, bigint) TO accountant, finance_manager, auditor;

-- migrate:down
