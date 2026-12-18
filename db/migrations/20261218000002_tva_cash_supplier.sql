-- migrate:up

-- TVA: a cash entry with deductible tax pays one supplier, so the cash limits read the right one.
-- Rules: docs/build/features/tva.md.

SET LOCAL ROLE sync_tva;

-- F6.40 (stud 6)
CREATE OR REPLACE FUNCTION tva.check_codes(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d   core.draft_entry;
  v_j   core.journal;
  v_msg text;
BEGIN
  PERFORM core.me();
  IF check_codes.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_codes.draft_id;
  -- drafts made by tva, opening entries (classes 1 to 5 balances) and reversals (lines of a validated entry) excepted
  IF v_d.meta ? 'tva' OR v_d.journal_code = 'AN' OR v_d.reverses_entry_id IS NOT NULL THEN
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND l.tax_code IS NULL AND tva.is_tva_account(l.account_no)) THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-TVA-02', 'TVA line needs a TVA code') x;
  END IF;
  -- F6.24 (the deduction is decided when the lines are made: none taken, none given back)
  IF EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND tva.role_of(l.account_no) IN ('deductible_goods', 'deductible_assets'))
     AND EXISTS (SELECT 1 FROM core.draft_line l JOIN core.party p ON p.id = l.party_id WHERE l.draft_id = v_d.id AND p.ice IS NULL) THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-TVA-14', 'A supplier without ICE gives no TVA deduction') x;
  END IF;
  -- F6.14, C6.8 (a taxable code needs its rate on the entry date)
  SELECT format('No TVA rate %s on date %s', l.tax_code, core.fmt_date(v_d.entry_date)) INTO v_msg
    FROM core.draft_line l JOIN core.tva_code c ON c.code = l.tax_code
   WHERE l.draft_id = v_d.id AND c.treatment = 'taxable' AND tva.rate_on(l.tax_code, v_d.entry_date) IS NULL
   ORDER BY l.line_no LIMIT 1;
  IF v_msg IS NOT NULL THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-RULE-01', v_msg) x;
  END IF;
  -- F6.9, F6.12 (one side of TVA per entry: a sale and a purchase together would be neither)
  IF EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND l.tax_code IS NOT NULL AND NOT tva.is_collective(l.account_no))
     AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND left(l.account_no, 4) = '3421')
     AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND left(l.account_no, 4) IN ('4411', '4481')) THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-TVA-15',
      'One entry holds one side of TVA: split the sale and the purchase') x;
  END IF;
  -- F6.17 (a cash entry with a deductible tax line pays one supplier, so its tax is counted against that supplier's limits)
  SELECT j.* INTO v_j FROM core.journal j WHERE j.code = v_d.journal_code;
  IF v_j.kind = 'cash'
     AND EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d.id AND l.tax_code IS NOT NULL
                    AND tva.role_of(l.account_no) IN ('deductible_goods', 'deductible_assets'))
     AND (SELECT count(DISTINCT l.party_id) FROM core.draft_line l
           WHERE l.draft_id = v_d.id AND l.party_id IS NOT NULL
             AND (left(l.account_no, 4) IN ('4411', '4481') OR (l.account_no LIKE v_j.account_no || '%' AND l.credit > 0))) > 1 THEN
    RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_codes.mode, 'SYNC-TVA-17',
      'A cash entry with deductible TVA pays one supplier: make one entry per supplier') x;
  END IF;
END
$$;

RESET ROLE;

-- migrate:down
