-- migrate:up

-- An invoice or a credit note as its file prints it. Rules: docs/build/features/invoices.md (F4.88, F4.89), docs/build/features/exports.md (F11.8).

-- F4.88 (the rate each line was taxed at, C6.7)
GRANT SELECT ON core.tva_rate TO sync_inv;
CREATE POLICY sync_inv_select ON core.tva_rate FOR SELECT TO sync_inv USING (true);

SET LOCAL ROLE sync_inv;

-- F4.88 (numbered ones alone, as they were sent, F4.21)
CREATE FUNCTION inv.invoice_file(invoice_id uuid) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_i    inv.invoice;
  v_n    inv.invoice_number;
  v_snap inv.invoice_snapshot;
  v_c    inv.invoice;
BEGIN
  PERFORM inv.check_reader();
  SELECT x.* INTO v_i FROM inv.invoice x WHERE x.id = invoice_file.invoice_id;
  SELECT x.* INTO v_n FROM inv.invoice_number x WHERE x.invoice_id = v_i.id;
  SELECT x.* INTO v_snap FROM inv.invoice_snapshot x WHERE x.invoice_id = v_i.id;
  IF v_n.invoice_id IS NULL OR v_snap.invoice_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such numbered invoice';
  END IF;
  SELECT x.* INTO v_c FROM inv.invoice x WHERE x.id = v_i.credits_invoice_id;
  RETURN (
    WITH t AS (
      SELECT i.tva_code, sum(i.ht) AS base FROM inv.invoice_item i WHERE i.invoice_id = v_i.id GROUP BY 1),
    x AS (
      SELECT l.tax_code, sum(l.debit + l.credit) AS amount FROM core.entry_line l WHERE l.entry_id = v_n.entry_id AND left(l.account_no, 4) = '4455' GROUP BY 1)
    SELECT json_build_object(
      'kind', v_i.kind, 'number', v_n.ref, 'date', v_i.invoice_date, 'due', v_i.due_date, 'days', v_i.due_date - v_i.invoice_date, 'notes', v_i.notes,
      'reversed', inv.is_reversed(v_i.id),
      'credits', CASE WHEN v_c.id IS NOT NULL THEN json_build_object('number', (SELECT n.ref FROM inv.invoice_number n WHERE n.invoice_id = v_c.id), 'date', v_c.invoice_date) END,
      'seller', v_snap.seller || jsonb_build_object('ice', btrim(v_snap.seller ->> 'ice'), 'capital', round((v_snap.seller ->> 'capital')::numeric, 2)::text),
      'customer', v_snap.customer || jsonb_build_object('ice', btrim(v_snap.customer ->> 'ice')),
      'items', (SELECT json_agg(json_build_object('description', i.description, 'quantity', trim_scale(i.quantity)::text, 'unit_price', round(i.unit_price, 2)::text,
                                                  'discount_pct', trim_scale(i.discount_pct)::text, 'tva_code', i.tva_code, 'ht', round(i.ht, 2)::text) ORDER BY i.line_no)
                  FROM inv.invoice_item i WHERE i.invoice_id = v_i.id),
      'taxes', (SELECT json_agg(json_build_object('code', t.tva_code, 'label', c.label, 'base', round(t.base, 2)::text, 'amount', round(coalesce(x.amount, 0), 2)::text,
                                                  -- F4.11 (a credit note: at the rate of what it credits)
                                                  'rate', (SELECT trim_scale(r.rate * 100)::text FROM core.tva_rate r
                                                            WHERE r.code = t.tva_code AND r.valid_from <= coalesce(v_c.invoice_date, v_i.invoice_date) ORDER BY r.valid_from DESC LIMIT 1))
                                 ORDER BY t.tva_code) FROM t JOIN core.tva_code c ON c.code = t.tva_code LEFT JOIN x ON x.tax_code = t.tva_code),
      'ht', (SELECT round(sum(t.base), 2)::text FROM t),
      'tva', (SELECT round(coalesce(sum(x.amount), 0), 2)::text FROM x),
      'ttc', (SELECT round(sum(l.debit + l.credit), 2)::text FROM core.entry_line l WHERE l.entry_id = v_n.entry_id AND l.account_no = '3421' AND l.party_id IS NOT NULL)));
END
$$;

-- F4.89 (the invoice and its credit notes, those that have a number)
CREATE FUNCTION inv.papers(invoice_id uuid) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
BEGIN
  PERFORM inv.check_reader();
  RETURN (SELECT coalesce(json_agg(json_build_object('id', i.id, 'number', n.ref, 'credit', i.kind = 'sale_credit') ORDER BY i.kind, n.series, n.fiscal_year_id, n.number), '[]')
            FROM inv.invoice i JOIN inv.invoice_number n ON n.invoice_id = i.id WHERE i.id = papers.invoice_id OR i.credits_invoice_id = papers.invoice_id);
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION inv.invoice_file(uuid), inv.papers(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION inv.invoice_file(uuid), inv.papers(uuid) TO accountant, finance_manager, auditor;

-- migrate:down
