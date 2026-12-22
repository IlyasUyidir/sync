-- migrate:up

-- Record payment and Credit note: what each books and leaves, told while it is typed, and what is on its way to an invoice, so it
-- is not recorded twice. Rules: docs/build/features/invoices.md (F4.62, F4.79, F4.81 to F4.86).

SET LOCAL ROLE sync_inv;

-- F4.86 (the live drafts that will settle a line once validated: a payment's plan, F4.25, and the credit notes)
CREATE FUNCTION inv.waiting() RETURNS TABLE (line_id bigint, kind text, draft_id uuid, credit_id uuid, amount numeric)
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
BEGIN ATOMIC
  SELECT (a.e ->> 'line_id')::bigint, 'payment', d.id, NULL::uuid, (a.e ->> 'amount')::numeric
    FROM core.draft_entry d CROSS JOIN LATERAL jsonb_array_elements(d.meta #> '{inv,allocate}') a(e)
   WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.meta #> '{inv,payment}' IS NOT NULL
  UNION ALL
  SELECT inv.party_line(c.credits_invoice_id), 'credit', d.id, c.id, inv.invoice_ttc(c.id)
    FROM core.draft_entry d JOIN inv.invoice c ON c.draft_id = d.id
   WHERE d.status IN ('draft', 'submitted', 'rejected') AND c.credits_invoice_id IS NOT NULL;
END;

-- C8.12 (what would stop an entry dated on this day, said before its draft is made)
CREATE FUNCTION inv.date_problem(on_date date, OUT code text, OUT message text)
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_p text;
  v_y text;
BEGIN
  SELECT p.status, y.status INTO v_p, v_y FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id
   WHERE date_problem.on_date BETWEEN p.starts_on AND p.ends_on;
  IF date_problem.on_date > core.today() THEN
    code := 'SYNC-ECR-08'; message := 'Date is after today';
  ELSIF v_y IS DISTINCT FROM 'open' THEN
    code := 'SYNC-ECR-07'; message := 'No open fiscal year for this date';
  ELSIF v_p <> 'open' THEN
    code := 'SYNC-ECR-06'; message := 'This month is closed; date it in an open one';
  END IF;
END
$$;

-- F4.39 (cash to a supplier on a day, with what it already had that day and that month; null within the limits)
CREATE FUNCTION inv.cash_limit_problem(party_id uuid, on_date date, amount numeric) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_day   numeric;
  v_month numeric;
  v_lim   record;
BEGIN
  IF to_regclass('tva.cash_limit') IS NULL THEN
    RETURN NULL;
  END IF;
  EXECUTE 'SELECT x.per_day, x.per_month FROM tva.cash_limit x WHERE x.valid_from <= $1 ORDER BY x.valid_from DESC LIMIT 1'
    INTO v_lim USING cash_limit_problem.on_date;
  -- F4.29 (every entry of a cash journal paying this supplier, with or without its inv.payment row)
  SELECT coalesce(sum(x.paid) FILTER (WHERE x.entry_date = cash_limit_problem.on_date), 0) + cash_limit_problem.amount,
         coalesce(sum(x.paid), 0) + cash_limit_problem.amount
    INTO v_day, v_month
    FROM (SELECT e.entry_date,
                 (SELECT CASE WHEN bool_or(left(l.account_no, 4) IN ('4411', '4481'))
                              THEN coalesce(sum(l.debit) FILTER (WHERE left(l.account_no, 4) IN ('4411', '4481') AND l.party_id = cash_limit_problem.party_id), 0)
                              ELSE coalesce(sum(l.credit) FILTER (WHERE l.account_no LIKE j.account_no || '%' AND l.party_id = cash_limit_problem.party_id), 0) END
                    FROM core.entry_line l WHERE l.entry_id = e.id) AS paid
            FROM core.entry e JOIN core.journal j ON j.code = e.journal_code AND j.kind = 'cash'
           WHERE date_trunc('month', e.entry_date) = date_trunc('month', cash_limit_problem.on_date)
             AND e.reverses_entry_id IS NULL AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)) x;
  IF v_day > v_lim.per_day OR v_month > v_lim.per_month THEN
    RETURN format('inv_cash_limit: cash to %s reaches %s this day and %s this month, above the limits %s and %s; TVA above the limit will not be deductible',
                  (SELECT p.name FROM core.party p WHERE p.id = cash_limit_problem.party_id), core.fmt_amount(v_day), core.fmt_amount(v_month),
                  core.fmt_amount(v_lim.per_day), core.fmt_amount(v_lim.per_month));
  END IF;
  RETURN NULL;
END
$$;

-- F4.39, F4.54
CREATE OR REPLACE FUNCTION inv.check_cash_limit(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d     core.draft_entry;
  v_j     core.journal;
  v_party core.party;
  v_amt   numeric;
BEGIN
  PERFORM core.me();
  IF check_cash_limit.mode <> 'submit' OR to_regclass('tva.cash_limit') IS NULL THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_cash_limit.draft_id;
  SELECT x.* INTO v_j FROM core.journal x WHERE x.code = v_d.journal_code;
  IF v_j.kind IS DISTINCT FROM 'cash' THEN
    RETURN;
  END IF;
  -- as F6.17: the suppliers of its 4411 or 4481 lines, else of its cash lines (or a sub-account); the cash it pays each
  FOR v_party IN SELECT p.* FROM core.party p
                  WHERE p.id IN (SELECT l.party_id FROM core.draft_line l
                                  WHERE l.draft_id = v_d.id AND l.party_id IS NOT NULL
                                    AND (left(l.account_no, 4) IN ('4411', '4481') OR (l.account_no LIKE v_j.account_no || '%' AND l.credit > 0)))
                  ORDER BY p.name, p.id LOOP
    SELECT CASE WHEN bool_or(left(l.account_no, 4) IN ('4411', '4481'))
                THEN coalesce(sum(l.debit) FILTER (WHERE left(l.account_no, 4) IN ('4411', '4481') AND l.party_id = v_party.id), 0)
                ELSE coalesce(sum(l.credit) FILTER (WHERE l.account_no LIKE v_j.account_no || '%' AND l.party_id = v_party.id), 0) END
      INTO v_amt FROM core.draft_line l WHERE l.draft_id = v_d.id;
    CONTINUE WHEN v_amt = 0;
    message := inv.cash_limit_problem(v_party.id, v_d.entry_date, v_amt);
    IF message IS NOT NULL THEN
      severity := 'warn';
      RETURN NEXT;
    END IF;
  END LOOP;
END
$$;

-- F4.25, F4.27, F4.62 (with the paper it was booked from)
DROP FUNCTION inv.payment_draft(uuid, jsonb, text, text, date, uuid, date, text, numeric);
CREATE FUNCTION inv.payment_draft(party_id uuid, allocate jsonb, method text, reference text DEFAULT NULL,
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

-- F4.82
CREATE FUNCTION inv.payment_form(invoice_id uuid) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_i   inv.invoice;
  v_acc text;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = payment_form.invoice_id AND x.kind IN ('sale', 'purchase');
  IF v_i.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such invoice';
  END IF;
  v_acc := CASE v_i.kind WHEN 'sale' THEN '3421' ELSE '4411' END;
  RETURN json_build_object(
    'today', core.today(),
    -- F4.28
    'journals', (SELECT coalesce(json_agg(json_build_object('code', j.code, 'kind', j.kind, 'account_no', j.account_no, 'account', a.label) ORDER BY j.kind, j.code), '[]')
                   FROM core.journal j JOIN core.account a ON a.number = j.account_no WHERE j.active AND j.kind IN ('bank', 'cash')),
    -- F4.74 (the letter it will have)
    'letter', inv.letter((SELECT count(DISTINCT x.id) + 1
                            FROM inv.allocation m JOIN core.entry_line x ON x.id = CASE v_i.kind WHEN 'sale' THEN m.credit_line_id ELSE m.debit_line_id END
                           WHERE m.kind = 'match' AND x.account_no = v_acc AND x.party_id = v_i.party_id)));
END
$$;

-- F4.81, F4.83 (what inv.payment_draft would write of what is typed; nothing is)
CREATE FUNCTION inv.payment_check(payment jsonb) RETURNS json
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
     WHERE i.party_id = v_i.party_id AND i.kind = v_i.kind AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)),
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

-- F4.22 (what the other credit notes leave of a line of an invoice, before TVA)
CREATE FUNCTION inv.credit_line_left(credits uuid, line_no smallint, self uuid, posted_only boolean) RETURNS numeric
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT x.ht FROM inv.invoice_item x WHERE x.invoice_id = credit_line_left.credits AND x.line_no = credit_line_left.line_no) - coalesce(
    (SELECT sum(it.ht) FROM inv.invoice n JOIN core.draft_entry d ON d.id = n.draft_id
       JOIN inv.invoice_item it ON it.invoice_id = n.id AND it.credits_line_no = credit_line_left.line_no
      WHERE n.credits_invoice_id = credit_line_left.credits AND n.id IS DISTINCT FROM credit_line_left.self
        AND CASE WHEN inv.invoice_entry(n.id) IS NOT NULL THEN NOT inv.is_reversed(n.id)
                 ELSE d.status = 'submitted' AND NOT credit_line_left.posted_only END), 0);

CREATE OR REPLACE FUNCTION inv.credit_line_problem(credits uuid, items jsonb, self uuid, posted_only boolean) RETURNS text
  LANGUAGE plpgsql STABLE
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_it   jsonb;
  v_seen smallint[] := '{}';
  v_src  inv.invoice_item;
  v_left numeric;
BEGIN
  FOR v_it IN SELECT x FROM jsonb_array_elements(credit_line_problem.items) x ORDER BY (x ->> 'line_no')::int LOOP
    IF (v_it ->> 'credits_line_no')::smallint = ANY (v_seen) THEN
      RETURN format('Item %s: line %s is credited once per credit note', v_it ->> 'line_no', v_it ->> 'credits_line_no');
    END IF;
    v_seen := v_seen || (v_it ->> 'credits_line_no')::smallint;
    SELECT x.* INTO v_src FROM inv.invoice_item x
     WHERE x.invoice_id = credit_line_problem.credits AND x.line_no = (v_it ->> 'credits_line_no')::smallint;
    v_left := inv.credit_line_left(credit_line_problem.credits, v_src.line_no, credit_line_problem.self, credit_line_problem.posted_only);
    IF (v_it ->> 'ht')::numeric > v_left THEN
      RETURN format('Item %s: line %s has %s left to credit', v_it ->> 'line_no', v_src.line_no, core.fmt_amount(greatest(v_left, 0)));
    END IF;
  END LOOP;
  RETURN NULL;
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
      'reversed', EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = v_e.id),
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
      'creditable', v_e.id IS NOT NULL AND NOT inv.is_reversed(v_i.id) AND inv.credit_remaining(v_i.id, NULL) > 0)
      FROM w);
END
$$;

-- F4.85 (null when `id` is no credit note)
CREATE FUNCTION inv.credit_form(invoice_id uuid DEFAULT NULL, id uuid DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me uuid;
  v_n  inv.invoice;
  v_d  core.draft_entry;
  v_t  uuid := credit_form.invoice_id;
BEGIN
  v_me := core.me_as('accountant');
  IF credit_form.id IS NOT NULL THEN
    SELECT x.* INTO v_n FROM inv.invoice x WHERE x.id = credit_form.id AND x.credits_invoice_id IS NOT NULL;
    IF v_n.id IS NULL THEN
      RETURN NULL;
    END IF;
    v_t := v_n.credits_invoice_id;
    SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = v_n.draft_id;
  END IF;
  RETURN json_build_object(
    'today', core.today(), 'invoice', inv.invoice_open(v_t),
    'lines', (
      -- what is left of each line, as a quantity at its price where that gives it to the cent, else as a price of the whole line
      SELECT json_agg(json_build_object('line_no', x.line_no, 'left', round(x.rest, 2)::text,
                                        'quantity', CASE WHEN x.rest <= 0 THEN NULL WHEN x.exact THEN trim_scale(x.q)::text ELSE trim_scale(x.quantity)::text END,
                                        'price', CASE WHEN x.rest <= 0 THEN NULL WHEN x.exact THEN round(x.unit_price, 2)::text ELSE trunc(x.rest / (x.quantity * x.keep), 2)::text END)
                      ORDER BY x.line_no)
        FROM (SELECT y.*, round(y.q * y.unit_price * y.keep, 2) = y.rest AND y.q > 0 AS exact
                FROM (SELECT t.line_no, t.quantity, t.unit_price, r.rest, 1 - t.discount_pct / 100 AS keep,
                             least(t.quantity, round(r.rest / nullif(t.unit_price * (1 - t.discount_pct / 100), 0), 3)) AS q
                        FROM inv.invoice_item t CROSS JOIN LATERAL (SELECT inv.credit_line_left(v_t, t.line_no, v_n.id, false) AS rest) r
                       WHERE t.invoice_id = v_t) y) x),
    'note', CASE WHEN v_n.id IS NOT NULL THEN json_build_object(
      'id', v_n.id, 'date', v_n.invoice_date, 'notes', v_n.notes, 'supplier_number', v_n.supplier_number, 'piece_ref', v_d.piece_ref,
      'document_id', v_d.document_id,
      'items', (SELECT json_agg(json_build_object('line_no', i.credits_line_no, 'quantity', trim_scale(i.quantity)::text, 'unit_price', round(i.unit_price, 2)::text) ORDER BY i.line_no)
                  FROM inv.invoice_item i WHERE i.invoice_id = v_n.id),
      'draft', json_build_object('id', v_d.id, 'version', v_d.version, 'status', v_d.status, 'mine', v_d.created_by = v_me,
                                 'reason', CASE WHEN v_d.status = 'rejected' THEN v_d.reject_reason END,
                                 'by', (SELECT u.full_name FROM core.user_directory u WHERE v_d.status = 'rejected' AND u.id = v_d.rejected_by))) END);
END
$$;

-- F4.84, F4.85 (what inv.credit_note_create or inv.invoice_update would write; nothing is)
CREATE FUNCTION inv.credit_check(invoice_id uuid, note jsonb, id uuid DEFAULT NULL) RETURNS json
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
      'taxes', (SELECT coalesce(json_agg(json_build_object('code', x.tax_code, 'label', c.label, 'amount', round(x.amount, 2)::text) ORDER BY x.tax_code), '[]')
                  FROM (SELECT l.tax_code, sum(l.debit + l.credit) AS amount FROM l WHERE left(l.account_no, 4) IN ('4455', '3455') GROUP BY l.tax_code) x
                  JOIN core.tva_code c ON c.code = x.tax_code),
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

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION inv.waiting(), inv.date_problem(date), inv.cash_limit_problem(uuid, date, numeric), inv.credit_line_left(uuid, smallint, uuid, boolean),
  inv.payment_draft(uuid, jsonb, text, text, date, uuid, date, text, numeric, uuid), inv.payment_form(uuid), inv.payment_check(jsonb),
  inv.credit_form(uuid, uuid), inv.credit_check(uuid, jsonb, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION inv.payment_draft(uuid, jsonb, text, text, date, uuid, date, text, numeric, uuid), inv.payment_form(uuid), inv.payment_check(jsonb),
  inv.credit_form(uuid, uuid), inv.credit_check(uuid, jsonb, uuid) TO accountant;

-- migrate:down
