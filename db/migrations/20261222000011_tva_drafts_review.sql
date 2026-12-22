-- migrate:up

-- The drafts tva makes from a return, reviewed. Before, a non-deductible draft given TVA codes was counted again by the next
-- return, so its tax was paid twice; the TVA of a fee posted without its code beside a TVA payment, and that of a fee beside
-- an advance, was in no return. Rules: docs/build/features/tva.md (F6.16, F6.40, F6.64).

SET LOCAL ROLE sync_tva;

-- F6.31, F6.16
CREATE OR REPLACE FUNCTION tva.candidates(period_to date) RETURNS SETOF tva.candidate
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_c   tva.candidate;
  v_e   bigint;
BEGIN
  -- Line items: F6.9 (sales under débits), F6.16 (no collective line, or a bank or cash journal: an advance's fee too), F6.14
  -- (advances).
  FOR v_c IN
    SELECT 'line', l.id, NULL::bigint, e.id, CASE WHEN j.kind = 'cash' THEN e.id END, tva.cash_supplier(e.id), x.section, l.tax_code, e.entry_date,
           CASE WHEN tva.is_tva_account(l.account_no) THEN 0 ELSE x.amount END,
           CASE WHEN tva.is_tva_account(l.account_no) THEN x.amount ELSE 0 END, 0, 'counted',
           CASE WHEN tva.is_tva_account(l.account_no) THEN l.account_no END
      FROM core.entry e
      JOIN core.journal j ON j.code = e.journal_code
      JOIN core.entry_line l ON l.entry_id = e.id
      CROSS JOIN LATERAL (SELECT tva.section_of(l.account_no, l.tax_code) AS section) s
      CROSS JOIN LATERAL (SELECT s.section,
                                 CASE WHEN tva.is_deductible(s.section) THEN l.debit - l.credit ELSE l.credit - l.debit END AS amount) x
      CROSS JOIN LATERAL (SELECT tva.entry_kind(e.id) AS kind) k
     WHERE e.entry_date <= candidates.period_to AND l.tax_code IS NOT NULL AND x.section IS NOT NULL
       AND NOT tva.is_collective(l.account_no)
       AND (k.kind IN ('plain', 'advance') OR (k.kind = 'sale' AND NOT tva.is_deductible(x.section) AND tva.regime_on(tva.doc_date(e.id)) = 'debits'))
       AND (NOT tva.is_deductible(x.section)
            OR EXISTS (SELECT 1 FROM core.entry_line t WHERE t.entry_id = e.id AND t.tax_code = l.tax_code AND tva.is_tva_account(t.account_no)
                         AND tva.section_of(t.account_no, t.tax_code) = x.section AND t.debit - t.credit <> 0))
       AND NOT EXISTS (SELECT 1 FROM tva.return_item r WHERE r.entry_line_id = l.id AND r.section = x.section)
     ORDER BY e.entry_date, l.id LOOP
    RETURN NEXT tva.finish(v_c);
  END LOOP;
  FOR v_c IN
    SELECT 'line', l.id, NULL::bigint, e.id, NULL::bigint, l.party_id, a.section, a.tax_code, e.entry_date, a.base, a.tax, 0, 'counted',
           NULL::text
      FROM core.entry e
      JOIN core.entry_line l ON l.entry_id = e.id
      CROSS JOIN LATERAL tva.advance_tax(l.id) a
     WHERE e.entry_date <= candidates.period_to AND left(l.account_no, 4) = '4421' AND l.tax_code IS NOT NULL
       AND tva.entry_kind(e.id) = 'advance' AND a.section IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM tva.return_item r WHERE r.entry_line_id = l.id AND r.section = a.section)
     ORDER BY e.entry_date, l.id LOOP
    RETURN NEXT v_c;
  END LOOP;

  -- Allocation items (F6.10–F6.15), with their status (F6.19, F6.20) and refused tax (F6.17, F6.18).
  FOR v_e IN
    SELECT DISTINCT l.entry_id FROM inv.allocation a JOIN core.entry_line l ON l.id IN (a.debit_line_id, a.credit_line_id)
     WHERE tva.is_collective(l.account_no) ORDER BY 1 LOOP
    FOR v_c IN SELECT x.* FROM tva.invoice_items(v_e) x LOOP
      CONTINUE WHEN v_c.item_date > candidates.period_to
                 OR EXISTS (SELECT 1 FROM tva.return_item r WHERE r.allocation_id = v_c.allocation_id
                              AND r.section = v_c.section AND r.tax_code = v_c.tax_code);
      RETURN NEXT tva.finish(v_c);
    END LOOP;
  END LOOP;
END
$$;

-- F6.40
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
  -- a return's settlement and non-deductible draft (lines without codes), opening entries (classes 1 to 5 balances) and
  -- reversals (lines of a validated entry) excepted; a TVA payment is not: the TVA of a fee that joins it needs its code
  IF (v_d.meta ? 'tva' AND v_d.meta -> 'tva' ->> 'kind' IS DISTINCT FROM 'payment') OR v_d.journal_code = 'AN' OR v_d.reverses_entry_id IS NOT NULL THEN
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

-- F6.64 (stud 6; a reversal has no meta, C9.2; the settlement is compared by F6.36)
CREATE OR REPLACE FUNCTION tva.check_drafts(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d      core.draft_entry;
  v_return uuid;
  v_kind   text;
  v_due    numeric;
  v_goods  numeric;
  v_assets numeric;
  v_ok     boolean;
BEGIN
  PERFORM core.me();
  IF check_drafts.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_drafts.draft_id;
  v_kind := v_d.meta -> 'tva' ->> 'kind';
  IF v_kind IS NULL OR v_kind NOT IN ('payment', 'nonded') THEN
    RETURN;
  END IF;
  v_return := (v_d.meta -> 'tva' ->> 'return_id')::uuid;
  IF v_kind = 'payment' THEN
    v_due := (SELECT x.due FROM tva.posted_figures(v_return) x);
    -- the due account takes the whole due, and at least as much leaves the journal's bank or cash
    -- account, which no other journal has (a bank fee may join)
    SELECT coalesce(sum(l.debit - l.credit) FILTER (WHERE tva.role_of(l.account_no) = 'due'), 0) = v_due
           AND coalesce(sum(l.credit - l.debit) FILTER (WHERE l.account_no LIKE j.account_no || '%'), 0) >= v_due INTO v_ok
      FROM core.journal j LEFT JOIN core.draft_line l ON l.draft_id = v_d.id
     WHERE j.code = v_d.journal_code;
    IF v_ok IS NOT TRUE THEN
      RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_drafts.mode, 'SYNC-TVA-18',
        format('A TVA payment moves the whole TVA due, %s, out of a bank or cash account', core.fmt_amount(v_due))) x;
    END IF;
  ELSE
    -- (no line carries a code: with one, the next return would count the refused tax a second time, F6.16)
    SELECT coalesce(sum(i.refused_tax) FILTER (WHERE i.section = 'deductible_goods'), 0),
           coalesce(sum(i.refused_tax) FILTER (WHERE i.section = 'deductible_assets'), 0)
      INTO v_goods, v_assets FROM tva.return_item i WHERE i.return_id = v_return;
    SELECT coalesce(sum(l.credit - l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'deductible_goods'), 0) = v_goods
           AND coalesce(sum(l.credit - l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'deductible_assets'), 0) = v_assets
           AND coalesce(bool_and(l.tax_code IS NULL AND (l.account_no LIKE '6%' OR coalesce(tva.role_of(l.account_no), '') IN ('deductible_goods', 'deductible_assets'))), false) INTO v_ok
      FROM core.draft_line l WHERE l.draft_id = v_d.id;
    IF v_ok IS NOT TRUE THEN
      RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_drafts.mode, 'SYNC-TVA-19',
        format('The non-deductible TVA, %s, goes whole from the deductible TVA to expense accounts, without TVA codes', core.fmt_amount(v_goods + v_assets))) x;
    END IF;
  END IF;
END
$$;

RESET ROLE;

-- migrate:down
