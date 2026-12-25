-- migrate:up

-- The ledger of one account, month by month, for Reports. It reads only.

SET LOCAL ROLE sync_rep;

-- F7.34 (as the caller): what went in and out each month from the year's start to a day, and what was left at its end.
CREATE FUNCTION rep.ledger_months(account_no text, date_from date, date_to date) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
AS $$
  WITH g AS MATERIALIZED (
    SELECT x.* FROM rep.general_ledger(ledger_months.account_no, ledger_months.account_no, ledger_months.date_from, ledger_months.date_to) x WHERE x.account_no = ledger_months.account_no),
  m AS (
    SELECT s::date AS starts_on, least((s + interval '1 month - 1 day')::date, ledger_months.date_to) AS day
      FROM generate_series(date_trunc('month', ledger_months.date_from::timestamp), ledger_months.date_to::timestamp, interval '1 month') s),
  t AS (
    SELECT m.starts_on, m.day, coalesce(sum(g.debit) FILTER (WHERE g.entry_date >= m.starts_on), 0) AS debit, coalesce(sum(g.credit) FILTER (WHERE g.entry_date >= m.starts_on), 0) AS credit,
           coalesce(sum(coalesce(g.debit, 0) - coalesce(g.credit, 0) + CASE WHEN g.entry_id IS NULL THEN g.balance ELSE 0 END), 0) AS balance,
           count(g.entry_id) FILTER (WHERE g.entry_date >= m.starts_on) AS lines
      FROM m LEFT JOIN g ON g.entry_date <= m.day GROUP BY m.starts_on, m.day)
  SELECT json_build_object('debit', round(coalesce(sum(t.debit), 0), 2)::text, 'credit', round(coalesce(sum(t.credit), 0), 2)::text,
           'months', coalesce(json_agg(json_build_object('starts_on', t.starts_on, 'day', t.day, 'debit', round(t.debit, 2)::text, 'credit', round(t.credit, 2)::text, 'balance', round(t.balance, 2)::text, 'lines', t.lines) ORDER BY t.starts_on), '[]'))
    FROM t
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION rep.ledger_months(text, date, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION rep.ledger_months(text, date, date) TO accountant, finance_manager, auditor;

-- migrate:down
