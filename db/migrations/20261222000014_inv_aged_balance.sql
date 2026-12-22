-- migrate:up

-- The aged balance added up the matches again for each line: with 20 000 invoices it took minutes. The matches are now added
-- up once. Same answers. Rules: docs/build/features/invoices.md (F4.43, F4.44).

SET LOCAL ROLE sync_inv;

CREATE OR REPLACE FUNCTION inv.aged_balance(as_of date, side text, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (party_id uuid, party_name text, not_due numeric, d1_30 numeric, d31_60 numeric, d61_90 numeric,
                 d91_120 numeric, over_120 numeric, unapplied numeric, total numeric)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM inv.check_reader();
  IF aged_balance.side NOT IN ('customers', 'suppliers') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'side is customers or suppliers';
  END IF;
  RETURN QUERY
  -- F4.44 (a match counts only when both its lines are in; pinned to a seal, an entry or a reversal sealed after it is not)
  WITH lines AS (
    SELECT l.* FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
     WHERE left(l.account_no, 4) = ANY (CASE WHEN aged_balance.side = 'customers' THEN ARRAY['3421', '4421'] ELSE ARRAY['4411', '4481'] END)
       AND l.party_id IS NOT NULL AND e.entry_date <= aged_balance.as_of AND e.journal_code <> 'AN'
       AND (aged_balance.upto_seal IS NULL OR EXISTS (SELECT 1 FROM core.entry_seal s WHERE s.entry_id = e.id AND s.id <= aged_balance.upto_seal))
       AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id AND r.entry_date <= aged_balance.as_of
                         AND (aged_balance.upto_seal IS NULL
                              OR EXISTS (SELECT 1 FROM core.entry_seal s WHERE s.entry_id = r.id AND s.id <= aged_balance.upto_seal)))
       AND e.reverses_entry_id IS NULL),
  acts AS MATERIALIZED (
    SELECT a.* FROM inv.allocation a
     WHERE a.kind = 'match' AND a.on_date <= aged_balance.as_of
       AND NOT EXISTS (SELECT 1 FROM inv.allocation u WHERE u.unmatches_id = a.id AND u.on_date <= aged_balance.as_of)
       AND a.debit_line_id IN (SELECT x.id FROM lines x) AND a.credit_line_id IN (SELECT x.id FROM lines x)),
  -- what the matches took from each line, added up once
  taken AS (
    SELECT x.line_id, sum(x.amount) AS amount
      FROM (SELECT acts.debit_line_id AS line_id, acts.amount FROM acts UNION ALL SELECT acts.credit_line_id, acts.amount FROM acts) x
     GROUP BY x.line_id),
  items AS (
    SELECT l.party_id, e.entry_date,
           coalesce(i.due_date, e.entry_date + p.payment_terms_days) AS due_date,
           -- natural sign: customers debit − credit, suppliers credit − debit
           CASE WHEN aged_balance.side = 'customers' THEN 1 ELSE -1 END
             * (l.debit - l.credit) AS signed,
           l.debit + l.credit - coalesce(k.amount, 0) AS open_amount
      FROM lines l
      JOIN core.entry e ON e.id = l.entry_id
      JOIN core.party p ON p.id = l.party_id
      LEFT JOIN taken k ON k.line_id = l.id
      LEFT JOIN inv.invoice i ON i.draft_id = e.draft_id AND l.account_no IN ('3421', '4411')),
  o AS (
    SELECT it.party_id, it.due_date, sign(it.signed) * it.open_amount AS amt, aged_balance.as_of - it.due_date AS late
      FROM items it WHERE it.open_amount <> 0)
  SELECT o.party_id, p.name,
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late <= 0), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 1 AND 30), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 31 AND 60), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 61 AND 90), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late BETWEEN 91 AND 120), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt > 0 AND o.late > 120), 0),
         coalesce(sum(o.amt) FILTER (WHERE o.amt < 0), 0),
         sum(o.amt)
    FROM o JOIN core.party p ON p.id = o.party_id
   GROUP BY o.party_id, p.name
   ORDER BY p.name;
END
$$;

RESET ROLE;

-- migrate:down
