-- migrate:up

-- An advance stays one: every credit of its entry is on 4421, where its TVA is declared (F6.14) and an invoice takes it
-- (F4.38). Before, one edited by hand could post as revenue without its TVA. Rules: docs/build/features/invoices.md (F4.37).

SET LOCAL ROLE sync_inv;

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
  -- F4.37 (the full amount on 4421: every credit of the entry, and at least one)
  IF v_d.template_code = 'CUST_ADVANCE' AND NOT coalesce(
       (SELECT bool_and(left(l.account_no, 4) = '4421') FROM core.draft_line l WHERE l.draft_id = v_d.id AND l.credit > 0), false) THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit(check_payment_evidence.mode, 'block', 'SYNC-INV-25',
      'An advance goes whole to account 4421') x;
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

RESET ROLE;

-- migrate:down
