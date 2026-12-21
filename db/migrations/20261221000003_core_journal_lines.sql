-- migrate:up

-- The Journal's list (F3.2 to F3.4, F3.20 to F3.22): the lines of validated entries, filtered, newest first, in pages of
-- 50 read by keyset; and one entry as the panel shows it, for a line outside the month. Rules: docs/build/features/journal.md.

SET LOCAL ROLE sync_owner;

-- F3.3 (the list's order, newest first, read backwards)
CREATE INDEX entry_date_id_idx ON core.entry (entry_date, id);

-- F3.21, F3.3
CREATE FUNCTION core.journal_lines(journal text DEFAULT NULL, date_from date DEFAULT NULL, date_to date DEFAULT NULL,
  account text DEFAULT NULL, party text DEFAULT NULL, status text DEFAULT NULL, amount_from numeric DEFAULT NULL,
  amount_to numeric DEFAULT NULL, search text DEFAULT NULL, after text DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_date  date;
  v_entry bigint;
  v_line  int;
  v_rows  json;
  v_n     int;
  v_next  text;
BEGIN
  IF status IS NOT NULL AND status NOT IN ('validated', 'reversed') THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Status is validated or reversed';
  END IF;
  IF after IS NOT NULL THEN
    IF after !~ '^\d{4}-\d{2}-\d{2}\.[1-9]\d*\.[1-9]\d*$' THEN
      RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Not a page of this list';
    END IF;
    v_date := split_part(after, '.', 1)::date;
    v_entry := split_part(after, '.', 2)::bigint;
    v_line := split_part(after, '.', 3)::int;
  END IF;
  WITH page AS (
    SELECT e.id AS entry_id, e.ref, e.journal_code, e.entry_date, e.label, e.piece_ref, l.id AS line_id, l.line_no,
           l.account_no, a.label AS account, p.name AS party, l.label AS line_label, l.debit, l.credit,
           EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id) AS reversed
      FROM core.entry e
      JOIN core.entry_line l ON l.entry_id = e.id
      JOIN core.account a ON a.number = l.account_no
      LEFT JOIN core.party p ON p.id = l.party_id
     WHERE (journal_lines.journal IS NULL OR e.journal_code = journal_lines.journal)
       AND (date_from IS NULL OR e.entry_date >= date_from)
       AND (date_to IS NULL OR e.entry_date <= date_to)
       -- F3.21 (a number or its prefix)
       AND (account IS NULL OR left(l.account_no, length(account)) = account)
       AND (journal_lines.party IS NULL OR strpos(lower(p.name), lower(journal_lines.party)) > 0)
       AND (status IS NULL OR (status = 'reversed') = EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id))
       -- F3.21 (the line's amount: its one side above 0, C7.8)
       AND (amount_from IS NULL OR greatest(l.debit, l.credit) >= amount_from)
       AND (amount_to IS NULL OR greatest(l.debit, l.credit) <= amount_to)
       AND (search IS NULL OR strpos(lower(e.label), lower(search)) > 0 OR strpos(lower(coalesce(l.label, '')), lower(search)) > 0
            OR strpos(lower(e.piece_ref), lower(search)) > 0 OR strpos(lower(coalesce(e.ref, '')), lower(search)) > 0)
       -- F3.3 (after the last line of the page before: older entries, or the same entry's next lines)
       AND (after IS NULL OR (e.entry_date, e.id) < (v_date, v_entry) OR (e.entry_date = v_date AND e.id = v_entry AND l.line_no > v_line))
     ORDER BY e.entry_date DESC, e.id DESC, l.line_no
     LIMIT 51)
  SELECT json_agg(json_build_object(
           'key', 'l' || x.line_id, 'entry_id', x.entry_id, 'entry_key', 'e' || x.entry_id, 'ref', x.ref,
           'journal', x.journal_code, 'date', x.entry_date, 'label', x.label, 'piece_ref', x.piece_ref,
           'account_no', x.account_no, 'account', x.account, 'party', x.party, 'line_label', x.line_label,
           'debit', round(x.debit, 2)::text, 'credit', round(x.credit, 2)::text, 'reversed', x.reversed)
           ORDER BY x.entry_date DESC, x.entry_id DESC, x.line_no) FILTER (WHERE x.n <= 50),
         count(*),
         -- F3.3 (the key of the 50th line, when a 51st follows)
         max(format('%s.%s.%s', x.entry_date, x.entry_id, x.line_no)) FILTER (WHERE x.n = 50)
    INTO v_rows, v_n, v_next
    FROM (SELECT page.*, row_number() OVER (ORDER BY entry_date DESC, entry_id DESC, line_no) AS n FROM page) x;
  RETURN json_build_object('lines', coalesce(v_rows, '[]'), 'next', CASE WHEN v_n > 50 THEN v_next END);
END
$$;

-- F3.22 (one entry as the Journal's panel shows it, in the shape of a row of core.journal_month)
CREATE FUNCTION core.journal_entry(entry_id bigint) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT json_build_object(
           'key', 'e' || x.id, 'kind', 'entry', 'journal', x.journal_code, 'date', x.entry_date, 'number', x.ref,
           'piece_ref', x.piece_ref, 'label', x.label,
           -- F3.19
           'party', (SELECT p.name FROM core.entry_line l JOIN core.party p ON p.id = l.party_id
                      WHERE l.entry_id = x.id ORDER BY l.line_no LIMIT 1),
           'status', x.status, 'receipt', x.document_id IS NOT NULL, 'document', doc.filename,
           'debit', round(x.total_debit, 2)::text, 'credit', round(x.total_credit, 2)::text,
           'balanced', x.total_debit = x.total_credit, 'amount', round(greatest(x.total_debit, x.total_credit), 2)::text,
           'difference', round(x.total_debit - x.total_credit, 2)::text,
           'maker', x.maker, 'checker', x.checker, 'validated_at', x.validated_at, 'checkers', NULL,
           'reversed_by', x.reversed_by_ref, 'reverses', x.reverses_ref, 'reverses_id', ee.reverses_entry_id,
           'draft_id', NULL, 'version', NULL, 'entry_id', x.id, 'reason', NULL,
           -- F3.12 (its reversal waits as a draft, in any month)
           'reversal_waiting', EXISTS (SELECT 1 FROM core.draft_entry d
                                        WHERE d.reverses_entry_id = x.id AND d.status IN ('draft', 'submitted', 'rejected')),
           'lines', (SELECT coalesce(json_agg(json_build_object('account_no', l.account_no, 'account', a.label, 'label', l.label,
                                                                'tax_code', l.tax_code, 'debit', round(l.debit, 2)::text,
                                                                'credit', round(l.credit, 2)::text) ORDER BY l.line_no), '[]')
                       FROM core.entry_line l JOIN core.account a ON a.number = l.account_no WHERE l.entry_id = x.id))
    FROM core.v_entry x
    JOIN core.entry ee ON ee.id = x.id
    LEFT JOIN core.document doc ON doc.id = x.document_id
   WHERE x.id = journal_entry.entry_id;
END;

RESET ROLE;

-- F3.13, G3.3
GRANT EXECUTE ON FUNCTION core.today() TO auditor;

REVOKE EXECUTE ON FUNCTION core.journal_lines(text, date, date, text, text, text, numeric, numeric, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.journal_lines(text, date, date, text, text, text, numeric, numeric, text, text)
  TO accountant, finance_manager, auditor;
REVOKE EXECUTE ON FUNCTION core.journal_entry(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.journal_entry(bigint) TO accountant, finance_manager, auditor;

-- migrate:down
