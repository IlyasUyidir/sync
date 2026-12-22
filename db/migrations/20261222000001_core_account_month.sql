-- migrate:up

-- One account over the month of a date, as the Journal's panel draws it: a T, its opening balance, its movements, its
-- totals and its closing balance (F3.6). Rules: docs/build/features/journal.md.

SET LOCAL ROLE sync_owner;

-- F3.6
CREATE FUNCTION core.account_month(account_no text, on_date date) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_label text := (SELECT a.label FROM core.account a WHERE a.number = account_month.account_no);
  -- the period that holds the date (a fiscal year may start or end inside a month); without one, its calendar month
  v_from  date;
  v_to    date;
  v_year  int;
  b       record;
  v_count bigint;
  v_lines json;
BEGIN
  IF v_label IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such account';
  END IF;
  SELECT p.starts_on, p.ends_on, p.fiscal_year_id INTO v_from, v_to, v_year
    FROM core.period p WHERE on_date BETWEEN p.starts_on AND p.ends_on;
  IF v_year IS NULL THEN
    v_from := date_trunc('month', on_date)::date;
    v_to := (date_trunc('month', on_date) + interval '1 month - 1 day')::date;
    SELECT 0::numeric AS opening, 0::numeric AS debit, 0::numeric AS credit, 0::numeric AS closing INTO b;
  ELSE
    -- C13.12 (with the account's sub-accounts)
    SELECT x.opening, x.debit, x.credit, x.closing INTO b FROM core.account_balance(account_month.account_no, v_from, v_to) x;
  END IF;
  -- the same lines as the balance: sealed entries of the period, on the account or a sub-account; the first 50, oldest first
  WITH m AS (
    SELECT l.id, e.id AS entry_id, e.ref, e.journal_code, e.entry_date, e.label, l.line_no, l.debit, l.credit,
           count(*) OVER () AS n, row_number() OVER (ORDER BY e.entry_date, e.id, l.line_no) AS pos
      FROM core.entry e
      JOIN core.entry_seal s ON s.entry_id = e.id
      JOIN core.entry_line l ON l.entry_id = e.id
     WHERE e.fiscal_year_id = v_year AND e.entry_date BETWEEN v_from AND v_to
       AND left(l.account_no, length(account_month.account_no)) = account_month.account_no)
  SELECT coalesce(max(m.n), 0),
         coalesce(json_agg(json_build_object(
           'key', 'l' || m.id, 'entry_id', m.entry_id, 'entry_key', 'e' || m.entry_id, 'ref', m.ref, 'date', m.entry_date,
           'label', m.label, 'side', CASE WHEN m.debit > 0 THEN 'debit' ELSE 'credit' END,
           'amount', round(greatest(m.debit, m.credit), 2)::text) ORDER BY m.pos) FILTER (WHERE m.pos <= 50), '[]')
    INTO v_count, v_lines FROM m;
  RETURN json_build_object(
    'account_no', account_month.account_no, 'account', v_label, 'from', v_from, 'to', v_to,
    -- P8.3 (a balance as the T shows it: its amount, and the side it is on; none when it is 0)
    'opening', round(abs(b.opening), 2)::text, 'opening_side', CASE sign(b.opening) WHEN 1 THEN 'debit' WHEN -1 THEN 'credit' END,
    'debit', round(b.debit, 2)::text, 'credit', round(b.credit, 2)::text,
    'closing', round(abs(b.closing), 2)::text, 'closing_side', CASE sign(b.closing) WHEN 1 THEN 'debit' WHEN -1 THEN 'credit' END,
    'count', v_count, 'lines', v_lines);
END
$$;

RESET ROLE;

REVOKE EXECUTE ON FUNCTION core.account_month(text, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.account_month(text, date) TO accountant, finance_manager, auditor;

-- migrate:down
