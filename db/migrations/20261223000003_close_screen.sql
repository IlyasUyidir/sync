-- migrate:up

-- The Close screen: the months of a year on a line, and what one of them, or the year, still waits for, with the figures each
-- check compares. Rules: docs/build/features/close.md (F8.28 to F8.31).

SET LOCAL ROLE sync_close;

-- F8.29 (what each check compares, on the last day of the month or today; read with the caller's rights, C16.12)
CREATE FUNCTION close.month_figures(starts_on date, ends_on date) RETURNS TABLE (code text, a numeric, b numeric, note text, due date)
  LANGUAGE plpgsql STABLE
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_day date := least(month_figures.ends_on, core.today());
  v_r   record;
BEGIN
  -- everything written in the month, and what of it is stamped
  SELECT coalesce(sum(l.debit), 0) INTO b FROM core.entry e JOIN core.entry_line l ON l.entry_id = e.id WHERE e.entry_date BETWEEN month_figures.starts_on AND month_figures.ends_on;
  SELECT b + coalesce(sum(l.debit), 0) INTO a FROM core.draft_entry d JOIN core.draft_line l ON l.draft_id = d.id
   WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN month_figures.starts_on AND month_figures.ends_on;
  code := 'drafts'; note := NULL; due := NULL;
  RETURN NEXT;
  -- the statements, and the books with what is on its way to the bank (F5.25)
  IF v_day >= month_figures.starts_on THEN
    SELECT sum(r.statement_balance), sum(r.ledger_balance - r.start_difference - r.unmatched_ledger_total) INTO a, b
      FROM bank.account x CROSS JOIN LATERAL bank.reconciliation(x.account_no, v_day) r WHERE x.active;
    IF a IS NOT NULL THEN
      code := 'bank_matched';
      RETURN NEXT;
    END IF;
  END IF;
  -- the return whose period ends in the month, and what of it is declared
  SELECT r.* INTO v_r FROM tva.returns() r WHERE r.period_to BETWEEN month_figures.starts_on AND month_figures.ends_on;
  IF v_r.id IS NOT NULL THEN
    code := 'tva_filed'; a := v_r.due - v_r.new_credit; b := CASE WHEN v_r.status IN ('validated', 'filed', 'paid') THEN a ELSE 0 END;
    note := v_r.status; due := v_r.deadline;
    RETURN NEXT;
  ELSE
    SELECT n.* INTO v_r FROM tva.next_deadline() n WHERE n.period_to BETWEEN month_figures.starts_on AND month_figures.ends_on;
    IF FOUND THEN
      code := 'tva_filed'; a := NULL; b := NULL; note := NULL; due := v_r.deadline;
      RETURN NEXT;
    END IF;
  END IF;
END
$$;

-- F8.28 to F8.31 (with the rights of its caller, a books reader)
CREATE FUNCTION close.screen(period_id int DEFAULT NULL, year_id int DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today  date := core.today();
  v_p      core.period;
  v_y      core.fiscal_year;
  v_checks json;
  v_an     json;
BEGIN
  IF screen.year_id IS NOT NULL THEN
    SELECT x.* INTO v_y FROM core.fiscal_year x WHERE x.id = screen.year_id;
  ELSE
    -- the oldest month still open, else the last one
    SELECT x.* INTO v_p FROM core.period x
     WHERE CASE WHEN screen.period_id IS NULL THEN true ELSE x.id = screen.period_id END
     ORDER BY x.status <> 'open', CASE WHEN x.status = 'open' THEN x.starts_on END, x.starts_on DESC LIMIT 1;
    SELECT x.* INTO v_y FROM core.fiscal_year x WHERE x.id = v_p.fiscal_year_id;
  END IF;
  IF v_y.id IS NULL THEN
    IF screen.period_id IS NOT NULL OR screen.year_id IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = CASE WHEN screen.year_id IS NULL THEN 'No such period' ELSE 'No such fiscal year' END;
    END IF;
    RETURN json_build_object('as_of', v_today, 'years', '[]'::json, 'year', NULL);
  END IF;
  WITH t AS MATERIALIZED (
    SELECT r.* FROM close.month_track(v_p.id) WITH ORDINALITY r(kind, code, label, ok, message, link, o) WHERE v_p.id IS NOT NULL
    UNION ALL
    SELECT r.* FROM close.year_track(v_y.id) WITH ORDINALITY r(kind, code, label, ok, message, link, o) WHERE v_p.id IS NULL),
  g AS (
    SELECT t.kind, t.code, min(t.label) AS label, bool_and(t.ok) AS ok, min(t.o) AS o,
           coalesce(json_agg(t.message ORDER BY t.o) FILTER (WHERE t.message IS NOT NULL), '[]') AS messages
      FROM t GROUP BY t.kind, t.code)
  SELECT coalesce(json_agg(json_build_object('kind', g.kind, 'code', g.code, 'label', g.label, 'ok', g.ok, 'messages', g.messages,
             'a', round(f.a, 2)::text, 'b', round(f.b, 2)::text, 'note', f.note, 'due', f.due, 'days', f.due - v_today,
             -- F8.4 (who ticked it last)
             'tick', CASE WHEN g.kind = 'item' THEN (SELECT json_build_object('state', k.state, 'by', u.full_name, 'at', k.created_at, 'note', k.note)
                        FROM close.tick k JOIN core.user_directory u ON u.id = k.created_by
                       WHERE k.item_code = g.code AND CASE WHEN v_p.id IS NULL THEN k.fiscal_year_id = v_y.id ELSE k.period_id = v_p.id END ORDER BY k.id DESC LIMIT 1) END)
             ORDER BY CASE g.code WHEN 'drafts' THEN 0 ELSE 1 END, g.o), '[]')
    INTO v_checks
    FROM g LEFT JOIN LATERAL (SELECT x.* FROM close.month_figures(v_p.starts_on, v_p.ends_on) x WHERE v_p.id IS NOT NULL AND x.code = g.code) f ON true
   -- F8.28 (what every month passes shows only when it does not)
   WHERE g.code NOT IN ('month_ended', 'earlier_months', 'an_posted') OR NOT g.ok;
  -- F8.10, F8.14, F8.15 (the opening entries of the next year)
  SELECT json_build_object('year', n.label, 'draft_id', d.id, 'status', d.status, 'date', d.entry_date, 'reason', CASE WHEN d.status = 'rejected' THEN d.reject_reason END) INTO v_an
    FROM close.rollover r JOIN core.fiscal_year n ON n.id = r.next_year_id
    LEFT JOIN LATERAL (SELECT x.* FROM core.draft_entry x WHERE x.journal_code = 'AN' AND x.entry_date = n.starts_on AND x.status <> 'discarded' ORDER BY x.created_at DESC LIMIT 1) d ON true
   WHERE r.closed_year_id = v_y.id;
  RETURN json_build_object(
    'as_of', v_today,
    'years', (SELECT json_agg(json_build_object('id', x.id, 'label', x.label, 'status', x.status) ORDER BY x.starts_on) FROM core.fiscal_year x),
    'year', json_build_object('id', v_y.id, 'label', v_y.label, 'status', v_y.status, 'ends_on', v_y.ends_on, 'closed_at', v_y.closed_at,
              'closed_by', (SELECT u.full_name FROM core.user_directory u WHERE u.id = v_y.closed_by)),
    'months', (SELECT json_agg(json_build_object('id', x.id, 'starts_on', x.starts_on, 'status', x.status, 'closed_at', x.closed_at,
                 'closed_by', (SELECT u.full_name FROM core.user_directory u WHERE u.id = x.closed_by)) ORDER BY x.starts_on) FROM core.period x WHERE x.fiscal_year_id = v_y.id),
    'period_id', v_p.id, 'next', (SELECT x.starts_on FROM core.period x WHERE x.starts_on > v_p.starts_on ORDER BY x.starts_on LIMIT 1),
    'checks', v_checks, 'opening', v_an);
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION close.month_figures(date, date), close.screen(int, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION close.month_figures(date, date), close.screen(int, int) TO accountant, finance_manager, auditor;

-- migrate:down
