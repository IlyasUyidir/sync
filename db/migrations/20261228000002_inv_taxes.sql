-- migrate:up

-- The tax of a purchase, to the cent and in full: its first credit note takes the tax its supplier printed, and what is not
-- deducted shows between its two sums.

SET LOCAL ROLE sync_inv;

-- F4.90 (the taxes of a credit note of `credits` that the rate alone would not give, by code; `n`: its content)
CREATE OR REPLACE FUNCTION inv.credit_taxes(credits uuid, kind text, n jsonb, self uuid) RETURNS jsonb
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
BEGIN ATOMIC
  WITH
  -- the credit notes that count, as inv.credit_line_left counts them
  other AS (
    SELECT x.tva_code, sum(x.ht) AS ht, sum(x.tax) AS tax
      FROM inv.invoice c JOIN core.draft_entry d ON d.id = c.draft_id CROSS JOIN LATERAL inv.code_sums(c.id) x
     WHERE c.credits_invoice_id = credit_taxes.credits AND c.id IS DISTINCT FROM credit_taxes.self
       AND CASE WHEN inv.invoice_entry(c.id) IS NOT NULL THEN NOT inv.is_reversed(c.id) ELSE d.status = 'submitted' END
     GROUP BY x.tva_code),
  item AS (
    SELECT i ->> 'tva_code' AS tva_code, sum((i ->> 'ht')::numeric) AS ht, count(*) AS lines
      FROM jsonb_array_elements(credit_taxes.n -> 'items') i WHERE (i ->> 'ht')::numeric > 0 GROUP BY 1),
  -- the tax the engine alone gives
  plain AS (
    SELECT e.tax_code AS tva_code, abs(sum(e.debit - e.credit)) AS gross
      FROM core.engine_lines(inv.template_of(credit_taxes.kind), (SELECT t.version FROM core.template t WHERE t.code = inv.template_of(credit_taxes.kind) AND t.active),
                             inv.params_of(credit_taxes.kind, credit_taxes.n, credit_taxes.credits)) e
     WHERE e.tax_code IS NOT NULL GROUP BY e.tax_code)
  SELECT coalesce(jsonb_object_agg(x.tva_code, x.tax), '{}')
    FROM (SELECT i.tva_code, i.lines, p.gross - i.ht AS plain,
                 CASE WHEN coalesce(o.ht, 0) + i.ht >= w.ht THEN w.tax ELSE round(w.tax * (coalesce(o.ht, 0) + i.ht) / w.ht, 2) END - coalesce(o.tax, 0) AS tax
            FROM item i LEFT JOIN other o ON o.tva_code = i.tva_code JOIN inv.code_sums(credit_taxes.credits) w ON w.tva_code = i.tva_code
            JOIN plain p ON p.tva_code = i.tva_code
           WHERE w.tax > 0) x
   -- C6.38 (the engine takes a cent a line)
   WHERE x.tax >= 0 AND x.tax <> x.plain AND abs(x.tax - x.plain) <= 0.01 * x.lines;
END;

-- F4.79
CREATE OR REPLACE FUNCTION inv.invoice_open(id uuid) RETURNS json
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
      -- F4.15 (a TVA not deducted is in the lines of its base: said apart, so the sums add up)
      'taxes', (SELECT coalesce(json_agg(json_build_object('code', c.code, 'label', c.label || CASE WHEN y.lost THEN ', not deducted' ELSE '' END, 'amount', round(y.amount, 2)::text) ORDER BY c.code, y.lost), '[]')
                  FROM (SELECT z.tax_code, sum(ln.debit + ln.credit) FILTER (WHERE left(ln.account_no, 4) IN ('4455', '3455')) AS tax, sum(ln.debit + ln.credit) - max(z.ht) AS whole
                          FROM (SELECT t.tva_code AS tax_code, sum(t.ht) AS ht FROM inv.invoice_item t WHERE t.invoice_id = v_i.id GROUP BY t.tva_code) z JOIN ln ON ln.tax_code = z.tax_code GROUP BY z.tax_code) x
                  CROSS JOIN LATERAL (VALUES (false, x.tax), (true, x.whole - coalesce(x.tax, 0))) y(lost, amount)
                  JOIN core.tva_code c ON c.code = x.tax_code
                 WHERE y.amount IS NOT NULL AND (y.amount <> 0 OR NOT y.lost)),
      'ttc', (SELECT round(coalesce(sum(ln.debit + ln.credit), 0), 2)::text FROM ln WHERE ln.account_no = v_acc),
      'lines', (SELECT json_agg(json_build_object('account_no', ln.account_no, 'account', a.label, 'tax_code', ln.tax_code, 'debit', round(ln.debit, 2)::text,
                                                  'credit', round(ln.credit, 2)::text) ORDER BY ln.line_no) FROM ln JOIN core.account a ON a.number = ln.account_no),
      'document_id', v_d.document_id,
      'draft', json_build_object('id', v_d.id, 'version', v_d.version, 'status', v_d.status, 'mine', v_d.created_by = v_me,
                                 'maker', (SELECT u.full_name FROM core.user_directory u WHERE u.id = v_d.created_by),
                                 'reason', CASE WHEN v_d.status = 'rejected' THEN v_d.reject_reason END,
                                 'by', (SELECT u.full_name FROM core.user_directory u WHERE v_d.status = 'rejected' AND u.id = v_d.rejected_by)),
      'entry', CASE WHEN v_e.id IS NOT NULL THEN json_build_object('id', v_e.id, 'ref', v_e.ref, 'date', v_e.entry_date) END,
      'reversed', EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = v_e.id), 'leaving', inv.is_leaving(v_e.id),
      'settled_by', (SELECT coalesce(json_agg(json_build_object('entry_id', st.entry_id, 'ref', st.ref, 'entry_date', st.entry_date, 'date', st.on_date, 'amount', round(st.amount, 2)::text,
                                                                'letter', CASE WHEN NOT st.credit THEN inv.letter(st.n) END) ORDER BY st.on_date, st.n), '[]') FROM st),
      'total', CASE WHEN v_e.id IS NOT NULL THEN round(w.ttc - w.credited, 2)::text END, 'settled', round(w.settled, 2)::text,
      'open', CASE WHEN v_e.id IS NOT NULL THEN round(w.ttc - w.credited - w.settled, 2)::text END,
      'late', CASE WHEN w.ttc - w.credited - w.settled > 0 AND v_i.due_date < v_today THEN v_today - v_i.due_date END,
      'reminded', EXISTS (SELECT 1 FROM inv.reminder m WHERE m.party_id = v_i.party_id AND m.on_date = v_today),
      -- F4.86 (what is on its way to it, in none of its sums)
      'waiting', (SELECT coalesce(json_agg(json_build_object('kind', x.kind, 'draft_id', x.draft_id, 'credit_id', x.credit_id, 'piece_ref', d.piece_ref, 'date', d.entry_date,
                                                             'amount', round(x.amount, 2)::text, 'status', d.status, 'mine', d.created_by = v_me) ORDER BY d.entry_date, d.created_at, d.id), '[]')
                    FROM inv.waiting() x JOIN core.draft_entry d ON d.id = x.draft_id WHERE x.line_id = v_l.id),
      -- F4.22
      'creditable', v_e.id IS NOT NULL AND NOT inv.is_reversed(v_i.id) AND NOT inv.is_leaving(v_e.id) AND inv.credit_remaining(v_i.id, NULL) > 0)
      FROM w);
END
$$;

-- F4.84, F4.85 (what inv.credit_note_create or inv.invoice_update would write; nothing is)
CREATE OR REPLACE FUNCTION inv.credit_check(invoice_id uuid, note jsonb, id uuid DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_t    inv.invoice;
  v_k    text;
  v_n    jsonb;
  v_ver  int;
  v_acc  text;
  v_msg  text;
  v_pb   record;
  v_rem  numeric;
  v_open numeric;
  v_last date;
  v_say  jsonb := '[]';
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_t FROM inv.invoice x WHERE x.id = credit_check.invoice_id AND x.kind IN ('sale', 'purchase');
  IF v_t.id IS NULL OR (credit_check.id IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM inv.invoice x WHERE x.id = credit_check.id AND x.credits_invoice_id = v_t.id)) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
  END IF;
  v_k := v_t.kind || '_credit';
  v_acc := CASE v_t.kind WHEN 'sale' THEN '3421' ELSE '4411' END;
  v_msg := inv.credit_target_problem(v_t.id, v_k, credit_check.id);
  IF v_msg IS NOT NULL THEN
    PERFORM inv.raise('SYNC-INV-15', v_msg);
  END IF;
  -- a supplier's number not typed yet stops its making, not its sums (F4.5)
  v_n := inv.invoice_content(v_k, coalesce(credit_check.note, '{}'::jsonb) - 'party_id'
           || CASE WHEN v_t.kind = 'purchase' AND nullif(btrim(credit_check.note ->> 'supplier_number'), '') IS NULL THEN '{"supplier_number": "—"}'::jsonb ELSE '{}' END,
           v_t.id, credit_check.id);
  SELECT coalesce((SELECT d.template_version FROM inv.invoice i JOIN core.draft_entry d ON d.id = i.draft_id WHERE i.id = credit_check.id),
                  (SELECT t.version FROM core.template t WHERE t.code = inv.template_of(v_k) AND t.active)) INTO v_ver;
  SELECT v.open_amount INTO v_open FROM inv.v_invoice v WHERE v.id = v_t.id;
  -- F4.22
  v_msg := inv.credit_line_problem(v_t.id, v_n -> 'items', credit_check.id, false);
  IF v_msg IS NOT NULL THEN
    v_say := v_say || jsonb_build_object('severity', 'block', 'code', 'SYNC-INV-17', 'message', v_msg);
  END IF;
  SELECT x.* INTO v_pb FROM inv.date_problem((v_n ->> 'posting_date')::date) x;
  IF v_pb.code IS NOT NULL THEN
    v_say := v_say || jsonb_build_object('severity', 'block', 'code', v_pb.code, 'message', v_pb.message);
  END IF;
  -- F4.20
  IF v_t.kind = 'sale' THEN
    SELECT o.invoice_date INTO v_last
      FROM inv.invoice_number n JOIN inv.invoice o ON o.id = n.invoice_id
     WHERE n.series = 'AV' AND n.fiscal_year_id = (SELECT p.fiscal_year_id FROM core.period p WHERE (v_n ->> 'posting_date')::date BETWEEN p.starts_on AND p.ends_on)
     ORDER BY n.number DESC LIMIT 1;
    IF v_last > (v_n ->> 'invoice_date')::date THEN
      v_say := v_say || jsonb_build_object('severity', 'warn', 'code', NULL, 'message', format('Dated before the last numbered credit note (%s)', core.fmt_date(v_last)));
    END IF;
  END IF;
  v_rem := inv.credit_remaining(v_t.id, credit_check.id);
  RETURN (
    WITH l AS MATERIALIZED (
      SELECT e.line_no, e.account_no, a.label AS account, e.tax_code, e.debit, e.credit
        FROM core.engine_lines(inv.template_of(v_k), v_ver, inv.params_of(v_k, v_n, v_t.id)) e JOIN core.account a ON a.number = e.account_no),
    w AS (SELECT coalesce(sum(l.debit + l.credit), 0) AS ttc FROM l WHERE l.account_no = v_acc)
    SELECT json_build_object(
      'date', v_n ->> 'invoice_date', 'posting_date', v_n ->> 'posting_date',
      'items', (SELECT json_agg(json_build_object('line_no', i.e -> 'credits_line_no', 'ht', round((i.e ->> 'ht')::numeric, 2)::text) ORDER BY i.o)
                  FROM jsonb_array_elements(v_n -> 'items') WITH ORDINALITY i(e, o)),
      'ht', (SELECT round(sum((i.e ->> 'ht')::numeric), 2)::text FROM jsonb_array_elements(v_n -> 'items') i(e)),
      -- F4.15 (a TVA not deducted is in the lines of its base: said apart, so the sums add up)
      'taxes', (SELECT coalesce(json_agg(json_build_object('code', c.code, 'label', c.label || CASE WHEN y.lost THEN ', not deducted' ELSE '' END, 'amount', round(y.amount, 2)::text) ORDER BY c.code, y.lost), '[]')
                  FROM (SELECT z.tax_code, sum(l.debit + l.credit) FILTER (WHERE left(l.account_no, 4) IN ('4455', '3455')) AS tax, sum(l.debit + l.credit) - max(z.ht) AS whole
                          FROM (SELECT i.e ->> 'tva_code' AS tax_code, sum((i.e ->> 'ht')::numeric) AS ht FROM jsonb_array_elements(v_n -> 'items') i(e) GROUP BY 1) z JOIN l ON l.tax_code = z.tax_code GROUP BY z.tax_code) x
                  CROSS JOIN LATERAL (VALUES (false, x.tax), (true, x.whole - coalesce(x.tax, 0))) y(lost, amount)
                  JOIN core.tva_code c ON c.code = x.tax_code
                 WHERE y.amount IS NOT NULL AND (y.amount <> 0 OR NOT y.lost)),
      'ttc', round(w.ttc, 2)::text,
      'lines', (SELECT json_agg(json_build_object('account_no', l.account_no, 'account', l.account, 'tax_code', l.tax_code,
                                                  'debit', round(l.debit, 2)::text, 'credit', round(l.credit, 2)::text) ORDER BY l.line_no) FROM l),
      -- F4.66
      'open', round(v_open, 2)::text, 'left', round(greatest(v_open - w.ttc, 0), 2)::text, 'over', round(greatest(w.ttc - v_open, 0), 2)::text,
      'problems', v_say || CASE WHEN w.ttc > v_rem AND v_msg IS NULL THEN jsonb_build_array(jsonb_build_object('severity', 'block', 'code', 'SYNC-INV-03',
                                  'message', format('Credit note exceeds what remains to credit (%s)', core.fmt_amount(greatest(v_rem, 0))))) ELSE '[]' END)
      FROM w);
END
$$;

RESET ROLE;

-- migrate:down
