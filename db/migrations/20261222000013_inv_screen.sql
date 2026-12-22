-- migrate:up

-- What the Invoices screen reads: one side, its parties with their invoices of the month, the aged balance and a payment
-- that waits for its invoice. Rules: docs/build/features/invoices.md (F4.72 to F4.75).

SET LOCAL ROLE sync_inv;

-- F4.74 (1 → A, 26 → Z, 27 → AA)
CREATE FUNCTION inv.letter(n bigint) RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = inv, pg_temp
BEGIN ATOMIC
  WITH RECURSIVE r(rest, s) AS (
    SELECT letter.n, ''
    UNION ALL
    SELECT (r.rest - 1) / 26, chr(65 + ((r.rest - 1) % 26)::int) || r.s FROM r WHERE r.rest > 0)
  SELECT r.s FROM r WHERE r.rest = 0;
END;

-- F4.73
CREATE FUNCTION inv.screen(side text DEFAULT 'customers', after uuid DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_page  int := 50;
  v_sale  boolean := screen.side = 'customers';
  v_kind  text := CASE WHEN screen.side = 'customers' THEN 'sale' ELSE 'purchase' END;
  v_acc   text := CASE WHEN screen.side = 'customers' THEN '3421' ELSE '4411' END;
  v_today date := core.today();
  v_month date := date_trunc('month', v_today)::date;
BEGIN
  PERFORM inv.check_reader();
  IF screen.side IS NULL OR screen.side NOT IN ('customers', 'suppliers') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'side is customers or suppliers';
  END IF;
  IF screen.after IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.party p WHERE p.id = screen.after) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  RETURN (
    WITH
    -- the posted invoices of the side, a reversed one left out (F4.24), each with its line on the party
    il AS MATERIALIZED (
      SELECT i.id, i.party_id, i.invoice_date, i.due_date, coalesce(n.ref, i.supplier_number) AS number, e.id AS entry_id, e.entry_date,
             l.id AS line_id, l.account_no, l.debit + l.credit AS ttc
        FROM inv.invoice i
        JOIN core.entry e ON e.draft_id = i.draft_id
        CROSS JOIN LATERAL (SELECT x.* FROM core.entry_line x WHERE x.entry_id = e.id AND x.party_id IS NOT NULL AND x.account_no = v_acc
                             ORDER BY x.line_no LIMIT 1) l
        LEFT JOIN inv.invoice_number n ON n.invoice_id = i.id
       WHERE i.kind = v_kind AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)),
    -- F4.56 (the matches that stand: the invoice's line, the line that settles it, and whether that one is a credit note's)
    act AS MATERIALIZED (
      SELECT a.id, a.amount, a.on_date, CASE WHEN v_sale THEN a.debit_line_id ELSE a.credit_line_id END AS line_id,
             CASE WHEN v_sale THEN a.credit_line_id ELSE a.debit_line_id END AS by_line
        FROM inv.v_allocation_active a),
    cn AS MATERIALIZED (
      SELECT x.id AS line_id FROM inv.invoice c JOIN core.entry e ON e.draft_id = c.draft_id JOIN core.entry_line x ON x.entry_id = e.id
       WHERE c.kind = v_kind || '_credit'),
    st AS (
      SELECT act.line_id, coalesce(sum(act.amount) FILTER (WHERE cn.line_id IS NOT NULL), 0) AS credited,
             coalesce(sum(act.amount) FILTER (WHERE cn.line_id IS NULL), 0) AS settled, max(act.on_date) AS last_on
        FROM act LEFT JOIN cn ON cn.line_id = act.by_line GROUP BY act.line_id),
    -- F4.72 (open at some time in the month: still open, or settled since it began; credited in full, nothing is left to show)
    shown AS MATERIALIZED (
      SELECT il.*, il.ttc - coalesce(st.credited, 0) AS total, coalesce(st.credited, 0) AS credited, coalesce(st.settled, 0) AS settled,
             il.ttc - coalesce(st.credited, 0) - coalesce(st.settled, 0) AS open,
             CASE WHEN il.ttc - coalesce(st.credited, 0) - coalesce(st.settled, 0) > 0 AND il.due_date < v_today THEN v_today - il.due_date END AS late
        FROM il LEFT JOIN st ON st.line_id = il.line_id
       WHERE il.ttc - coalesce(st.credited, 0) > 0
         AND (il.ttc - coalesce(st.credited, 0) - coalesce(st.settled, 0) > 0 OR st.last_on >= v_month)),
    -- the most days late first, then by name
    pt AS MATERIALIZED (
      SELECT s.party_id, p.name, sum(s.total) AS total, sum(s.settled) AS settled, sum(s.open) AS open, max(s.late) AS late,
             row_number() OVER (ORDER BY max(s.late) DESC NULLS LAST, lower(p.name), s.party_id) AS n
        FROM shown s JOIN core.party p ON p.id = s.party_id GROUP BY s.party_id, p.name),
    pg AS MATERIALIZED (
      SELECT pt.* FROM pt WHERE pt.n > coalesce((SELECT x.n FROM pt x WHERE x.party_id = screen.after), 0) ORDER BY pt.n LIMIT v_page),
    -- F4.75 (a payment not used up and an open invoice of the same amount, the oldest of each; neither entry on its way out, F4.35)
    wait AS MATERIALIZED (
      SELECT l.id AS by_line, l.party_id, e.id AS entry_id, e.entry_date, e.label, e.ref, s.id AS invoice_id, s.number, s.due_date, s.line_id, s.open
        FROM (SELECT x.id, x.entry_id, x.party_id, CASE WHEN v_sale THEN x.credit ELSE x.debit END - coalesce(used.amount, 0) AS rest
                FROM core.entry_line x
                LEFT JOIN (SELECT act.by_line, sum(act.amount) AS amount FROM act GROUP BY act.by_line) used ON used.by_line = x.id
               WHERE x.account_no = v_acc AND x.party_id IS NOT NULL) l
        JOIN core.entry e ON e.id = l.entry_id
        JOIN shown s ON s.party_id = l.party_id AND s.open = l.rest
       WHERE l.rest > 0 AND e.journal_code <> 'AN' AND e.reverses_entry_id IS NULL
         AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)
         AND NOT EXISTS (SELECT 1 FROM core.draft_entry d WHERE d.reverses_entry_id IN (e.id, s.entry_id) AND d.status IN ('draft', 'submitted', 'rejected'))
       ORDER BY e.entry_date, l.id, s.due_date, s.id LIMIT 1),
    -- F4.74 (each payment's letter: its place among those of its party ever matched, in the order of their first match)
    lt AS MATERIALIZED (
      SELECT x.id AS by_line, x.party_id, row_number() OVER (PARTITION BY x.party_id ORDER BY min(a.id)) AS n
        FROM inv.allocation a JOIN core.entry_line x ON x.id = CASE WHEN v_sale THEN a.credit_line_id ELSE a.debit_line_id END
       WHERE a.kind = 'match' AND x.account_no = v_acc AND x.party_id IN (SELECT pg.party_id FROM pg UNION SELECT wait.party_id FROM wait)
       GROUP BY x.id, x.party_id),
    dots AS MATERIALIZED (
      SELECT act.line_id, json_agg(json_build_object('letter', inv.letter(lt.n), 'date', act.on_date, 'amount', round(act.amount, 2)::text)
                                   ORDER BY act.on_date, lt.n) AS list
        FROM (SELECT a.line_id, a.by_line, max(a.on_date) AS on_date, sum(a.amount) AS amount FROM act a GROUP BY a.line_id, a.by_line) act
        JOIN lt ON lt.by_line = act.by_line
       WHERE NOT EXISTS (SELECT 1 FROM cn WHERE cn.line_id = act.by_line) GROUP BY act.line_id),
    iv AS MATERIALIZED (
      SELECT s.party_id, json_agg(json_build_object(
               'id', s.id, 'number', s.number, 'date', s.invoice_date, 'due', s.due_date, 'total', round(s.total, 2)::text,
               'credited', round(s.credited, 2)::text, 'settled', round(s.settled, 2)::text, 'open', round(s.open, 2)::text,
               'late', s.late, 'dots', coalesce(dots.list, '[]')) ORDER BY s.invoice_date, s.number, s.id) AS list
        FROM shown s JOIN pg ON pg.party_id = s.party_id LEFT JOIN dots ON dots.line_id = s.line_id GROUP BY s.party_id),
    ag AS (SELECT * FROM inv.aged_balance(v_today, screen.side))
    SELECT json_build_object(
      'as_of', v_today, 'side', screen.side,
      -- F4.72 (the timeline: from the middle of the second month before to the end of the second month after)
      'from', (v_month - interval '2 months')::date + 14, 'to', (v_month + interval '3 months')::date - 1,
      'invoiced', (SELECT round(coalesce(sum(pt.total), 0), 2)::text FROM pt), 'settled', (SELECT round(coalesce(sum(pt.settled), 0), 2)::text FROM pt),
      'even', (SELECT coalesce(sum(pt.open), 0) = 0 FROM pt),
      'parties', (
        SELECT coalesce(json_agg(json_build_object(
                 'party_id', pg.party_id, 'name', pg.name, 'invoiced', round(pg.total, 2)::text, 'settled', round(pg.settled, 2)::text,
                 'open', round(pg.open, 2)::text, 'late', pg.late,
                 -- F4.71
                 'reminded', EXISTS (SELECT 1 FROM inv.reminder m WHERE m.party_id = pg.party_id AND m.on_date = v_today),
                 'invoices', iv.list) ORDER BY pg.n), '[]') FROM pg JOIN iv ON iv.party_id = pg.party_id),
      'count', (SELECT count(*) FROM pt),
      'next', (SELECT x.party_id FROM pg x WHERE x.n = (SELECT max(pg.n) FROM pg) AND x.n < (SELECT count(*) FROM pt)),
      -- F4.43 (what is not applied yet, on its own)
      'aged', (
        SELECT json_build_object(
                 'open', round(coalesce(sum(ag.not_due + ag.d1_30 + ag.d31_60 + ag.d61_90 + ag.d91_120 + ag.over_120), 0), 2)::text,
                 'not_due', round(coalesce(sum(ag.not_due), 0), 2)::text, 'd1_30', round(coalesce(sum(ag.d1_30), 0), 2)::text,
                 'd31_60', round(coalesce(sum(ag.d31_60), 0), 2)::text,
                 'over_60', round(coalesce(sum(ag.d61_90 + ag.d91_120 + ag.over_120), 0), 2)::text,
                 'unapplied', round(-coalesce(sum(ag.unapplied), 0), 2)::text) FROM ag),
      'waiting', (
        SELECT json_build_object(
                 'party_id', w.party_id, 'party', p.name, 'entry_id', w.entry_id, 'ref', w.ref, 'label', w.label, 'date', w.entry_date,
                 'invoice_id', w.invoice_id, 'number', w.number, 'due', w.due_date, 'amount', round(w.open, 2)::text,
                 'debit_line_id', CASE WHEN v_sale THEN w.line_id ELSE w.by_line END, 'credit_line_id', CASE WHEN v_sale THEN w.by_line ELSE w.line_id END,
                 'letter', inv.letter(coalesce((SELECT lt.n FROM lt WHERE lt.by_line = w.by_line),
                                               (SELECT count(*) + 1 FROM lt WHERE lt.party_id = w.party_id))))
          FROM wait w JOIN core.party p ON p.id = w.party_id)));
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION inv.letter(bigint), inv.screen(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION inv.screen(text, uuid) TO accountant, finance_manager, auditor;

-- migrate:down
