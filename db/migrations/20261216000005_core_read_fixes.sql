-- migrate:up

-- A core build carries every fix of its own functions (C16.14). rep_fixes changed these two in place; here they are
-- again, unchanged, so a database of core migrations alone has them too. Rules: docs/build/core/read-models.md.

-- F7.26 (amounts of any size; the same text as before up to 12 digits)
CREATE OR REPLACE FUNCTION core.fmt_amount(a numeric) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN CASE WHEN a < 0 THEN '−' ELSE '' END
      || regexp_replace(split_part(round(abs(a), 2)::text, '.', 1), '(\d)(?=(\d{3})+$)', '\1 ', 'g')
      || ',' || split_part(round(abs(a), 2)::text, '.', 2);

-- C13.11, C13.7, C13.6
CREATE OR REPLACE FUNCTION core.trial_balance(date_from date, date_to date, with_drafts boolean DEFAULT false,
                                              upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (account_no text, label text, opening numeric, debit numeric, credit numeric, closing numeric)
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_y core.fiscal_year;
BEGIN
  SELECT y.* INTO v_y FROM core.fiscal_year y
   WHERE trial_balance.date_from BETWEEN y.starts_on AND y.ends_on;
  IF v_y.id IS NULL OR trial_balance.date_to IS NULL
     OR trial_balance.date_to NOT BETWEEN trial_balance.date_from AND v_y.ends_on THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'One fiscal year at a time', HINT = 'SYNC-REP-01';
  END IF;
  IF trial_balance.with_drafts AND trial_balance.upto_seal IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Remove the seal cutoff to preview live drafts', HINT = 'SYNC-REP-05';
  END IF;
  RETURN QUERY
  WITH lines AS (
    -- C13.8 GUARD
    SELECT l.account_no, e.entry_date AS d, l.debit, l.credit
      FROM core.entry e
      JOIN core.entry_seal s ON s.entry_id = e.id
      JOIN core.entry_line l ON l.entry_id = e.id
     WHERE e.fiscal_year_id = v_y.id AND e.entry_date <= trial_balance.date_to
       AND (trial_balance.upto_seal IS NULL OR s.id <= trial_balance.upto_seal)
    UNION ALL
    SELECT l.account_no, x.entry_date, l.debit, l.credit
      FROM core.draft_entry x
      JOIN core.draft_line l ON l.draft_id = x.id
     WHERE trial_balance.with_drafts AND x.status IN ('draft', 'submitted', 'rejected')
       AND x.entry_date BETWEEN v_y.starts_on AND trial_balance.date_to),
  per_account AS (
    SELECT l.account_no,
           sum(CASE WHEN l.d < trial_balance.date_from THEN l.debit - l.credit ELSE 0 END) AS opening,
           sum(CASE WHEN l.d >= trial_balance.date_from THEN l.debit ELSE 0 END) AS debit,
           sum(CASE WHEN l.d >= trial_balance.date_from THEN l.credit ELSE 0 END) AS credit
      FROM lines l GROUP BY l.account_no)
  SELECT * FROM (
    SELECT p.account_no, a.label, round(p.opening, 2), round(p.debit, 2), round(p.credit, 2),
           round(p.opening + p.debit - p.credit, 2)
      FROM per_account p JOIN core.account a ON a.number = p.account_no
    UNION ALL
    SELECT NULL, 'Total', round(coalesce(sum(p.opening), 0), 2), round(coalesce(sum(p.debit), 0), 2),
           round(coalesce(sum(p.credit), 0), 2), round(coalesce(sum(p.opening + p.debit - p.credit), 0), 2)
      FROM per_account p) r
  ORDER BY r.account_no NULLS LAST;
END
$$;

-- migrate:down
