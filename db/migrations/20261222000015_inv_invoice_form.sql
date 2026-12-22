-- migrate:up

-- A sale written on the invoice itself: what its fields choose from, what it books while it is typed, one invoice opened, and
-- the drafts beside the invoices on the timeline. Rules: docs/build/features/invoices.md (F4.73, F4.76 to F4.79).

SET LOCAL ROLE sync_inv;

-- F4.73, F4.76
CREATE OR REPLACE FUNCTION inv.screen(side text DEFAULT 'customers', after uuid DEFAULT NULL) RETURNS json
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
    -- F4.76 (the drafts of the side's invoices, whatever their date: beside the sums, never in them)
    dr AS MATERIALIZED (
      SELECT i.id, i.party_id, i.invoice_date, i.due_date, d.piece_ref, d.status,
             (SELECT coalesce(sum(l.debit + l.credit), 0) FROM core.draft_line l WHERE l.draft_id = d.id AND l.party_id IS NOT NULL AND l.account_no = v_acc) AS total
        FROM inv.invoice i JOIN core.draft_entry d ON d.id = i.draft_id
       WHERE i.kind = v_kind AND d.status IN ('draft', 'submitted', 'rejected')),
    -- the most days late first, then by name; a party with drafts alone has its lane too
    pt AS MATERIALIZED (
      SELECT p.id AS party_id, p.name, coalesce(s.total, 0) AS total, coalesce(s.settled, 0) AS settled, coalesce(s.open, 0) AS open, s.late,
             row_number() OVER (ORDER BY s.late DESC NULLS LAST, lower(p.name), p.id) AS n
        FROM (SELECT shown.party_id FROM shown UNION SELECT dr.party_id FROM dr) x
        JOIN core.party p ON p.id = x.party_id
        LEFT JOIN (SELECT shown.party_id, sum(shown.total) AS total, sum(shown.settled) AS settled, sum(shown.open) AS open, max(shown.late) AS late
                     FROM shown GROUP BY shown.party_id) s ON s.party_id = p.id),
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
    dv AS MATERIALIZED (
      SELECT dr.party_id, json_agg(json_build_object('id', dr.id, 'piece_ref', dr.piece_ref, 'date', dr.invoice_date, 'due', dr.due_date,
                                                     'total', round(dr.total, 2)::text, 'status', dr.status) ORDER BY dr.invoice_date, dr.piece_ref, dr.id) AS list
        FROM dr JOIN pg ON pg.party_id = dr.party_id GROUP BY dr.party_id),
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
                 'invoices', coalesce(iv.list, '[]'), 'drafts', coalesce(dv.list, '[]')) ORDER BY pg.n), '[]') FROM pg LEFT JOIN iv ON iv.party_id = pg.party_id LEFT JOIN dv ON dv.party_id = pg.party_id),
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

-- F4.77
CREATE FUNCTION inv.invoice_form() RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today date := core.today();
BEGIN
  PERFORM core.me_as('accountant');
  RETURN (
    WITH
    -- what each customer still owes on posted sales, late or not (F4.42)
    act AS MATERIALIZED (SELECT a.debit_line_id AS line_id, sum(a.amount) AS amount FROM inv.v_allocation_active a GROUP BY a.debit_line_id),
    owed AS (
      SELECT i.party_id, i.due_date, l.debit - coalesce(act.amount, 0) AS open
        FROM inv.invoice i
        JOIN core.entry e ON e.draft_id = i.draft_id
        JOIN core.entry_line l ON l.entry_id = e.id AND l.account_no = '3421' AND l.party_id IS NOT NULL
        LEFT JOIN act ON act.line_id = l.id
       WHERE i.kind = 'sale'),
    due AS (
      SELECT owed.party_id, coalesce(sum(owed.open) FILTER (WHERE owed.due_date < v_today), 0) AS late,
             max(v_today - owed.due_date) FILTER (WHERE owed.due_date < v_today) AS days,
             coalesce(sum(owed.open) FILTER (WHERE owed.due_date >= v_today), 0) AS not_due
        FROM owed WHERE owed.open > 0 GROUP BY owed.party_id),
    acc AS (
      SELECT a.number, a.label FROM core.account a
       WHERE a.active AND a.number LIKE '71%' AND NOT EXISTS (SELECT 1 FROM core.account s WHERE s.parent = a.number))
    SELECT json_build_object(
      'today', v_today,
      'company', (SELECT json_build_object('name', c.name, 'address', c.address, 'city', c.city, 'ice', btrim(c.ice::text), 'if_number', c.if_number,
                                           'rc_number', c.rc_number, 'tp_number', c.tp_number, 'capital', round(c.capital, 2)::text)
                    FROM core.company c WHERE c.id = 1),
      'customers', (
        SELECT coalesce(json_agg(json_build_object(
                 'id', p.id, 'name', p.name, 'ice', btrim(p.ice::text), 'address', p.address, 'city', p.city,
                 'late', round(coalesce(due.late, 0), 2)::text, 'late_days', due.days, 'not_due', round(coalesce(due.not_due, 0), 2)::text)
                 ORDER BY lower(p.name), p.id), '[]')
          FROM core.party p LEFT JOIN due ON due.party_id = p.id WHERE p.active AND p.kind IN ('customer', 'both')),
      'accounts', (SELECT coalesce(json_agg(json_build_object('number', acc.number, 'label', acc.label) ORDER BY acc.number), '[]') FROM acc),
      -- the account goods are sold under, where the chart has it
      'account_no', (SELECT acc.number FROM acc ORDER BY acc.number <> '7111', acc.number LIMIT 1),
      'tax_codes', (SELECT coalesce(json_agg(json_build_object('code', c.code, 'label', c.label) ORDER BY c.code), '[]') FROM core.tva_code c WHERE c.active)));
END
$$;

-- F4.78 (what inv.invoice_create or inv.invoice_update would write; nothing is)
CREATE FUNCTION inv.invoice_check(invoice jsonb, id uuid DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_i    inv.invoice;
  v_n    jsonb;
  v_ver  int;
  v_days int;
  v_last date;
BEGIN
  PERFORM core.me_as('accountant');
  IF invoice_check.id IS NOT NULL THEN
    SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = invoice_check.id;
    IF v_i.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
    END IF;
  END IF;
  IF coalesce(v_i.kind, invoice_check.invoice ->> 'kind', '') <> 'sale' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'kind must be sale';
  END IF;
  v_n := inv.invoice_content('sale', invoice_check.invoice, NULL, v_i.id);
  -- a draft keeps the version of its template (F4.60)
  SELECT coalesce((SELECT d.template_version FROM core.draft_entry d WHERE d.id = v_i.draft_id),
                  (SELECT t.version FROM core.template t WHERE t.code = 'SALE' AND t.active)) INTO v_ver;
  SELECT p.payment_terms_days INTO v_days FROM core.party p WHERE p.id = (v_n ->> 'party_id')::uuid;
  -- F4.20
  SELECT o.invoice_date INTO v_last
    FROM inv.invoice_number n JOIN inv.invoice o ON o.id = n.invoice_id
   WHERE n.series = 'FAC' AND n.fiscal_year_id = (SELECT p.fiscal_year_id FROM core.period p WHERE (v_n ->> 'posting_date')::date BETWEEN p.starts_on AND p.ends_on)
   ORDER BY n.number DESC LIMIT 1;
  RETURN (
    WITH l AS MATERIALIZED (
      SELECT e.line_no, e.account_no, a.label AS account, e.tax_code, e.debit, e.credit
        FROM core.engine_lines('SALE', v_ver, inv.params_of('sale', v_n, NULL)) e JOIN core.account a ON a.number = e.account_no)
    SELECT json_build_object(
      'date', v_n ->> 'invoice_date', 'due', v_n ->> 'due_date', 'days', (v_n ->> 'due_date')::date - (v_n ->> 'invoice_date')::date,
      'terms', v_days, 'posting_date', v_n ->> 'posting_date',
      'items', (SELECT json_agg(round((i.e ->> 'ht')::numeric, 2)::text ORDER BY i.o) FROM jsonb_array_elements(v_n -> 'items') WITH ORDINALITY i(e, o)),
      'ht', (SELECT round(sum((i.e ->> 'ht')::numeric), 2)::text FROM jsonb_array_elements(v_n -> 'items') i(e)),
      'taxes', (SELECT coalesce(json_agg(json_build_object('code', x.tax_code, 'label', c.label, 'amount', round(x.amount, 2)::text) ORDER BY x.tax_code), '[]')
                  FROM (SELECT l.tax_code, sum(l.credit) AS amount FROM l WHERE left(l.account_no, 4) = '4455' GROUP BY l.tax_code) x
                  JOIN core.tva_code c ON c.code = x.tax_code),
      'ttc', (SELECT round(sum(l.debit), 2)::text FROM l),
      'lines', (SELECT json_agg(json_build_object('account_no', l.account_no, 'account', l.account, 'tax_code', l.tax_code,
                                                  'debit', round(l.debit, 2)::text, 'credit', round(l.credit, 2)::text) ORDER BY l.line_no) FROM l),
      'problems', (SELECT coalesce(json_agg(json_build_object('severity', x.severity, 'code', x.code, 'message', x.message) ORDER BY x.o), '[]')
                     FROM (SELECT 1 AS o, 'block' AS severity, s.code, s.message FROM inv.sale_problems((v_n ->> 'party_id')::uuid) s
                           UNION ALL
                           SELECT 2, 'warn', NULL, format('Dated before the last numbered invoice (%s)', core.fmt_date(v_last))
                            WHERE v_last > (v_n ->> 'invoice_date')::date) x)));
END
$$;

-- F4.79
CREATE FUNCTION inv.invoice_open(id uuid) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me    uuid;
  v_today date := core.today();
  v_i     inv.invoice;
  v_d     core.draft_entry;
  v_e     core.entry;
  v_l     core.entry_line;
  v_sale  boolean;
  v_acc   text;
  v_snap  inv.invoice_snapshot;
BEGIN
  PERFORM inv.check_reader();
  SELECT m.user_id INTO v_me FROM core.me() m;
  SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = invoice_open.id AND x.kind IN ('sale', 'purchase');
  IF v_i.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
  END IF;
  v_sale := v_i.kind = 'sale';
  v_acc := CASE WHEN v_sale THEN '3421' ELSE '4411' END;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = v_i.draft_id;
  SELECT x.* INTO v_e FROM core.entry x WHERE x.draft_id = v_i.draft_id;
  SELECT x.* INTO v_l FROM core.entry_line x WHERE x.entry_id = v_e.id AND x.party_id IS NOT NULL AND x.account_no = v_acc ORDER BY x.line_no LIMIT 1;
  SELECT x.* INTO v_snap FROM inv.invoice_snapshot x WHERE x.invoice_id = v_i.id;
  RETURN (
    WITH
    -- F4.74
    lt AS (
      SELECT x.id AS by_line, row_number() OVER (ORDER BY min(a.id)) AS n
        FROM core.entry_line x JOIN inv.allocation a ON x.id = CASE WHEN v_sale THEN a.credit_line_id ELSE a.debit_line_id END
       WHERE a.kind = 'match' AND x.account_no = v_acc AND x.party_id = v_i.party_id GROUP BY x.id),
    st AS MATERIALIZED (
      SELECT x.id AS by_line, x.entry_id, max(a.on_date) AS on_date, sum(a.amount) AS amount,
             EXISTS (SELECT 1 FROM inv.invoice c WHERE c.draft_id = e.draft_id AND c.kind = v_i.kind || '_credit') AS credit, e.ref, e.entry_date, lt.n
        FROM inv.v_allocation_active a
        JOIN core.entry_line x ON x.id = CASE WHEN v_sale THEN a.credit_line_id ELSE a.debit_line_id END
        JOIN core.entry e ON e.id = x.entry_id JOIN lt ON lt.by_line = x.id
       WHERE v_l.id = CASE WHEN v_sale THEN a.debit_line_id ELSE a.credit_line_id END
       GROUP BY x.id, x.entry_id, e.draft_id, e.ref, e.entry_date, lt.n),
    w AS (
      SELECT v_l.debit + v_l.credit AS ttc, coalesce(sum(st.amount) FILTER (WHERE st.credit), 0) AS credited,
             coalesce(sum(st.amount) FILTER (WHERE NOT st.credit), 0) AS settled FROM st),
    ln AS (
      SELECT l.line_no, l.account_no, l.tax_code, l.debit, l.credit FROM core.entry_line l WHERE l.entry_id = v_e.id
      UNION ALL
      SELECT l.line_no, l.account_no, l.tax_code, l.debit, l.credit FROM core.draft_line l WHERE v_e.id IS NULL AND l.draft_id = v_d.id)
    SELECT json_build_object(
      'as_of', v_today, 'id', v_i.id, 'kind', v_i.kind,
      'number', CASE WHEN v_sale THEN (SELECT n.ref FROM inv.invoice_number n WHERE n.invoice_id = v_i.id) ELSE v_i.supplier_number END,
      'piece_ref', v_d.piece_ref, 'date', v_i.invoice_date, 'due', v_i.due_date, 'posting_date', v_i.posting_date, 'days', v_i.due_date - v_i.invoice_date,
      'terms', (SELECT p.payment_terms_days FROM core.party p WHERE p.id = v_i.party_id), 'notes', v_i.notes,
      -- F4.21 (a numbered invoice as it was sent)
      'party', (SELECT json_build_object('id', p.id, 'name', coalesce(v_snap.customer ->> 'name', p.name), 'ice', btrim(CASE WHEN v_snap.customer IS NULL THEN p.ice::text ELSE v_snap.customer ->> 'ice' END),
                                         'address', CASE WHEN v_snap.customer IS NULL THEN p.address ELSE v_snap.customer ->> 'address' END,
                                         'city', CASE WHEN v_snap.customer IS NULL THEN p.city ELSE v_snap.customer ->> 'city' END)
                  FROM core.party p WHERE p.id = v_i.party_id),
      'company', (SELECT json_build_object('name', x.s ->> 'name', 'address', x.s ->> 'address', 'city', x.s ->> 'city', 'ice', btrim(x.s ->> 'ice'),
                                           'if_number', x.s ->> 'if_number', 'rc_number', x.s ->> 'rc_number', 'tp_number', x.s ->> 'tp_number',
                                           'capital', round((x.s ->> 'capital')::numeric, 2)::text)
                    FROM (SELECT coalesce(v_snap.seller, to_jsonb(c)) AS s FROM core.company c WHERE c.id = 1) x),
      'items', (SELECT coalesce(json_agg(json_build_object('description', t.description, 'quantity', trim_scale(t.quantity)::text, 'unit_price', round(t.unit_price, 2)::text,
                                                           'discount_pct', trim_scale(t.discount_pct)::text, 'tva_code', t.tva_code, 'account_no', t.account_no,
                                                           'account', a.label, 'ht', round(t.ht, 2)::text) ORDER BY t.line_no), '[]')
                  FROM inv.invoice_item t JOIN core.account a ON a.number = t.account_no WHERE t.invoice_id = v_i.id),
      'ht', (SELECT round(coalesce(sum(t.ht), 0), 2)::text FROM inv.invoice_item t WHERE t.invoice_id = v_i.id),
      'taxes', (SELECT coalesce(json_agg(json_build_object('code', x.tax_code, 'label', c.label, 'amount', round(x.amount, 2)::text) ORDER BY x.tax_code), '[]')
                  FROM (SELECT ln.tax_code, sum(ln.debit + ln.credit) AS amount FROM ln WHERE left(ln.account_no, 4) IN ('4455', '3455') GROUP BY ln.tax_code) x
                  JOIN core.tva_code c ON c.code = x.tax_code),
      'ttc', (SELECT round(coalesce(sum(ln.debit + ln.credit), 0), 2)::text FROM ln WHERE ln.account_no = v_acc),
      'lines', (SELECT json_agg(json_build_object('account_no', ln.account_no, 'account', a.label, 'tax_code', ln.tax_code, 'debit', round(ln.debit, 2)::text,
                                                  'credit', round(ln.credit, 2)::text) ORDER BY ln.line_no) FROM ln JOIN core.account a ON a.number = ln.account_no),
      'document_id', v_d.document_id,
      'draft', json_build_object('id', v_d.id, 'version', v_d.version, 'status', v_d.status, 'mine', v_d.created_by = v_me,
                                 'maker', (SELECT u.full_name FROM core.user_directory u WHERE u.id = v_d.created_by),
                                 'reason', CASE WHEN v_d.status = 'rejected' THEN v_d.reject_reason END,
                                 'by', (SELECT u.full_name FROM core.user_directory u WHERE v_d.status = 'rejected' AND u.id = v_d.rejected_by)),
      'entry', CASE WHEN v_e.id IS NOT NULL THEN json_build_object('id', v_e.id, 'ref', v_e.ref, 'date', v_e.entry_date) END,
      'reversed', EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = v_e.id),
      'settled_by', (SELECT coalesce(json_agg(json_build_object('entry_id', st.entry_id, 'ref', st.ref, 'entry_date', st.entry_date, 'date', st.on_date, 'amount', round(st.amount, 2)::text,
                                                                'letter', CASE WHEN NOT st.credit THEN inv.letter(st.n) END) ORDER BY st.on_date, st.n), '[]') FROM st),
      'total', CASE WHEN v_e.id IS NOT NULL THEN round(w.ttc - w.credited, 2)::text END, 'settled', round(w.settled, 2)::text,
      'open', CASE WHEN v_e.id IS NOT NULL THEN round(w.ttc - w.credited - w.settled, 2)::text END,
      'late', CASE WHEN w.ttc - w.credited - w.settled > 0 AND v_i.due_date < v_today THEN v_today - v_i.due_date END,
      'reminded', EXISTS (SELECT 1 FROM inv.reminder m WHERE m.party_id = v_i.party_id AND m.on_date = v_today))
      FROM w);
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION inv.invoice_form(), inv.invoice_check(jsonb, uuid), inv.invoice_open(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION inv.invoice_form(), inv.invoice_check(jsonb, uuid) TO accountant;
GRANT EXECUTE ON FUNCTION inv.invoice_open(uuid) TO accountant, finance_manager, auditor;

-- migrate:down
