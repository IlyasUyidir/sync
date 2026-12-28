-- migrate:up

-- The reversal of a cash purchase over the limit gives back only the TVA that was deducted: its refused tax comes back with it.

SET LOCAL ROLE sync_tva;

-- F6.17, F6.18, F6.19 (the status and refused tax of a deductible item paid by `payment_entry_id`)
CREATE OR REPLACE FUNCTION tva.finish(c tva.candidate) RETURNS tva.candidate
  LANGUAGE plpgsql STABLE
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_jk   text;
  v_cash record;
  v_of   bigint;
  v_line smallint;
  v_lost numeric;
BEGIN
  IF NOT tva.is_deductible(c.section) OR c.payment_entry_id IS NULL
     OR (c.source = 'allocation' AND EXISTS (SELECT 1 FROM inv.allocation u WHERE u.id = c.allocation_id AND u.kind = 'unmatch')) THEN
    RETURN c;
  END IF;
  SELECT j.kind INTO v_jk FROM core.entry e JOIN core.journal j ON j.code = e.journal_code WHERE e.id = c.payment_entry_id;
  IF c.source = 'allocation' AND v_jk IN ('bank', 'cash') AND NOT EXISTS (SELECT 1 FROM inv.payment p WHERE p.entry_id = c.payment_entry_id) THEN
    c.status := 'no_evidence';
  ELSIF v_jk = 'cash' AND c.tax <> 0 THEN
    SELECT e.reverses_entry_id INTO v_of FROM core.entry e WHERE e.id = c.payment_entry_id;
    IF c.tax < 0 THEN
      -- F6.18 (a reversal gives back what its entry lost: as its return stored it, else as it is worked out now)
      IF v_of IS NULL THEN
        RETURN c;
      END IF;
      SELECT l.line_no INTO v_line FROM core.entry_line l WHERE l.id = c.entry_line_id;
      SELECT r.refused_tax INTO v_lost FROM core.entry_line l JOIN tva.return_item r ON r.entry_line_id = l.id AND r.section = c.section
       WHERE l.entry_id = v_of AND l.line_no = v_line;
      IF FOUND THEN
        c.refused_tax := -v_lost;
        RETURN c;
      END IF;
    END IF;
    SELECT x.* INTO v_cash FROM tva.cash_allowance(coalesce(v_of, c.payment_entry_id), c.party_id) x;
    IF v_cash.amount > v_cash.allowance THEN
      c.refused_tax := CASE v_cash.over_limit WHEN 'excess' THEN round(c.tax * (v_cash.amount - v_cash.allowance) / v_cash.amount, 2)
                            ELSE c.tax END;
    END IF;
  END IF;
  RETURN c;
END
$$;

RESET ROLE;

-- migrate:down
