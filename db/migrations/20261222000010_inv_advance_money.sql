-- migrate:up

-- An advance is money received: its entry stays in a bank or cash journal, where its TVA is declared (F6.14), and its
-- money comes into that journal's account. Before, one made from its template and moved to the general journal posted with
-- its TVA in no return, and one with its bank fee booked as the statement shows it, apart, was refused.
-- Rules: docs/build/features/invoices.md (F4.37).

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
  -- F4.37 (money received: in a bank or cash journal, more in than out of its account, which no other journal has; the full
  -- amount on 4421: every other credit; no debit moves another debt, a sale or its TVA; a bank fee may join it)
  IF v_d.template_code = 'CUST_ADVANCE' AND NOT coalesce(
       (SELECT bool_or(l.credit > 0 AND left(l.account_no, 4) = '4421')
               AND bool_and(CASE WHEN l.credit > 0 THEN left(l.account_no, 4) = '4421' OR l.account_no LIKE j.account_no || '%'
                                 ELSE NOT (inv.is_collective(l.account_no) OR l.account_no LIKE '7%' OR l.account_no LIKE '4455%') END)
               AND sum(l.debit - l.credit) FILTER (WHERE l.account_no LIKE j.account_no || '%') > 0
          FROM core.journal j JOIN core.draft_line l ON l.draft_id = v_d.id
         WHERE j.code = v_d.journal_code), false) THEN
    RETURN QUERY SELECT x.severity, x.message FROM inv.emit(check_payment_evidence.mode, 'block', 'SYNC-INV-25',
      'An advance is money received by the bank or the cash, whole on account 4421') x;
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
