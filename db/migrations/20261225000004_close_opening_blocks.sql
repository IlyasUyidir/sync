-- migrate:up

-- The opening entries as the Close screen draws them: what the closed year ends on, and what the next one starts on. It reads only.

SET LOCAL ROLE sync_close;

-- F8.34: the accounts drawn as one: the depreciation, the TVA to recover, the TVA owed, the result (F8.12); any other by its first four digits.
CREATE FUNCTION close.block_of(account_no text) RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = close, pg_temp
AS $$
  SELECT CASE WHEN account_no ~ '^2[89]' THEN left(account_no, 2) WHEN account_no LIKE '39%' THEN '39' WHEN account_no LIKE '345%' THEN '345' WHEN account_no ~ '^445[56]' THEN '4455'
              WHEN account_no ~ '^1181' THEN 'result' ELSE left(account_no, 4) END
$$;

-- F8.34 (as the caller). Each side worked out from its own books: the entries of the closed year (as F8.11, F8.12 take them), the lines of the opening draft or
-- entry. Null while the year has not closed.
CREATE FUNCTION close.opening(year_id integer) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_y core.fiscal_year;
  v_n core.fiscal_year;
  v_d core.draft_entry;
BEGIN
  SELECT y.* INTO v_y FROM core.fiscal_year y JOIN close.rollover r ON r.closed_year_id = y.id WHERE y.id = opening.year_id;
  IF v_y.id IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT n.* INTO v_n FROM core.fiscal_year n JOIN close.rollover r ON r.next_year_id = n.id WHERE r.closed_year_id = v_y.id;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.journal_code = 'AN' AND x.entry_date = v_n.starts_on AND x.status <> 'discarded' ORDER BY x.created_at DESC LIMIT 1;
  RETURN (
    WITH line AS (
      SELECT 'closed' AS side, CASE WHEN a.class IN (6, 7) THEN '1181' ELSE l.account_no END AS account_no, CASE WHEN a.needs_party AND a.class BETWEEN 1 AND 5 THEN l.party_id END AS party_id, l.debit - l.credit AS bal
        FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.account a ON a.number = l.account_no
       WHERE e.fiscal_year_id = v_y.id AND a.class BETWEEN 1 AND 7
      UNION ALL
      SELECT 'opens', l.account_no, l.party_id, l.debit - l.credit FROM core.draft_line l WHERE l.draft_id = v_d.id),
    held AS (SELECT l.side, l.account_no, l.party_id, sum(l.bal) AS bal FROM line l GROUP BY 1, 2, 3 HAVING sum(l.bal) <> 0),
    block AS (SELECT h.side, h.bal > 0 AS debit, close.block_of(h.account_no) AS code, min(h.account_no) AS account_no, sum(abs(h.bal)) AS amount FROM held h GROUP BY 1, 2, 3),
    drawn AS (
      SELECT b.side, coalesce(json_agg(b.x ORDER BY b.code = 'result', b.code) FILTER (WHERE b.debit), '[]') AS have, coalesce(json_agg(b.x ORDER BY b.code = 'result', b.code) FILTER (WHERE NOT b.debit), '[]') AS owe,
             round(coalesce(sum(b.amount) FILTER (WHERE b.debit), 0), 2)::text AS total
        FROM (SELECT k.*, json_build_object('code', k.code, 'label', (SELECT a.label FROM core.account a WHERE a.number = k.account_no), 'amount', round(k.amount, 2)::text) AS x FROM block k) b GROUP BY b.side)
    SELECT json_build_object('closed', (SELECT json_build_object('have', d.have, 'owe', d.owe, 'total', d.total) FROM drawn d WHERE d.side = 'closed'),
                             'opens', (SELECT json_build_object('have', d.have, 'owe', d.owe, 'total', d.total) FROM drawn d WHERE d.side = 'opens'),
                             'starts_on', v_n.starts_on, 'version', v_d.version));
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION close.block_of(text), close.opening(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION close.block_of(text), close.opening(integer) TO accountant, finance_manager, auditor;

-- migrate:down
