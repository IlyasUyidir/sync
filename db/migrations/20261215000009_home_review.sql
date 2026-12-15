-- migrate:up

-- Home after its build review. Rules: docs/build/features/home.md.
-- Balances carry the year before while the opening entries wait (F9.11); the to-do dates a draft by when it entered
-- its status (F9.13, C7.25); each function reads one snapshot, close checks included (F9.8).
-- The functions keep their owner, grants and SECURITY INVOKER.

SET LOCAL ROLE sync_home;

-- F9.1, F9.2, F9.7, F9.10, F9.11, F9.12
CREATE OR REPLACE FUNCTION home.kpis() RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_today date;
  v_fy    core.fiscal_year;
  v_py    core.fiscal_year;
  v_by    core.fiscal_year;
  v_cy    core.fiscal_year;
  v_mtd   date;
  v_m     date;
  v_pm    date;
  v_ly    date;
  r       json;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'accountant' AND v_role IS DISTINCT FROM 'finance_manager' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  -- F9.1
  v_today := core.today();
  SELECT y.* INTO v_fy FROM core.fiscal_year y WHERE v_today BETWEEN y.starts_on AND y.ends_on;
  SELECT y.* INTO v_py FROM core.fiscal_year y WHERE y.ends_on < v_fy.starts_on ORDER BY y.ends_on DESC LIMIT 1;
  -- F9.11 (balances: the latest fiscal year started; before the next one opens, nothing is posted after its end)
  SELECT y.* INTO v_by FROM core.fiscal_year y WHERE y.starts_on <= v_today ORDER BY y.starts_on DESC LIMIT 1;
  -- F9.11 (until that year's opening entries are posted, the closing of the year before is carried, once)
  IF v_by.id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.entry e WHERE e.fiscal_year_id = v_by.id AND e.journal_code = 'AN') THEN
    SELECT y.* INTO v_cy FROM core.fiscal_year y WHERE y.ends_on < v_by.starts_on ORDER BY y.ends_on DESC LIMIT 1;
  END IF;
  -- F9.2 (month to date starts on the 1st, or on the fiscal year's start if later)
  v_m   := date_trunc('month', v_today)::date;
  v_mtd := greatest(v_m, v_fy.starts_on);
  -- F9.10 (the same day numbers, each clipped to that month's end)
  v_pm := (v_m - interval '1 month')::date;
  v_ly := (v_m - interval '1 year')::date;

  WITH ranges(k, date_from, date_to) AS (
    VALUES ('month', v_mtd, v_today),
           ('previous_month', least(v_pm + (extract(day FROM v_mtd)::int - 1), v_m - 1),
                              least(v_pm + (extract(day FROM v_today)::int - 1), v_m - 1)),
           ('month_last_year', least(v_ly + (extract(day FROM v_mtd)::int - 1), (v_ly + interval '1 month - 1 day')::date),
                               least(v_ly + (extract(day FROM v_today)::int - 1), (v_ly + interval '1 month - 1 day')::date)),
           ('year', v_fy.starts_on, v_today),
           ('previous_year', v_py.starts_on, (v_today - interval '1 year')::date),
           ('balances', v_by.starts_on, least(v_today, v_by.ends_on)),
           ('carry', v_cy.starts_on, v_cy.ends_on)),
  -- F9.7 (a range not inside one existing fiscal year is never computed: null, not 0); each range read once
  inside AS (
    SELECT DISTINCT x.date_from, x.date_to FROM ranges x
     WHERE EXISTS (SELECT 1 FROM core.fiscal_year y
                    WHERE x.date_from BETWEEN y.starts_on AND y.ends_on AND x.date_to BETWEEN x.date_from AND y.ends_on)),
  -- F9.1, F9.2, F9.11 (validated entries only: core.trial_balance without drafts)
  totals AS (
    SELECT i.date_from, i.date_to,
           coalesce(sum(b.credit - b.debit) FILTER (WHERE starts_with(b.account_no, '71')), 0) AS revenue,
           coalesce(sum(b.debit - b.credit) FILTER (WHERE starts_with(b.account_no, '6')), 0) AS expenses,
           coalesce(sum(b.credit - b.debit) FILTER (WHERE starts_with(b.account_no, '7')), 0)
             - coalesce(sum(b.debit - b.credit) FILTER (WHERE starts_with(b.account_no, '6')), 0) AS result,
           coalesce(sum(b.closing) FILTER (WHERE starts_with(b.account_no, '51')), 0) AS cash,
           coalesce(sum(b.closing) FILTER (WHERE starts_with(b.account_no, '3421') OR starts_with(b.account_no, '4421')), 0) AS receivables,
           coalesce(-sum(b.closing) FILTER (WHERE starts_with(b.account_no, '4411') OR starts_with(b.account_no, '4481')), 0) AS payables
      FROM inside i
      LEFT JOIN LATERAL core.trial_balance(i.date_from, i.date_to) b ON b.account_no IS NOT NULL
     GROUP BY i.date_from, i.date_to),
  figures AS (
    SELECT x.k, t.* FROM ranges x JOIN totals t USING (date_from, date_to)),
  -- F9.12
  overdue AS (
    SELECT coalesce(count(*) FILTER (WHERE v.kind = 'sale'), 0) AS sales_count,
           coalesce(sum(v.open_amount) FILTER (WHERE v.kind = 'sale'), 0) AS sales_amount,
           coalesce(count(*) FILTER (WHERE v.kind = 'purchase'), 0) AS purchases_count,
           coalesce(sum(v.open_amount) FILTER (WHERE v.kind = 'purchase'), 0) AS purchases_amount
      FROM inv.v_invoice v
     WHERE v.status = 'overdue')
  -- F9.13
  SELECT json_build_object(
           'as_of', v_today,
           'month',           (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'month'),
           'previous_month',  (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'previous_month'),
           'month_last_year', (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'month_last_year'),
           'year',            (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'year'),
           'previous_year',   (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'previous_year'),
           -- F9.11 (closing balances, plus the carried closing; none before the first year)
           'cash',        (SELECT f.cash FROM figures f WHERE f.k = 'balances') + coalesce((SELECT f.cash FROM figures f WHERE f.k = 'carry'), 0),
           'receivables', (SELECT f.receivables FROM figures f WHERE f.k = 'balances') + coalesce((SELECT f.receivables FROM figures f WHERE f.k = 'carry'), 0),
           'payables',    (SELECT f.payables FROM figures f WHERE f.k = 'balances') + coalesce((SELECT f.payables FROM figures f WHERE f.k = 'carry'), 0),
           'overdue', (SELECT json_build_object('sales', json_build_object('count', o.sales_count, 'amount', o.sales_amount),
                                                'purchases', json_build_object('count', o.purchases_count, 'amount', o.purchases_amount))
                         FROM overdue o),
           -- F9.12
           'tva', (SELECT json_build_object('period_from', d.period_from, 'period_to', d.period_to, 'deadline', d.deadline,
                                            'days_left', d.days_left, 'alert', d.alert)
                     FROM tva.v_next_deadline d LIMIT 1))
    INTO r;
  RETURN r;
END
$$;

-- F9.1, F9.4, F9.13 (from due dates, not official; amounts with 2 decimals)
CREATE OR REPLACE FUNCTION home.cash_projection()
  RETURNS TABLE (week int, first_day date, last_day date, inflow numeric, outflow numeric,
                 overdue_inflow numeric, overdue_outflow numeric, ending_cash numeric, negative boolean)
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_today date;
  v_by    core.fiscal_year;
  v_cy    core.fiscal_year;
  v_cash  numeric;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'accountant' AND v_role IS DISTINCT FROM 'finance_manager' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  v_today := core.today();
  -- F9.4, F9.11 (opening = the cash of home.kpis(), read the same way; none before the first fiscal year)
  SELECT y.* INTO v_by FROM core.fiscal_year y WHERE y.starts_on <= v_today ORDER BY y.starts_on DESC LIMIT 1;
  IF v_by.id IS NOT NULL THEN
    SELECT coalesce(sum(b.closing), 0) INTO v_cash
      FROM core.trial_balance(v_by.starts_on, least(v_today, v_by.ends_on)) b
     WHERE starts_with(b.account_no, '51');
    IF NOT EXISTS (SELECT 1 FROM core.entry e WHERE e.fiscal_year_id = v_by.id AND e.journal_code = 'AN') THEN
      SELECT y.* INTO v_cy FROM core.fiscal_year y WHERE y.ends_on < v_by.starts_on ORDER BY y.ends_on DESC LIMIT 1;
      IF v_cy.id IS NOT NULL THEN
        v_cash := v_cash + (SELECT coalesce(sum(b.closing), 0) FROM core.trial_balance(v_cy.starts_on, v_cy.ends_on) b
                             WHERE starts_with(b.account_no, '51'));
      END IF;
    END IF;
  END IF;

  RETURN QUERY
  WITH weeks AS (
    SELECT n, v_today + 7 * (n - 1) AS d1, v_today + 7 * n - 1 AS d2 FROM generate_series(1, 4) n),
  flows AS (
    -- inflow: 3421 and its sub-accounts, debit lines add, credit lines subtract
    -- outflow: 4411, 4481 and their sub-accounts, credit lines add, debit lines subtract
    SELECT o.due_date AS due,
           CASE WHEN starts_with(o.account_no, '3421') THEN CASE WHEN o.debit > 0 THEN o.open_amount ELSE -o.open_amount END ELSE 0 END AS i,
           CASE WHEN starts_with(o.account_no, '3421') THEN 0 WHEN o.credit > 0 THEN o.open_amount ELSE -o.open_amount END AS o
      FROM inv.v_open_item o
     WHERE (starts_with(o.account_no, '3421') OR starts_with(o.account_no, '4411') OR starts_with(o.account_no, '4481'))
       AND o.open_amount <> 0 AND o.due_date <= v_today + 27
    UNION ALL
    -- the TVA still due of validated or filed returns, on their deadline
    SELECT r.deadline, 0, coalesce(r.due, 0) - coalesce(r.paid, 0)
      FROM tva.v_return r
     WHERE r.status IN ('validated', 'filed') AND r.deadline <= v_today + 27),
  per_week AS (
    -- what fell due before today is in week 1
    SELECT w.n, w.d1, w.d2,
           round(coalesce(sum(f.i), 0), 2) AS i, round(coalesce(sum(f.o), 0), 2) AS o,
           round(coalesce(sum(f.i) FILTER (WHERE f.due < v_today), 0), 2) AS oi,
           round(coalesce(sum(f.o) FILTER (WHERE f.due < v_today), 0), 2) AS oo
      FROM weeks w
      LEFT JOIN flows f ON greatest(f.due, v_today) BETWEEN w.d1 AND w.d2
     GROUP BY w.n, w.d1, w.d2)
  SELECT p.n, p.d1, p.d2, p.i, p.o, p.oi, p.oo,
         v_cash + sum(p.i - p.o) OVER (ORDER BY p.n),
         v_cash + sum(p.i - p.o) OVER (ORDER BY p.n) < 0
    FROM per_week p
   ORDER BY p.n;
END
$$;

-- F9.3, F9.13, R.6 (drafts as they are now; periods ready to close)
CREATE OR REPLACE FUNCTION home.todo()
  RETURNS TABLE (list text, draft_id uuid, version int, entry_date date, journal_code text, label text, piece_ref text,
                 maker uuid, maker_name text, at timestamptz, reject_reason text,
                 period_id int, starts_on date, ends_on date)
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me    json := core.whoami();
  v_user  uuid := (v_me -> 'user' ->> 'id')::uuid;
  v_role  text := v_me ->> 'role';
  v_today date;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'accountant' AND v_role IS DISTINCT FROM 'finance_manager' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  v_today := core.today();

  IF v_role = 'accountant' THEN
    -- own drafts: rejected, then draft, then submitted; each newest first by when it entered its status (C7.25)
    RETURN QUERY
    SELECT x.status::text, x.id, x.version, x.entry_date, x.journal_code, x.label, x.piece_ref,
           x.created_by, u.full_name,
           x.status_at,
           x.reject_reason, NULL::int, NULL::date, NULL::date
      FROM core.draft_entry x
      LEFT JOIN core.user_directory u ON u.id = x.created_by
     WHERE x.created_by = v_user AND x.status IN ('rejected', 'draft', 'submitted')
     ORDER BY array_position(ARRAY['rejected', 'draft', 'submitted'], x.status::text), x.status_at DESC, x.id;
    RETURN;
  END IF;

  -- R.6 (made by someone else, whatever role the maker had), oldest first
  RETURN QUERY
  SELECT 'to_validate', x.id, x.version, x.entry_date, x.journal_code, x.label, x.piece_ref,
         x.created_by, u.full_name, x.status_at, NULL::text, NULL::int, NULL::date, NULL::date
    FROM core.draft_entry x
    LEFT JOIN core.user_directory u ON u.id = x.created_by
   WHERE x.status = 'submitted' AND x.created_by <> v_user
   ORDER BY x.status_at, x.id;
  -- periods core.period_close would close now, oldest first: open and ended (C10.2), no live draft dated in them (C10.3),
  -- no earlier open period of their year (C10.4), no blocker (C10.5); the close checks run only on what passes the rest
  RETURN QUERY
  WITH candidate AS MATERIALIZED (
    SELECT p.id, p.starts_on, p.ends_on
      FROM core.period p
     WHERE p.status = 'open' AND p.ends_on < v_today
       AND NOT EXISTS (SELECT 1 FROM core.draft_entry x
                        WHERE x.status IN ('draft', 'submitted', 'rejected') AND x.entry_date BETWEEN p.starts_on AND p.ends_on)
       AND NOT EXISTS (SELECT 1 FROM core.period e
                        WHERE e.fiscal_year_id = p.fiscal_year_id AND e.starts_on < p.starts_on AND e.status = 'open'))
  SELECT 'to_close', NULL::uuid, NULL::int, NULL::date, NULL::text, NULL::text, NULL::text,
         NULL::uuid, NULL::text, NULL::timestamptz, NULL::text, c.id, c.starts_on, c.ends_on
    FROM candidate c
   WHERE cardinality(coalesce(core.period_blockers(c.id), '{}')) = 0
   ORDER BY c.starts_on;
END
$$;

-- F9.8 (one snapshot per call: the API starts the request's transaction at this level, so a close check that waits
-- for a lock still reads what the call started with; a direct call keeps the caller's level)
ALTER FUNCTION home.kpis()            SET default_transaction_isolation = 'repeatable read';
ALTER FUNCTION home.cash_projection() SET default_transaction_isolation = 'repeatable read';
ALTER FUNCTION home.todo()            SET default_transaction_isolation = 'repeatable read';
ALTER FUNCTION home.auditor_summary() SET default_transaction_isolation = 'repeatable read';
ALTER FUNCTION home.admin_summary()   SET default_transaction_isolation = 'repeatable read';

RESET ROLE;

-- migrate:down
