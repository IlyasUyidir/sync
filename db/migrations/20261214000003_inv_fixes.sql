-- migrate:up

-- Invoices where they meet the bank and the cash: reversal and matching under one party lock, compensation that
-- moves no money, every advance keeps its TVA code, the cash limit per supplier, the journal of a payment.
-- Rules: docs/build/features/invoices.md.

SET LOCAL ROLE sync_inv;

-- F4.28 (a line on a bank or cash journal's account, or on a sub-account of it, moves money)
CREATE FUNCTION inv.moves_money(entry_id bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.entry_line l JOIN core.journal j ON j.kind IN ('bank', 'cash') AND l.account_no LIKE j.account_no || '%'
                  WHERE l.entry_id = moves_money.entry_id);

-- F4.50, F4.51, F4.32, F4.35, F4.36 (the party lock comes before the reversal checks: a reversal request under way is
-- waited for, then seen)
CREATE OR REPLACE FUNCTION inv.t_allocation_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
DECLARE
  d   core.entry_line;
  c   core.entry_line;
  ed  core.entry;
  ec  core.entry;
  m   inv.allocation;
  rem numeric;
BEGIN
  -- a match or unmatch waits for a return being stored, once the tva plugin exists (F6.39, C16.12)
  IF to_regclass('tva.lock') IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('tva'));
  END IF;
  IF NEW.kind = 'unmatch' THEN
    SELECT x.* INTO m FROM inv.allocation x WHERE x.id = NEW.unmatches_id;
    IF m.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such allocation';
    END IF;
    SELECT x.* INTO d FROM core.entry_line x WHERE x.id = m.debit_line_id;
    PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || d.party_id));
    IF m.kind <> 'match' OR EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = m.id) THEN
      PERFORM inv.raise('SYNC-INV-18', format('Allocation %s is not an active match', m.id));
    END IF;
    IF coalesce(btrim(NEW.reason), '') = '' THEN
      PERFORM inv.raise('SYNC-PER-04', 'A reason is required');
    END IF;
    NEW.debit_line_id := m.debit_line_id;
    NEW.credit_line_id := m.credit_line_id;
    NEW.amount := m.amount;
    NEW.reason := btrim(NEW.reason);
    NEW.on_date := core.today();
    RETURN NEW;
  END IF;

  SELECT x.* INTO d FROM core.entry_line x WHERE x.id = NEW.debit_line_id;
  SELECT x.* INTO c FROM core.entry_line x WHERE x.id = NEW.credit_line_id;
  IF d.id IS NULL OR c.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such line';
  END IF;
  -- F4.31
  IF d.party_id IS NULL OR d.party_id IS DISTINCT FROM c.party_id OR d.account_no <> c.account_no
     OR NOT inv.is_collective(d.account_no) OR d.debit <= 0 OR c.credit <= 0 THEN
    PERFORM inv.raise('SYNC-INV-08', 'Lines must belong to the same party and account');
  END IF;
  -- F4.32, F4.35 (one party at a time, so two matches never both take the same remaining amount, and a match never
  -- passes a reversal request of the same party)
  PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || d.party_id));
  SELECT x.* INTO ed FROM core.entry x WHERE x.id = d.entry_id;
  SELECT x.* INTO ec FROM core.entry x WHERE x.id = c.entry_id;
  -- F4.35
  IF ed.journal_code = 'AN' OR ed.reverses_entry_id IS NOT NULL
     OR EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = ed.id) OR EXISTS (SELECT 1 FROM core.draft_entry x WHERE x.reverses_entry_id = ed.id AND x.status IN ('draft', 'submitted', 'rejected')) THEN
    PERFORM inv.raise('SYNC-INV-20', format('Line %s can''t be matched: opening entry, reversed entry or reversal', d.id));
  END IF;
  IF ec.journal_code = 'AN' OR ec.reverses_entry_id IS NOT NULL
     OR EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = ec.id) OR EXISTS (SELECT 1 FROM core.draft_entry x WHERE x.reverses_entry_id = ec.id AND x.status IN ('draft', 'submitted', 'rejected')) THEN
    PERFORM inv.raise('SYNC-INV-20', format('Line %s can''t be matched: opening entry, reversed entry or reversal', c.id));
  END IF;
  rem := least(inv.line_remaining(d.id), inv.line_remaining(c.id));
  IF NEW.amount > rem THEN
    PERFORM inv.raise('SYNC-INV-09', format('Amount is more than what remains to match (%s)', core.fmt_amount(greatest(rem, 0))));
  END IF;
  NEW.reason := nullif(btrim(NEW.reason), '');
  NEW.on_date := greatest(ed.entry_date, ec.entry_date);
  RETURN NEW;
END
$$;

-- F4.53 (an advance keeps its TVA code with or without meta.inv.payment)
CREATE OR REPLACE FUNCTION inv.check_payment_evidence(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d  core.draft_entry;
  v_p  jsonb;
  v_pb record;
BEGIN
  PERFORM core.me();
  IF check_payment_evidence.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_payment_evidence.draft_id;
  -- F4.37 (an advance line keeps its TVA code, F6.14)
  IF v_d.template_code = 'CUST_ADVANCE'
     AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND left(l.account_no, 4) = '4421' AND l.tax_code IS NULL) THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit(check_payment_evidence.mode, 'block', 'SYNC-INV-22', 'An advance needs its TVA code') x;
  END IF;
  v_p := v_d.meta -> 'inv' -> 'payment';
  IF v_p IS NULL THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_pb FROM inv.proof_problem(v_p ->> 'method', v_p ->> 'reference', (v_p ->> 'offset_doc_id')::uuid, v_d.journal_code) x;
  IF v_pb.code IS NOT NULL THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit(check_payment_evidence.mode, 'block', v_pb.code, v_pb.message) x;
  END IF;
END
$$;

-- F4.54, F4.39 (limits from tva.cash_limit, once the tva plugin exists, C16.12): each supplier the draft pays, on its own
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
  v_day   numeric;
  v_month numeric;
  v_lim   record;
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
  EXECUTE 'SELECT x.per_day, x.per_month FROM tva.cash_limit x WHERE x.valid_from <= $1 ORDER BY x.valid_from DESC LIMIT 1'
    INTO v_lim USING v_d.entry_date;
  IF v_lim IS NULL THEN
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
    -- F4.29 (every entry of a cash journal paying this supplier, with or without its inv.payment row)
    SELECT coalesce(sum(x.paid) FILTER (WHERE x.entry_date = v_d.entry_date), 0),
           coalesce(sum(x.paid) FILTER (WHERE date_trunc('month', x.entry_date) = date_trunc('month', v_d.entry_date)), 0)
      INTO v_day, v_month
      FROM (SELECT e.entry_date,
                   (SELECT CASE WHEN bool_or(left(l.account_no, 4) IN ('4411', '4481'))
                                THEN coalesce(sum(l.debit) FILTER (WHERE left(l.account_no, 4) IN ('4411', '4481') AND l.party_id = v_party.id), 0)
                                ELSE coalesce(sum(l.credit) FILTER (WHERE l.account_no LIKE j.account_no || '%' AND l.party_id = v_party.id), 0) END
                      FROM core.entry_line l WHERE l.entry_id = e.id) AS paid
              FROM core.entry e JOIN core.journal j ON j.code = e.journal_code AND j.kind = 'cash'
             WHERE date_trunc('month', e.entry_date) = date_trunc('month', v_d.entry_date)
               AND e.reverses_entry_id IS NULL AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)) x;
    IF v_day + v_amt > v_lim.per_day OR v_month + v_amt > v_lim.per_month THEN
      severity := 'warn';
      message := format('inv_cash_limit: cash to %s reaches %s this day and %s this month, above the limits %s and %s; TVA above the limit will not be deductible',
                        v_party.name, core.fmt_amount(v_day + v_amt), core.fmt_amount(v_month + v_amt),
                        core.fmt_amount(v_lim.per_day), core.fmt_amount(v_lim.per_month));
      RETURN NEXT;
    END IF;
  END LOOP;
END
$$;

-- F4.55, F4.35 (stud 6): the locks of the target's parties, in order, come first: an allocation under way is seen, and an
-- allocation that waits sees the reversal draft.
CREATE OR REPLACE FUNCTION inv.check_reverse(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_target bigint;
  v_party  uuid;
  v_alloc  bigint;
BEGIN
  PERFORM core.me();
  IF check_reverse.mode NOT IN ('reverse', 'approve') THEN
    RETURN;
  END IF;
  -- F4.55 (in mode approve, again for a reversal draft: a match may have come after the request)
  SELECT d.reverses_entry_id INTO v_target FROM core.draft_entry d WHERE d.id = check_reverse.draft_id;
  IF v_target IS NULL THEN
    RETURN;
  END IF;
  FOR v_party IN SELECT DISTINCT l.party_id FROM core.entry_line l
                  WHERE l.entry_id = v_target AND l.party_id IS NOT NULL ORDER BY l.party_id LOOP
    PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || v_party));
  END LOOP;
  IF EXISTS (SELECT 1 FROM core.entry e JOIN inv.invoice i ON i.draft_id = e.draft_id
              WHERE e.id = v_target AND i.kind IN ('sale', 'sale_credit')) THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit('reverse', 'block', 'SYNC-INV-04',
      'An issued invoice is cancelled by a credit note, not a reversal') x;
  END IF;
  SELECT a.id INTO v_alloc FROM inv.v_allocation_active a JOIN core.entry_line l ON l.id IN (a.debit_line_id, a.credit_line_id)
   WHERE l.entry_id = v_target ORDER BY a.id LIMIT 1;
  IF v_alloc IS NOT NULL THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit('reverse', 'block', 'SYNC-INV-10',
      format('Line is matched (allocation %s); unmatch it first', v_alloc)) x;
  END IF;
END
$$;

-- F4.63, F4.30, F4.28 (a compensation moves no money)
CREATE OR REPLACE FUNCTION inv.payment_evidence_add(entry_id bigint, method text, reference text DEFAULT NULL,
                                                    instrument_date date DEFAULT NULL, offset_doc_id uuid DEFAULT NULL)
  RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_e  core.entry;
  v_pb record;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT x.* INTO v_e FROM core.entry x WHERE x.id = payment_evidence_add.entry_id;
  IF v_e.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such entry';
  END IF;
  -- evidence changes what a return counts, so it waits for one being stored, once the tva plugin exists (F6.39, C16.12)
  IF to_regclass('tva.lock') IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('tva'));
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('inv_payment:' || v_e.id));
  IF EXISTS (SELECT 1 FROM inv.payment p WHERE p.entry_id = v_e.id) THEN
    PERFORM inv.raise('SYNC-INV-12', 'This payment already has its evidence');
  END IF;
  SELECT x.* INTO v_pb FROM inv.proof_problem(payment_evidence_add.method, payment_evidence_add.reference,
                                              payment_evidence_add.offset_doc_id, v_e.journal_code) x;
  IF v_pb.code IS NOT NULL THEN
    PERFORM inv.raise(v_pb.code, v_pb.message);
  END IF;
  -- F4.28
  IF payment_evidence_add.method = 'compensation' AND inv.moves_money(v_e.id) THEN
    PERFORM inv.raise('SYNC-INV-14', format('Method compensation doesn''t fit journal %s', v_e.journal_code));
  END IF;
  INSERT INTO inv.payment (entry_id, method, reference, instrument_date, offset_doc_id)
  VALUES (v_e.id, payment_evidence_add.method, nullif(btrim(payment_evidence_add.reference), ''),
          payment_evidence_add.instrument_date, payment_evidence_add.offset_doc_id);
  PERFORM core.audit('plugin', 'payment_evidence_add', 'entry', v_e.id::text, NULL,
                     (SELECT to_jsonb(p) FROM inv.payment p WHERE p.entry_id = v_e.id), NULL);
END
$$;

-- F4.62, F4.25, F4.40, F4.28 (a journal given is a bank or cash journal)
CREATE OR REPLACE FUNCTION inv.payment_draft(party_id uuid, allocate jsonb, method text, reference text DEFAULT NULL,
                                             instrument_date date DEFAULT NULL, offset_doc_id uuid DEFAULT NULL,
                                             date date DEFAULT NULL, journal text DEFAULT NULL, amount numeric DEFAULT NULL)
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
      'amount', coalesce(payment_draft.amount, v_total), 'label', 'Payment ' || v_party.name,
      'piece_ref', coalesce(nullif(btrim(payment_draft.reference), ''), 'PAY-' || to_char(v_date, 'YYYYMMDD')))),
    jsonb_build_object('payment', jsonb_strip_nulls(jsonb_build_object('method', payment_draft.method,
                         'reference', nullif(btrim(payment_draft.reference), ''),
                         'instrument_date', payment_draft.instrument_date, 'offset_doc_id', payment_draft.offset_doc_id)),
                       'allocate', v_plan));
END
$$;

RESET ROLE;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA inv FROM PUBLIC;

-- migrate:down
