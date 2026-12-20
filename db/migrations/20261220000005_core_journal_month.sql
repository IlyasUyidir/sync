-- migrate:up

-- The Journal screen's month: its journals, its entries and drafts with their lines, as the caller may read them.
-- Rules: docs/build/features/journal.md (F3.1, F3.14 to F3.19). Runs with the caller's rights: row security decides.

SET LOCAL ROLE sync_owner;

CREATE FUNCTION core.journal_month() RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_today date := core.today();
  v_from  date := date_trunc('month', v_today)::date;
  v_to    date := (date_trunc('month', v_today) + interval '1 month - 1 day')::date;
  -- F3.1 (the journals in this order)
  v_kinds text[] := ARRAY['purchases', 'sales', 'bank', 'cash', 'general', 'opening'];
BEGIN
  RETURN (
    WITH
    -- F3.14 (the month's entries, and its drafts not yet posted nor discarded)
    e AS (
      SELECT 'e' || x.id AS key, 'entry' AS kind, x.journal_code, x.entry_date, x.ref AS number, x.piece_ref, x.label,
             x.status, x.document_id, x.maker, x.checker, x.validated_at, x.reversed_by_ref, x.reverses_ref,
             NULL::uuid AS draft_id, NULL::int AS version, NULL::uuid AS created_by, x.number AS seq, NULL::timestamptz AS made,
             false AS from_plugin, x.id AS entry_id
        FROM core.v_entry x
       WHERE x.entry_date BETWEEN v_from AND v_to),
    d AS (
      SELECT 'd' || x.id AS key, 'draft' AS kind, x.journal_code, x.entry_date, NULL::text AS number, x.piece_ref, x.label,
             x.status::text AS status, x.document_id, mk.full_name AS maker, NULL::text AS checker,
             NULL::timestamptz AS validated_at, NULL::text AS reversed_by_ref, o.ref AS reverses_ref,
             x.id AS draft_id, x.version, x.created_by, NULL::int AS seq, x.created_at AS made,
             x.meta <> '{}'::jsonb AS from_plugin, NULL::bigint AS entry_id
        FROM core.draft_entry x
        LEFT JOIN core.user_directory mk ON mk.id = x.created_by
        LEFT JOIN core.entry o ON o.id = x.reverses_entry_id
       WHERE x.entry_date BETWEEN v_from AND v_to AND x.status IN ('draft', 'submitted', 'rejected')),
    r AS (
      SELECT u.*, j.kind AS journal_kind, j.system_only,
             -- F3.18 (a draft from a plugin (an invoice, a bank line, a TVA return) has its receipt there)
             u.document_id IS NOT NULL OR (u.kind = 'draft' AND u.from_plugin) AS receipt,
             doc.filename AS document
        FROM (SELECT * FROM e UNION ALL SELECT * FROM d) u
        JOIN core.journal j ON j.code = u.journal_code
        LEFT JOIN core.document doc ON doc.id = u.document_id),
    -- the lines of each row, with the accounts' labels; F3.19: the party of its first line that has one
    l AS (
      SELECT 'e' || el.entry_id AS key, el.line_no, el.account_no, el.label, el.tax_code, el.debit, el.credit, el.party_id
        FROM core.entry_line el WHERE el.entry_id IN (SELECT entry_id FROM e)
      UNION ALL
      SELECT 'd' || dl.draft_id, dl.line_no, dl.account_no, dl.label, dl.tax_code, dl.debit, dl.credit, dl.party_id
        FROM core.draft_line dl WHERE dl.draft_id IN (SELECT draft_id FROM d)),
    rows AS (
      SELECT r.*,
             (SELECT p.name FROM l JOIN core.party p ON p.id = l.party_id WHERE l.key = r.key ORDER BY l.line_no LIMIT 1) AS party,
             (SELECT coalesce(sum(l.debit), 0) FROM l WHERE l.key = r.key) AS debit,
             (SELECT coalesce(sum(l.credit), 0) FROM l WHERE l.key = r.key) AS credit
        FROM r),
    -- F3.1 (the active journals; one only for the system (the opening journal) when the month holds its rows)
    jn AS (
      SELECT j.code, j.label, array_position(v_kinds, j.kind) AS pos,
             (SELECT count(*) FROM rows WHERE rows.journal_code = j.code) AS n
        FROM core.journal j
       WHERE j.active AND (NOT j.system_only OR EXISTS (SELECT 1 FROM rows WHERE rows.journal_code = j.code)))
    SELECT json_build_object(
      'as_of', v_today, 'from', v_from, 'to', v_to,
      'journals', (SELECT coalesce(json_agg(json_build_object('code', jn.code, 'label', jn.label, 'count', jn.n)
                                             ORDER BY jn.pos, jn.code), '[]') FROM jn),
      -- F3.16 (the month's debit and credit, entries and drafts together)
      'count', (SELECT count(*) FROM rows),
      'drafts', (SELECT count(*) FROM rows WHERE rows.kind = 'draft'),
      'debit', (SELECT round(coalesce(sum(rows.debit), 0), 2)::text FROM rows),
      'credit', (SELECT round(coalesce(sum(rows.credit), 0), 2)::text FROM rows),
      'balanced', (SELECT coalesce(sum(rows.debit), 0) = coalesce(sum(rows.credit), 0) FROM rows),
      -- F3.15
      'rows', (SELECT coalesce(json_agg(json_build_object(
                  'key', x.key, 'kind', x.kind, 'journal', x.journal_code, 'date', x.entry_date,
                  'number', x.number, 'piece_ref', x.piece_ref, 'label', x.label, 'party', x.party, 'status', x.status,
                  'receipt', x.receipt, 'document', x.document,
                  'debit', round(x.debit, 2)::text, 'credit', round(x.credit, 2)::text, 'balanced', x.debit = x.credit,
                  'maker', x.maker, 'checker', x.checker, 'validated_at', x.validated_at,
                  -- F3.18 (who may validate a draft (R.6: a finance manager, never its maker))
                  'checkers', CASE WHEN x.kind = 'draft' THEN (
                    SELECT coalesce(json_agg(u.full_name ORDER BY u.full_name), '[]') FROM core.user_directory u
                     WHERE u.role = 'finance_manager' AND u.active AND u.id IS DISTINCT FROM x.created_by) END,
                  'reversed_by', x.reversed_by_ref, 'reverses', x.reverses_ref,
                  'draft_id', x.draft_id, 'version', x.version,
                  'lines', (SELECT coalesce(json_agg(json_build_object(
                              'account_no', l.account_no, 'account', a.label, 'label', l.label, 'tax_code', l.tax_code,
                              'debit', round(l.debit, 2)::text, 'credit', round(l.credit, 2)::text) ORDER BY l.line_no), '[]')
                              FROM l JOIN core.account a ON a.number = l.account_no WHERE l.key = x.key))
                ORDER BY x.entry_date, array_position(v_kinds, x.journal_kind), x.journal_code, x.kind DESC, x.seq, x.made, x.key),
                '[]') FROM rows x)));
END
$$;

-- F3.13 (the book's readers; not the sysadmin (R.38))
REVOKE EXECUTE ON FUNCTION core.journal_month() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.journal_month() TO accountant, finance_manager, auditor;

RESET ROLE;

-- migrate:down
