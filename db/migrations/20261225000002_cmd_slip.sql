-- migrate:up

-- What the command bar's slip shows besides F10.7: the TVA of a fee or a sale, and the open invoices a payment could go to. It reads only.

SET LOCAL ROLE sync_cmd;

-- F10.20 (as the caller). `pays`: what the amount typed pays of that invoice. A fee takes the TVA of the last one booked with any, else the 10 % of bank services.
CREATE FUNCTION cmd.slip(action text, party_id uuid, amount text, date text, code text) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_pay  boolean := slip.action IN ('supplier_payment', 'customer_payment');
  v_amt  numeric;
  v_date date;
  v_code text := upper(btrim(slip.code));
  v_rate numeric;
  v_open jsonb := '[]';
BEGIN
  IF (core.whoami() ->> 'role') IS DISTINCT FROM 'accountant' THEN
    PERFORM cmd.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  IF slip.action IS NULL OR slip.action NOT IN ('supplier_payment', 'customer_payment', 'bank_fee', 'sale_invoice') OR (v_pay AND slip.party_id IS NULL) THEN
    PERFORM cmd.raise('SYNC-CMD-04', 'These parts don''t fit this command: check the party, cash and code');
  END IF;
  v_amt := cmd.amount(slip.amount);
  v_date := cmd.day(slip.date, core.today());
  IF slip.action = 'bank_fee' THEN
    v_code := coalesce((SELECT l.tax_code FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.tva_code c ON c.code = l.tax_code AND c.active
                         WHERE l.account_no LIKE '6147%' ORDER BY e.entry_date DESC, l.id DESC LIMIT 1), 'T10');
  END IF;
  IF NOT v_pay AND v_code IS NOT NULL THEN
    SELECT r.rate INTO v_rate FROM core.tva_rate r JOIN core.tva_code c ON c.code = r.code AND c.active
     WHERE r.code = v_code AND r.valid_from <= v_date ORDER BY r.valid_from DESC, r.id DESC LIMIT 1;
  END IF;
  IF v_pay THEN
    -- those of F10.18, in its order, the ones of this very amount first
    SELECT coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'reference', coalesce(v.number, v.supplier_number), 'due_date', v.due_date, 'open_amount', round(v.open_amount, 2)::text,
             'same', v.open_amount = v_amt, 'pays', round(least(v.open_amount, v_amt), 2)::text) ORDER BY v.open_amount <> v_amt, o.n), '[]')
      INTO v_open
      FROM json_array_elements_text(cmd.open_invoices(slip.action, slip.party_id)) WITH ORDINALITY o(id, n) JOIN inv.v_invoice v ON v.id = o.id::uuid;
  END IF;
  RETURN json_build_object(
    'bank', CASE WHEN slip.action = 'bank_fee' THEN (SELECT json_build_object('name', a.bank_name, 'account_no', a.account_no)
              FROM core.template t JOIN bank.account a ON a.journal_code = t.journal_code WHERE t.code = 'BANK_FEE' AND t.active) END,
    'tax', CASE WHEN v_rate > 0 THEN json_build_object('code', v_code, 'rate', replace(trim_scale(v_rate * 100)::text, '.', ','), 'amount', round(v_amt * v_rate, 2)::text,
              'total', round(v_amt + round(v_amt * v_rate, 2), 2)::text) END,
    'open', v_open);
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION cmd.slip(text, uuid, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION cmd.slip(text, uuid, text, text, text) TO accountant;

-- migrate:down
