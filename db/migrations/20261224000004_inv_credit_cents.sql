-- migrate:up

-- An invoice credited in pieces: the taxes of its credit notes add up to its own, to the cent.
-- Rules: docs/build/features/invoices.md (F4.90).

SET LOCAL ROLE sync_inv;

-- F4.90 (what an invoice or a credit note holds of each TVA code: before tax, and with it, as its lines say; a tax that is
-- deducted nowhere is in the lines of its base)
CREATE FUNCTION inv.code_sums(invoice_id uuid) RETURNS TABLE (tva_code text, ht numeric, tax numeric)
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
BEGIN ATOMIC
  WITH l AS (
    SELECT el.tax_code, el.debit - el.credit AS amount FROM core.entry_line el WHERE el.entry_id = inv.invoice_entry(code_sums.invoice_id)
    UNION ALL
    SELECT dl.tax_code, dl.debit - dl.credit FROM inv.invoice i JOIN core.draft_line dl ON dl.draft_id = i.draft_id
     WHERE i.id = code_sums.invoice_id AND inv.invoice_entry(i.id) IS NULL)
  SELECT b.tva_code, b.ht, abs(coalesce((SELECT sum(l.amount) FROM l WHERE l.tax_code = b.tva_code), 0)) - b.ht
    FROM (SELECT it.tva_code, sum(it.ht) AS ht FROM inv.invoice_item it WHERE it.invoice_id = code_sums.invoice_id GROUP BY it.tva_code) b;
END;

-- F4.90 (the taxes of a credit note of `credits` whose rounding alone would not add up, by code; `n`: its content)
CREATE FUNCTION inv.credit_taxes(credits uuid, kind text, n jsonb, self uuid) RETURNS jsonb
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
                 CASE WHEN o.ht + i.ht >= w.ht THEN w.tax ELSE round(w.tax * (o.ht + i.ht) / w.ht, 2) END - o.tax AS tax
            FROM item i JOIN other o ON o.tva_code = i.tva_code JOIN inv.code_sums(credit_taxes.credits) w ON w.tva_code = i.tva_code
            JOIN plain p ON p.tva_code = i.tva_code
           WHERE w.tax > 0) x
   -- C6.38 (the engine takes a cent a line)
   WHERE x.tax >= 0 AND x.tax <> x.plain AND abs(x.tax - x.plain) <= 0.01 * x.lines;
END;

-- F4.90
CREATE OR REPLACE FUNCTION inv.invoice_content(kind text, invoice jsonb, credits uuid, self uuid) RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p       jsonb := coalesce(invoice_content.invoice, '{}'::jsonb);
  v_party core.party;
  v_c     inv.invoice;
  v_date  date;
  v_due   date;
  v_max   int;
  v_items jsonb := '[]'::jsonb;
  v_it    jsonb;
  v_n     int;
  v_src   inv.invoice_item;
  v_q     numeric;
  v_pr    numeric;
  v_dc    numeric;
  v_msg   text;
  v_sum   numeric := 0;
  v_sn    text := nullif(btrim(p ->> 'supplier_number'), '');
  v_result jsonb;
BEGIN
  -- F4.13
  IF invoice_content.kind = 'sale_credit' AND jsonb_typeof(p -> 'tax_override') = 'object' AND p -> 'tax_override' <> '{}'::jsonb THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Printed TVA applies to purchases only';
  END IF;
  IF invoice_content.credits IS NOT NULL THEN
    SELECT x.* INTO v_c FROM inv.invoice x WHERE x.id = invoice_content.credits;
  END IF;
  SELECT x.* INTO v_party FROM core.party x WHERE x.id = coalesce(v_c.party_id, (p ->> 'party_id')::uuid);
  IF v_party.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  IF v_party.kind <> 'both' AND v_party.kind <> (CASE WHEN invoice_content.kind LIKE 'sale%' THEN 'customer' ELSE 'supplier' END) THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value',
      MESSAGE = format('%s is not a %s', v_party.name, CASE WHEN invoice_content.kind LIKE 'sale%' THEN 'customer' ELSE 'supplier' END);
  END IF;
  IF invoice_content.kind LIKE 'purchase%' AND v_sn IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The supplier number is required';
  END IF;
  v_date := coalesce((p ->> 'invoice_date')::date, core.today());
  -- F4.3
  v_due := coalesce((p ->> 'due_date')::date, v_date + v_party.payment_terms_days);
  v_max := CASE WHEN nullif(btrim(v_party.sector_decree_ref), '') IS NULL THEN 120 ELSE 180 END;
  IF v_due < v_date OR v_due > v_date + v_max THEN
    PERFORM inv.raise('SYNC-INV-16', format('Due date must be within %s days of the invoice date', v_max));
  END IF;

  IF invoice_content.credits IS NULL THEN
    IF jsonb_typeof(p -> 'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p -> 'items') = 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'items are required';
    END IF;
    FOR v_it, v_n IN SELECT x.e, x.o FROM jsonb_array_elements(p -> 'items') WITH ORDINALITY x(e, o) LOOP
      -- F4.6
      v_msg := inv.item_problem(v_it, invoice_content.kind);
      IF v_msg IS NOT NULL THEN
        PERFORM inv.raise('SYNC-INV-17', format('Item %s: %s', v_n, v_msg));
      END IF;
      v_items := v_items || jsonb_build_array(jsonb_build_object(
        'line_no', v_n, 'description', btrim(v_it ->> 'description'), 'quantity', (v_it ->> 'quantity')::numeric,
        'unit_price', (v_it ->> 'unit_price')::numeric, 'discount_pct', coalesce((v_it ->> 'discount_pct')::numeric, 0),
        'tva_code', v_it ->> 'tva_code', 'account_no', v_it ->> 'account_no'));
    END LOOP;
  ELSE
    -- F4.22 (items name a line of the credited invoice; every line in full when none is given)
    IF jsonb_typeof(p -> 'items') = 'array' AND jsonb_array_length(p -> 'items') > 0 THEN
      FOR v_it, v_n IN SELECT x.e, x.o FROM jsonb_array_elements(p -> 'items') WITH ORDINALITY x(e, o) LOOP
        SELECT x.* INTO v_src FROM inv.invoice_item x
         WHERE x.invoice_id = invoice_content.credits AND x.line_no = (v_it ->> 'line_no')::smallint;
        IF v_src.line_no IS NULL THEN
          PERFORM inv.raise('SYNC-INV-17', format('Item %s: line %s is not on the credited invoice', v_n, coalesce(v_it ->> 'line_no', '—')));
        END IF;
        v_q := coalesce((v_it ->> 'quantity')::numeric, v_src.quantity);
        v_pr := coalesce((v_it ->> 'unit_price')::numeric, v_src.unit_price);
        IF v_q <= 0 OR v_q <> round(v_q, 3) OR v_q > v_src.quantity THEN
          PERFORM inv.raise('SYNC-INV-17', format('Item %s: quantity must be above 0 and at most %s', v_n, v_src.quantity));
        END IF;
        IF v_pr < 0 OR v_pr <> round(v_pr, 2) OR v_pr > v_src.unit_price THEN
          PERFORM inv.raise('SYNC-INV-17', format('Item %s: unit price must be at most %s', v_n, core.fmt_amount(v_src.unit_price)));
        END IF;
        v_items := v_items || jsonb_build_array(jsonb_build_object(
          'line_no', v_n, 'description', v_src.description, 'quantity', v_q, 'unit_price', v_pr,
          'discount_pct', v_src.discount_pct, 'tva_code', v_src.tva_code, 'account_no', v_src.account_no,
          'credits_line_no', v_src.line_no));
      END LOOP;
    ELSE
      SELECT jsonb_agg(jsonb_build_object('line_no', x.line_no, 'description', x.description, 'quantity', x.quantity,
               'unit_price', x.unit_price, 'discount_pct', x.discount_pct, 'tva_code', x.tva_code,
               'account_no', x.account_no, 'credits_line_no', x.line_no) ORDER BY x.line_no)
        INTO v_items FROM inv.invoice_item x WHERE x.invoice_id = invoice_content.credits;
    END IF;
  END IF;

  -- F4.7, F4.8
  SELECT coalesce(jsonb_agg(i || jsonb_build_object('ht', round((i ->> 'quantity')::numeric * (i ->> 'unit_price')::numeric
                              * (1 - (i ->> 'discount_pct')::numeric / 100), 2))), '[]'::jsonb)
    INTO v_items FROM jsonb_array_elements(v_items) i;
  SELECT coalesce(sum((i ->> 'ht')::numeric), 0) INTO v_sum FROM jsonb_array_elements(v_items) i;
  IF v_sum <= 0 THEN
    PERFORM inv.raise('SYNC-INV-11', 'Invoice total must be above 0');
  END IF;

  -- F4.5 (one party at a time)
  IF v_sn IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || v_party.id));
    IF inv.supplier_number_taken(v_party.id, v_sn, invoice_content.self) THEN
      PERFORM inv.raise('SYNC-INV-02', format('Supplier number %s already booked for this supplier', v_sn));
    END IF;
  END IF;

  v_result := jsonb_build_object(
    'party_id', v_party.id, 'invoice_date', v_date, 'due_date', v_due,
    -- F4.4
    'posting_date', coalesce((p ->> 'posting_date')::date, inv.posting_default(v_date)),
    'supplier_number', CASE WHEN invoice_content.kind LIKE 'purchase%' THEN v_sn END,
    -- F4.15, F6.24 (a credit note deducts back only what its purchase deducted: the purchase's tax lines decide)
    'deductible', CASE WHEN invoice_content.kind NOT LIKE 'purchase%' THEN true
                       WHEN v_c.id IS NOT NULL THEN EXISTS (SELECT 1 FROM core.entry_line l
                                                             WHERE l.entry_id = inv.invoice_entry(v_c.id) AND left(l.account_no, 4) = '3455')
                       ELSE coalesce((p ->> 'deductible')::boolean, true) END,
    'notes', nullif(btrim(p ->> 'notes'), ''),
    'document_id', p ->> 'document_id',
    'items', v_items,
    'tax_override', CASE WHEN jsonb_typeof(p -> 'tax_override') = 'object' THEN p -> 'tax_override' ELSE '{}'::jsonb END);
  -- F4.90 (a tax printed on a supplier's credit note stands)
  IF invoice_content.credits IS NOT NULL AND v_result -> 'tax_override' = '{}'::jsonb THEN
    v_result := v_result || jsonb_build_object('tax_override', inv.credit_taxes(invoice_content.credits, invoice_content.kind, v_result, invoice_content.self));
  END IF;
  RETURN v_result;
END
$$;

CREATE OR REPLACE FUNCTION inv.t_invoice_editable() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
DECLARE
  v_id     uuid;
  v_i      inv.invoice;
  v_status core.draft_status;
  v_terms  int;
BEGIN
  IF TG_TABLE_NAME = 'invoice' THEN
    IF TG_OP = 'DELETE' THEN
      PERFORM inv.raise('SYNC-INV-01', 'This invoice can''t change once submitted');
    END IF;
    v_i := NEW;
  ELSE
    -- the invoice a row leaves, when it is not the one it goes to
    IF TG_OP = 'UPDATE' AND NEW.invoice_id IS DISTINCT FROM OLD.invoice_id
       AND NOT EXISTS (SELECT 1 FROM inv.invoice x JOIN core.draft_entry d ON d.id = x.draft_id
                        WHERE x.id = OLD.invoice_id AND d.status IN ('draft', 'rejected')) THEN
      PERFORM inv.raise('SYNC-INV-01', 'This invoice can''t change once submitted');
    END IF;
    v_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.invoice_id ELSE NEW.invoice_id END;
    SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = v_id;
  END IF;
  IF TG_OP = 'UPDATE' AND TG_TABLE_NAME = 'invoice' THEN
    v_id := OLD.draft_id;
  ELSE
    v_id := v_i.draft_id;
  END IF;
  SELECT d.status INTO v_status FROM core.draft_entry d WHERE d.id = v_id;
  IF v_status IS NULL OR v_status NOT IN ('draft', 'rejected') THEN
    PERFORM inv.raise('SYNC-INV-01', 'This invoice can''t change once submitted');
  END IF;
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  IF TG_TABLE_NAME = 'invoice' THEN
    IF TG_OP = 'UPDATE' AND (NEW.kind, NEW.credits_invoice_id, NEW.draft_id) IS DISTINCT FROM (OLD.kind, OLD.credits_invoice_id, OLD.draft_id) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Kind, credited invoice and draft never change';
    END IF;
    -- F4.3
    SELECT CASE WHEN nullif(btrim(p.sector_decree_ref), '') IS NULL THEN 120 ELSE 180 END INTO v_terms
      FROM core.party p WHERE p.id = NEW.party_id;
    IF NEW.due_date < NEW.invoice_date OR NEW.due_date > NEW.invoice_date + v_terms THEN
      PERFORM inv.raise('SYNC-INV-16', format('Due date must be within %s days of the invoice date', v_terms));
    END IF;
  ELSIF TG_TABLE_NAME = 'invoice_item' THEN
    -- F4.22
    IF (v_i.kind IN ('sale_credit', 'purchase_credit')) <> (NEW.credits_line_no IS NOT NULL) THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Only credit note items name a credited line';
    END IF;
  ELSIF v_i.kind = 'sale' THEN
    -- F4.13, F4.90
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Printed TVA applies to purchases only';
  END IF;
  RETURN NEW;
END
$$;

RESET ROLE;

REVOKE EXECUTE ON FUNCTION inv.code_sums(uuid), inv.credit_taxes(uuid, text, jsonb, uuid) FROM PUBLIC;

-- migrate:down
