-- migrate:up

-- Home screen figures. Rules: docs/build/features/home.md.
-- The five functions run with the caller's rights (F9.8): sync_home owns them and holds no grant of its own,
-- so every read goes through the caller's grants and row security. home has no table.

-- ---------------------------------------------------------------- what the callers need

-- F9.8, F9.1 (core.today() reads only the company's demo date, which core.whoami() already returns: G5.4)
GRANT EXECUTE ON FUNCTION core.today() TO accountant, finance_manager;
-- F9.8, F9.5, R.16
GRANT SELECT ON core.v_chain_status TO auditor;

CREATE SCHEMA home AUTHORIZATION sync_home;
GRANT USAGE ON SCHEMA home TO accountant, finance_manager, auditor, sysadmin;

SET LOCAL ROLE sync_home;

-- ---------------------------------------------------------------- accountant, finance manager

-- F9.1, F9.2, F9.7, F9.10, F9.11, F9.12
CREATE FUNCTION home.kpis() RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_today date;
  v_fy    core.fiscal_year;
  v_py    core.fiscal_year;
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
  -- F9.2 (month to date starts on the 1st, or on the fiscal year's start if later)
  v_m   := date_trunc('month', v_today)::date;
  v_mtd := greatest(v_m, v_fy.starts_on);
  -- F9.10 (the same day numbers, the last day clipped to that month's end)
  v_pm := (v_m - interval '1 month')::date;
  v_ly := (v_m - interval '1 year')::date;

  WITH ranges(k, date_from, date_to) AS (
    VALUES ('month', v_mtd, v_today),
           ('previous_month', least(v_pm + (extract(day FROM v_mtd)::int - 1), v_m - 1),
                              least(v_pm + (extract(day FROM v_today)::int - 1), v_m - 1)),
           ('month_last_year', least(v_ly + (extract(day FROM v_mtd)::int - 1), (v_ly + interval '1 month - 1 day')::date),
                               least(v_ly + (extract(day FROM v_today)::int - 1), (v_ly + interval '1 month - 1 day')::date)),
           ('year', v_fy.starts_on, v_today),
           ('previous_year', v_py.starts_on, (v_today - interval '1 year')::date)),
  -- F9.7 (a range not inside one existing fiscal year is never computed: null, not 0)
  inside AS (
    SELECT x.* FROM ranges x
     WHERE EXISTS (SELECT 1 FROM core.fiscal_year y
                    WHERE x.date_from BETWEEN y.starts_on AND y.ends_on AND x.date_to BETWEEN x.date_from AND y.ends_on)),
  -- F9.1, F9.2, F9.11 (validated entries only: core.trial_balance without drafts)
  figures AS (
    SELECT i.k, i.date_from, i.date_to,
           coalesce(sum(b.credit - b.debit) FILTER (WHERE starts_with(b.account_no, '71')), 0) AS revenue,
           coalesce(sum(b.debit - b.credit) FILTER (WHERE starts_with(b.account_no, '6')), 0) AS expenses,
           coalesce(sum(b.credit - b.debit) FILTER (WHERE starts_with(b.account_no, '7')), 0)
             - coalesce(sum(b.debit - b.credit) FILTER (WHERE starts_with(b.account_no, '6')), 0) AS result,
           coalesce(sum(b.closing) FILTER (WHERE starts_with(b.account_no, '51')), 0) AS cash,
           coalesce(sum(b.closing) FILTER (WHERE starts_with(b.account_no, '3421') OR starts_with(b.account_no, '4421')), 0) AS receivables,
           coalesce(-sum(b.closing) FILTER (WHERE starts_with(b.account_no, '4411') OR starts_with(b.account_no, '4481')), 0) AS payables
      FROM inside i
      LEFT JOIN LATERAL core.trial_balance(i.date_from, i.date_to) b ON b.account_no IS NOT NULL
     GROUP BY i.k, i.date_from, i.date_to),
  -- F9.12
  overdue AS (
    SELECT coalesce(count(*) FILTER (WHERE v.kind = 'sale'), 0) AS sales_count,
           coalesce(sum(v.open_amount) FILTER (WHERE v.kind = 'sale'), 0) AS sales_amount,
           coalesce(count(*) FILTER (WHERE v.kind = 'purchase'), 0) AS purchases_count,
           coalesce(sum(v.open_amount) FILTER (WHERE v.kind = 'purchase'), 0) AS purchases_amount
      FROM inv.v_invoice v
     WHERE v.status = 'overdue')
  SELECT json_build_object(
           'as_of', v_today,
           'month',           (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'month'),
           'previous_month',  (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'previous_month'),
           'month_last_year', (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'month_last_year'),
           'year',            (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'year'),
           'previous_year',   (SELECT json_build_object('from', f.date_from, 'to', f.date_to, 'revenue', f.revenue, 'expenses', f.expenses, 'result', f.result) FROM figures f WHERE f.k = 'previous_year'),
           -- F9.11 (closing balances of the fiscal year to today)
           'cash',        (SELECT f.cash FROM figures f WHERE f.k = 'year'),
           'receivables', (SELECT f.receivables FROM figures f WHERE f.k = 'year'),
           'payables',    (SELECT f.payables FROM figures f WHERE f.k = 'year'),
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

-- F9.1, F9.4 (from due dates, not official)
CREATE FUNCTION home.cash_projection()
  RETURNS TABLE (week int, first_day date, last_day date, inflow numeric, outflow numeric,
                 overdue_inflow numeric, overdue_outflow numeric, ending_cash numeric, negative boolean)
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_today date;
  v_from  date;
  v_cash  numeric;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'accountant' AND v_role IS DISTINCT FROM 'finance_manager' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  v_today := core.today();
  -- F9.4, F9.11 (opening = the cash of the fiscal year to today; none without a fiscal year)
  SELECT y.starts_on INTO v_from FROM core.fiscal_year y WHERE v_today BETWEEN y.starts_on AND y.ends_on;
  IF v_from IS NOT NULL THEN
    SELECT coalesce(sum(b.closing), 0) INTO v_cash
      FROM core.trial_balance(v_from, v_today) b
     WHERE starts_with(b.account_no, '51');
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
           coalesce(sum(f.i), 0) AS i, coalesce(sum(f.o), 0) AS o,
           coalesce(sum(f.i) FILTER (WHERE f.due < v_today), 0) AS oi,
           coalesce(sum(f.o) FILTER (WHERE f.due < v_today), 0) AS oo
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

-- F9.3, R.6 (drafts as they are now; periods ready to close)
CREATE FUNCTION home.todo()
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
    -- own drafts: rejected, then draft, then submitted; each newest first
    RETURN QUERY
    SELECT x.status::text, x.id, x.version, x.entry_date, x.journal_code, x.label, x.piece_ref,
           x.created_by, u.full_name,
           CASE x.status WHEN 'rejected' THEN x.rejected_at WHEN 'submitted' THEN x.submitted_at
                         ELSE coalesce(x.updated_at, x.created_at) END AS at,
           x.reject_reason, NULL::int, NULL::date, NULL::date
      FROM core.draft_entry x
      LEFT JOIN core.user_directory u ON u.id = x.created_by
     WHERE x.created_by = v_user AND x.status IN ('rejected', 'draft', 'submitted')
     ORDER BY array_position(ARRAY['rejected', 'draft', 'submitted'], x.status::text), 10 DESC, x.id;
    RETURN;
  END IF;

  -- R.6 (made by someone else, whatever role the maker had), oldest first
  RETURN QUERY
  SELECT 'to_validate', x.id, x.version, x.entry_date, x.journal_code, x.label, x.piece_ref,
         x.created_by, u.full_name, x.submitted_at, NULL::text, NULL::int, NULL::date, NULL::date
    FROM core.draft_entry x
    LEFT JOIN core.user_directory u ON u.id = x.created_by
   WHERE x.status = 'submitted' AND x.created_by <> v_user
   ORDER BY x.submitted_at, x.id;
  -- periods core.period_close would close now, oldest first: open and ended (C10.2), no live draft dated in them (C10.3),
  -- no earlier open period of their year (C10.4), no blocker (C10.5)
  RETURN QUERY
  SELECT 'to_close', NULL::uuid, NULL::int, NULL::date, NULL::text, NULL::text, NULL::text,
         NULL::uuid, NULL::text, NULL::timestamptz, NULL::text, p.id, p.starts_on, p.ends_on
    FROM core.period p
   WHERE p.status = 'open' AND p.ends_on < v_today
     AND NOT EXISTS (SELECT 1 FROM core.draft_entry x
                      WHERE x.status IN ('draft', 'submitted', 'rejected') AND x.entry_date BETWEEN p.starts_on AND p.ends_on)
     AND NOT EXISTS (SELECT 1 FROM core.period e
                      WHERE e.fiscal_year_id = p.fiscal_year_id AND e.starts_on < p.starts_on AND e.status = 'open')
     AND cardinality(coalesce(core.period_blockers(p.id), '{}')) = 0
   ORDER BY p.starts_on;
END
$$;

-- ---------------------------------------------------------------- auditor

-- F9.5, R.15, R.16 (event windows on the real clock: G3.4)
CREATE FUNCTION home.auditor_summary() RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_since timestamptz := now() - interval '7 days';
  r       json;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'auditor' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;

  WITH events AS (
    SELECT CASE WHEN l.category = 'refusal' THEN 'refusal' ELSE l.action END AS kind,
           l.at, l.user_id, coalesce(u.full_name, l.user_email) AS user_name, l.object_type, l.object_id, l.id AS n
      FROM core.audit_log l
      LEFT JOIN core.user_directory u ON u.id = l.user_id
     WHERE l.at > v_since AND (l.category = 'refusal' OR l.action IN ('period_reopen', 'draft_discard'))
    UNION ALL
    -- validated reversals, by their validation time
    SELECT 'reversal', e.validated_at, e.validated_by, u.full_name, 'entry', e.id::text, e.id
      FROM core.entry e
      LEFT JOIN core.user_directory u ON u.id = e.validated_by
     WHERE e.reverses_entry_id IS NOT NULL AND e.validated_at > v_since)
  SELECT json_build_object(
           'integrity', (SELECT json_build_object('ok', c.ok, 'checked_at', c.checked_at) FROM core.v_chain_status c),
           'since', v_since,
           'counts', json_build_object(
             'refusal',       (SELECT count(*) FROM events e WHERE e.kind = 'refusal'),
             'period_reopen', (SELECT count(*) FROM events e WHERE e.kind = 'period_reopen'),
             'reversal',      (SELECT count(*) FROM events e WHERE e.kind = 'reversal'),
             'draft_discard', (SELECT count(*) FROM events e WHERE e.kind = 'draft_discard')),
           'rows', coalesce((SELECT json_agg(json_build_object('kind', x.kind, 'at', x.at, 'user_id', x.user_id, 'user_name', x.user_name,
                                                               'object_type', x.object_type, 'object_id', x.object_id) ORDER BY x.at DESC, x.n DESC)
                               FROM (SELECT e.* FROM events e ORDER BY e.at DESC, e.n DESC LIMIT 20) x), '[]'))
    INTO r;
  RETURN r;
END
$$;

-- ---------------------------------------------------------------- sysadmin

-- F9.6, F9.9 (no book figure: only the security log, the chain status, the job list and the sessions)
CREATE FUNCTION home.admin_summary() RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
DECLARE
  v_role  text := core.whoami() ->> 'role';
  v_since timestamptz := now() - interval '24 hours';
  r       json;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'sysadmin' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;

  SELECT json_build_object(
           'since', v_since,
           'failed_sign_ins', (SELECT count(*) FROM core.v_security_log s WHERE s.at > v_since AND s.event = 'login_failure'),
           'locks',           (SELECT count(*) FROM core.v_security_log s WHERE s.at > v_since AND s.event = 'login_lock'),
           'suspicious',      (SELECT count(*) FROM core.v_security_log s WHERE s.at > v_since AND s.suspicious),
           'active_sessions', (SELECT count(*) FROM core.user_directory u, core.session_list(u.id) s WHERE s.active),
           'backup',       (SELECT json_build_object('status', j.status, 'finished_at', j.finished_at, 'last_ok_at', j.last_ok_at)
                              FROM ops.v_job_last j WHERE j.job = 'backup'),
           'restore_test', (SELECT json_build_object('status', j.status, 'finished_at', j.finished_at, 'last_ok_at', j.last_ok_at)
                              FROM ops.v_job_last j WHERE j.job = 'restore_test'),
           'integrity',    (SELECT json_build_object('ok', c.ok, 'checked_at', c.checked_at) FROM core.v_chain_status c))
    INTO r;
  RETURN r;
END
$$;

RESET ROLE;

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA home FROM PUBLIC;
-- F9.8, R.30
GRANT EXECUTE ON FUNCTION home.kpis(), home.cash_projection(), home.todo() TO accountant, finance_manager;
GRANT EXECUTE ON FUNCTION home.auditor_summary() TO auditor;
GRANT EXECUTE ON FUNCTION home.admin_summary() TO sysadmin;

-- migrate:down
