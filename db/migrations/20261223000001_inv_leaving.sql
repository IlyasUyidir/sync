-- migrate:up

-- An invoice whose reversal waits can be neither paid nor credited: it was said at validation only. What a credit note leaves
-- unapplied is offered to match as a credit, not as a payment. Rules: docs/build/features/invoices.md (F4.35, F4.73 to F4.75,
-- F4.79, F4.83, F4.85).

SET LOCAL ROLE sync_inv;

-- F4.35 (an entry with a live reversal draft)
CREATE FUNCTION inv.is_leaving(entry_id bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.draft_entry d WHERE d.reverses_entry_id = is_leaving.entry_id AND d.status IN ('draft', 'submitted', 'rejected'));

-- F4.22
CREATE OR REPLACE FUNCTION inv.credit_target_problem(target uuid, kind text, self uuid) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_t inv.invoice;
  v_want text := CASE credit_target_problem.kind WHEN 'sale_credit' THEN 'sale' ELSE 'purchase' END;
BEGIN
  SELECT x.* INTO v_t FROM inv.invoice x WHERE x.id = credit_target_problem.target;
  IF v_t.id IS NULL OR v_t.kind <> v_want OR inv.invoice_entry(v_t.id) IS NULL OR inv.is_reversed(v_t.id)
     OR inv.credited(v_t.id, credit_target_problem.self, true) >= inv.invoice_ttc(v_t.id) THEN
    RETURN format('A credit note needs a posted %s of the same party, not cancelled', v_want);
  END IF;
  -- F4.35
  IF inv.is_leaving(inv.invoice_entry(v_t.id)) THEN
    RETURN 'This invoice can''t be credited: its reversal waits';
  END IF;
  RETURN NULL;
END
$$;

-- F4.25, F4.27, F4.62
CREATE OR REPLACE FUNCTION inv.payment_draft(party_id uuid, allocate jsonb, method text, reference text DEFAULT NULL,
                                  instrument_date date DEFAULT NULL, offset_doc_id uuid DEFAULT NULL,
                                  date date DEFAULT NULL, journal text DEFAULT NULL, amount numeric DEFAULT NULL,
                                  document_id uuid DEFAULT NULL)
  RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_a     jsonb;
  v_i     record;
  v_amt   numeric;
  v_total numeric := 0;
  v_side  text;
  v_plan  jsonb := '[]'::jsonb;
  v_date  date := coalesce(payment_draft.date, core.today());
  v_party core.party;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_party FROM core.party x WHERE x.id = payment_draft.party_id;
  IF v_party.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  IF jsonb_typeof(payment_draft.allocate) IS DISTINCT FROM 'array' OR jsonb_array_length(payment_draft.allocate) = 0 THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'allocate needs at least one invoice';
  END IF;
  FOR v_a IN SELECT x FROM jsonb_array_elements(payment_draft.allocate) x LOOP
    SELECT v.* INTO v_i FROM inv.v_invoice v WHERE v.id = (v_a ->> 'invoice_id')::uuid;
    IF v_i.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
    END IF;
    IF v_i.party_id <> v_party.id THEN
      PERFORM inv.raise('SYNC-INV-08', 'Lines must belong to the same party and account');
    END IF;
    IF v_i.kind NOT IN ('sale', 'purchase') OR v_side <> v_i.kind THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'A payment settles sales or purchases of one side';
    END IF;
    v_side := v_i.kind;
    -- F4.35
    IF inv.is_leaving(v_i.entry_id) THEN
      PERFORM inv.raise('SYNC-INV-20', format('%s can''t be paid: its reversal waits', coalesce(v_i.number, v_i.supplier_number)));
    END IF;
    v_amt := coalesce((v_a ->> 'amount')::numeric, v_i.open_amount);
    -- F4.32
    IF v_i.entry_id IS NULL OR v_i.open_amount <= 0 OR v_amt > v_i.open_amount THEN
      PERFORM inv.raise('SYNC-INV-09', format('Amount is more than what remains to match (%s)', core.fmt_amount(coalesce(v_i.open_amount, 0))));
    END IF;
    IF v_amt <= 0 OR v_amt <> round(v_amt, 2) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Each allocation is an amount above 0';
    END IF;
    v_total := v_total + v_amt;
    v_plan := v_plan || jsonb_build_array(jsonb_build_object('line_id', v_i.party_line_id, 'amount', v_amt));
  END LOOP;
  -- F4.28
  IF payment_draft.method = 'compensation' THEN
    PERFORM inv.raise('SYNC-INV-14', format('Method compensation doesn''t fit journal %s', coalesce(payment_draft.journal,
      (SELECT t.journal_code FROM core.template t WHERE t.code = inv.pay_template(CASE v_side WHEN 'sale' THEN 'CUST' ELSE 'SUPP' END, NULL, 'compensation')
        ORDER BY t.version DESC LIMIT 1))));
  END IF;
  IF payment_draft.journal IS NOT NULL
     AND EXISTS (SELECT 1 FROM core.journal j WHERE j.code = payment_draft.journal AND j.kind NOT IN ('bank', 'cash')) THEN
    PERFORM inv.raise('SYNC-INV-14', format('Method %s doesn''t fit journal %s', coalesce(payment_draft.method, '—'), payment_draft.journal));
  END IF;
  -- F4.25
  IF payment_draft.amount IS NOT NULL AND payment_draft.amount < v_total THEN
    PERFORM inv.raise('SYNC-INV-19', format('Allocations exceed the payment amount (%s)', core.fmt_amount(v_total)));
  END IF;
  RETURN inv.payment_like(
    inv.pay_template(CASE v_side WHEN 'sale' THEN 'CUST' ELSE 'SUPP' END, payment_draft.journal, payment_draft.method),
    jsonb_strip_nulls(jsonb_build_object('date', v_date, 'journal', payment_draft.journal, 'party_id', v_party.id,
      'amount', coalesce(payment_draft.amount, v_total), 'label', 'Payment ' || v_party.name, 'document_id', payment_draft.document_id,
      'piece_ref', coalesce(nullif(btrim(payment_draft.reference), ''), 'PAY-' || to_char(v_date, 'YYYYMMDD')))),
    jsonb_build_object('payment', jsonb_strip_nulls(jsonb_build_object('method', payment_draft.method,
                         'reference', nullif(btrim(payment_draft.reference), ''),
                         'instrument_date', payment_draft.instrument_date, 'offset_doc_id', payment_draft.offset_doc_id)),
                       'allocate', v_plan));
END
$$;

-- F4.81, F4.83
CREATE OR REPLACE FUNCTION inv.payment_check(payment jsonb) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p         jsonb := payment_check.payment;
  v_i       inv.invoice;
  v_party   core.party;
  v_side    text;
  v_today   date := core.today();
  v_date    date := coalesce((p ->> 'date')::date, v_today);
  v_amount  numeric := (p ->> 'amount')::numeric;
  v_ref     text := nullif(btrim(p ->> 'reference'), '');
  v_tpl     text;
  v_ver     int;
  v_journal text;
  v_rows    jsonb;
  v_placed  numeric;
  v_open    numeric;
  v_more    bigint;
  v_acc     text;
  v_lines   json := '[]';
  v_pb      record;
  v_msg     text;
  v_say     jsonb := '[]';
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = (p ->> 'invoice_id')::uuid AND x.kind IN ('sale', 'purchase');
  IF v_i.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
  END IF;
  IF v_amount <= 0 OR v_amount <> round(v_amount, 2) THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The amount must be above 0, with at most 2 decimals';
  END IF;
  SELECT x.* INTO v_party FROM core.party x WHERE x.id = v_i.party_id;
  v_side := CASE v_i.kind WHEN 'sale' THEN 'CUST' ELSE 'SUPP' END;
  v_acc := CASE v_i.kind WHEN 'sale' THEN '3421' ELSE '4411' END;
  WITH
  typed AS (
    SELECT (l.e ->> 'invoice_id')::uuid AS id, coalesce((l.e ->> 'pay')::boolean, true) AS pay, (l.e ->> 'amount')::numeric AS amount
      FROM jsonb_array_elements(coalesce(nullif(p -> 'lines', 'null'), '[]')) l(e)),
  waits AS (SELECT w.line_id, sum(w.amount) AS amount FROM inv.waiting() w GROUP BY w.line_id),
  -- the posted invoices of the party on this side, a reversed one left out, each with its line on the party
  il AS MATERIALIZED (
    SELECT i.id, coalesce(n.ref, i.supplier_number) AS number, i.invoice_date, i.due_date, l.id AS line_id, l.debit + l.credit AS ttc
      FROM inv.invoice i JOIN core.entry e ON e.draft_id = i.draft_id
      CROSS JOIN LATERAL (SELECT x.* FROM core.entry_line x WHERE x.entry_id = e.id AND x.party_id IS NOT NULL AND x.account_no = v_acc ORDER BY x.line_no LIMIT 1) l
      LEFT JOIN inv.invoice_number n ON n.invoice_id = i.id
     WHERE i.party_id = v_i.party_id AND i.kind = v_i.kind AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)
       -- F4.35
       AND NOT inv.is_leaving(e.id)),
  act AS MATERIALIZED (
    SELECT il.line_id, sum(a.amount) AS amount
      FROM il JOIN inv.v_allocation_active a ON il.line_id = CASE v_i.kind WHEN 'sale' THEN a.debit_line_id ELSE a.credit_line_id END GROUP BY il.line_id),
  -- those still open; `free`: what no other draft pays or credits yet
  o AS (
    SELECT il.id, il.number, il.invoice_date, il.due_date, il.ttc - coalesce(act.amount, 0) AS open, coalesce(w.amount, 0) AS waits,
           greatest(il.ttc - coalesce(act.amount, 0) - coalesce(w.amount, 0), 0) AS free, il.id = v_i.id AS here,
           t.amount AS typed, coalesce(t.pay, il.id = v_i.id) AS picked, t.id IS NOT NULL AS said, t.pay IS FALSE AS off
      FROM il LEFT JOIN act ON act.line_id = il.line_id LEFT JOIN waits w ON w.line_id = il.line_id LEFT JOIN typed t ON t.id = il.id
     WHERE il.ttc - coalesce(act.amount, 0) > 0),
  -- the invoice it was opened on first, then those picked, then the oldest due
  q AS (
    SELECT o.*, sum(CASE WHEN o.off OR o.typed IS NOT NULL THEN 0 ELSE o.free END)
                  OVER (ORDER BY o.here DESC, o.picked DESC, o.due_date, o.invoice_date, o.id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS before,
           sum(CASE WHEN o.off THEN 0 ELSE coalesce(o.typed, 0) END) OVER () AS by_hand
      FROM o),
  f AS (
    SELECT q.*, CASE WHEN q.off THEN 0 WHEN q.typed IS NOT NULL THEN q.typed
                     -- no amount yet: what is picked, in full; else the money goes down the list
                     WHEN v_amount IS NULL THEN CASE WHEN q.picked THEN q.free ELSE 0 END
                     ELSE least(q.free, greatest(v_amount - q.by_hand - coalesce(q.before, 0), 0)) END AS pays
      FROM q),
  -- those it pays, those typed on, and the oldest due up to 50; the others are counted
  g AS (SELECT f.*, f.here OR f.said OR f.pays > 0 OR row_number() OVER (ORDER BY f.due_date, f.invoice_date, f.number, f.id) <= 50 AS shown FROM f)
  SELECT coalesce(sum(g.pays), 0), coalesce(sum(g.open), 0), count(*) FILTER (WHERE NOT g.shown),
         coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'number', g.number, 'date', g.invoice_date, 'due', g.due_date,
                                               'late', CASE WHEN g.due_date < v_today THEN v_today - g.due_date END, 'open', round(g.open, 2)::text,
                                               'waits', round(g.waits, 2)::text, 'pays', round(g.pays, 2)::text, 'left', round(g.open - g.pays, 2)::text)
                            ORDER BY g.due_date, g.invoice_date, g.number, g.id) FILTER (WHERE g.shown), '[]')
    INTO v_placed, v_open, v_more, v_rows FROM g;
  v_amount := coalesce(v_amount, v_placed);
  -- F4.32
  SELECT coalesce(jsonb_agg(jsonb_build_object('severity', 'block', 'code', 'SYNC-INV-09',
                    'message', format('%s: amount is more than what remains to match (%s)', r.e ->> 'number', core.fmt_amount((r.e ->> 'open')::numeric))) ORDER BY r.n), '[]')
    INTO v_say FROM jsonb_array_elements(v_rows) WITH ORDINALITY r(e, n) WHERE (r.e ->> 'left')::numeric < 0;
  -- F4.35
  IF inv.is_leaving(inv.invoice_entry(v_i.id)) THEN
    v_say := v_say || jsonb_build_object('severity', 'block', 'code', 'SYNC-INV-20', 'message',
      format('%s can''t be paid: its reversal waits', coalesce((SELECT n.ref FROM inv.invoice_number n WHERE n.invoice_id = v_i.id), v_i.supplier_number)));
  END IF;
  -- F4.25
  IF v_amount < v_placed THEN
    v_say := v_say || jsonb_build_object('severity', 'block', 'code', 'SYNC-INV-19', 'message', format('Allocations exceed the payment amount (%s)', core.fmt_amount(v_placed)));
  END IF;
  v_tpl := inv.pay_template(v_side, p ->> 'journal', p ->> 'method');
  SELECT t.version, coalesce(p ->> 'journal', t.journal_code) INTO v_ver, v_journal FROM core.template t WHERE t.code = v_tpl AND t.active;
  -- F4.27, F4.28
  SELECT x.* INTO v_pb FROM inv.proof_problem(p ->> 'method', v_ref, NULL, v_journal) x;
  IF v_pb.code IS NOT NULL THEN
    v_say := v_say || jsonb_build_object('severity', 'block', 'code', v_pb.code, 'message', v_pb.message);
  END IF;
  SELECT x.* INTO v_pb FROM inv.date_problem(v_date) x;
  IF v_pb.code IS NOT NULL THEN
    v_say := v_say || jsonb_build_object('severity', 'block', 'code', v_pb.code, 'message', v_pb.message);
  END IF;
  -- C7.14 (the same transfer or cheque recorded twice)
  SELECT e.ref INTO v_msg FROM core.entry e JOIN core.entry_line l ON l.entry_id = e.id
   WHERE l.party_id = v_i.party_id AND lower(btrim(e.piece_ref)) = lower(v_ref) ORDER BY e.id LIMIT 1;
  IF v_msg IS NOT NULL THEN
    v_say := v_say || jsonb_build_object('severity', 'warn', 'code', NULL, 'message', format('Possible duplicate: %s for this party is already in %s', v_ref, v_msg));
  END IF;
  IF v_amount > 0 THEN
    -- F4.39
    IF v_side = 'SUPP' AND v_tpl LIKE '%_CASH' THEN
      v_msg := inv.cash_limit_problem(v_i.party_id, v_date, v_amount);
      IF v_msg IS NOT NULL THEN
        v_say := v_say || jsonb_build_object('severity', 'warn', 'code', NULL, 'message', regexp_replace(v_msg, '^inv_cash_limit: c', 'C'));
      END IF;
    END IF;
    SELECT json_agg(json_build_object('account_no', e.account_no, 'account', a.label, 'tax_code', e.tax_code, 'debit', round(e.debit, 2)::text, 'credit', round(e.credit, 2)::text)
                    ORDER BY e.line_no) INTO v_lines
      FROM core.engine_lines(v_tpl, v_ver, jsonb_build_object('date', v_date, 'journal', v_journal, 'party_id', v_i.party_id, 'amount', v_amount, 'label', 'Payment ' || v_party.name)) e
      JOIN core.account a ON a.number = e.account_no;
  END IF;
  RETURN json_build_object(
    'date', v_date, 'journal', v_journal, 'amount', round(v_amount, 2)::text, 'placed', round(v_placed, 2)::text,
    -- F4.40
    'over', round(greatest(v_amount - v_placed, 0), 2)::text,
    'open', round(v_open, 2)::text, 'left', round(v_open - v_placed, 2)::text, 'more', v_more,
    'invoices', v_rows, 'lines', v_lines, 'problems', v_say);
END
$$;

-- F4.79, F4.86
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

-- F4.73, F4.75, F4.76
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
                 -- F4.74 (what a credit note left; no letter is shown for it)
                 'credit', EXISTS (SELECT 1 FROM cn WHERE cn.line_id = w.by_line),
                 'letter', inv.letter(coalesce((SELECT lt.n FROM lt WHERE lt.by_line = w.by_line),
                                               (SELECT count(*) + 1 FROM lt WHERE lt.party_id = w.party_id))))
          FROM wait w JOIN core.party p ON p.id = w.party_id)));
END
$$;

RESET ROLE;

-- R.29
REVOKE EXECUTE ON FUNCTION inv.is_leaving(bigint) FROM PUBLIC;

-- migrate:down
