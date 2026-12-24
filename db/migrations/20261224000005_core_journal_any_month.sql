-- migrate:up

-- The Journal's month is any month, the books' day's when none is asked for; the months a month button offers; and what the
-- panel of an entry says of its seal, its links and its history. Rules: docs/build/features/journal.md.

SET LOCAL ROLE sync_owner;

DROP FUNCTION core.journal_month();

-- F3.1
CREATE FUNCTION core.journal_month(on_date date DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_today date := core.today();
  v_from  date := date_trunc('month', coalesce(journal_month.on_date, v_today))::date;
  v_to    date := (v_from + interval '1 month - 1 day')::date;
  -- F3.1 (the journals in this order)
  v_kinds text[] := ARRAY['purchases', 'sales', 'bank', 'cash', 'general', 'opening'];
BEGIN
  IF NOT isfinite(v_from) THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The date must be a day';
  END IF;
  RETURN (
    WITH
    -- F3.14 (the month's entries, and the drafts not yet posted nor discarded: the month's, and those of other months, F3.23)
    e AS (
      SELECT 'e' || x.id AS key, 'entry' AS kind, x.journal_code, x.entry_date, x.ref AS number, x.piece_ref, x.label,
             x.status, x.document_id, x.maker, x.checker, x.validated_at, x.reversed_by_ref, x.reverses_ref,
             NULL::uuid AS draft_id, NULL::int AS version, NULL::uuid AS created_by, x.number AS seq, NULL::timestamptz AS made,
             false AS from_plugin, NULL::text AS invoice_id, x.id AS entry_id, NULL::text AS reason, ee.reverses_entry_id AS reverses_id, true AS here
        FROM core.v_entry x
        JOIN core.entry ee ON ee.id = x.id
       WHERE x.entry_date BETWEEN v_from AND v_to),
    d AS (
      SELECT 'd' || x.id AS key, 'draft' AS kind, x.journal_code, x.entry_date, NULL::text AS number, x.piece_ref, x.label,
             x.status::text AS status, x.document_id, mk.full_name AS maker, NULL::text AS checker,
             NULL::timestamptz AS validated_at, NULL::text AS reversed_by_ref, o.ref AS reverses_ref,
             x.id AS draft_id, x.version, x.created_by, NULL::int AS seq, x.created_at AS made,
             x.meta <> '{}'::jsonb AS from_plugin, x.meta #>> '{inv,invoice_id}' AS invoice_id, NULL::bigint AS entry_id,
             CASE WHEN x.status = 'rejected' THEN x.reject_reason END AS reason, x.reverses_entry_id AS reverses_id,
             x.entry_date BETWEEN v_from AND v_to AS here
        FROM core.draft_entry x
        LEFT JOIN core.user_directory mk ON mk.id = x.created_by
        LEFT JOIN core.entry o ON o.id = x.reverses_entry_id
       WHERE x.status IN ('draft', 'submitted', 'rejected')),
    r AS (
      SELECT u.*, j.kind AS journal_kind, j.system_only,
             -- F3.18 (a draft from a plugin (an invoice, a bank line, a TVA return) has its receipt there)
             u.document_id IS NOT NULL OR (u.kind = 'draft' AND u.from_plugin) AS receipt,
             doc.filename AS document
        FROM (SELECT * FROM e UNION ALL SELECT * FROM d) u
        JOIN core.journal j ON j.code = u.journal_code
        LEFT JOIN core.document doc ON doc.id = u.document_id),
    -- the lines of each row, read once: their sums, the party of the first line that has one (F3.19), the lines in order
    l AS (
      SELECT 'e' || el.entry_id AS key, el.line_no, el.account_no, el.label, el.tax_code, el.debit, el.credit, el.party_id
        FROM core.entry_line el WHERE el.entry_id IN (SELECT entry_id FROM e)
      UNION ALL
      SELECT 'd' || dl.draft_id, dl.line_no, dl.account_no, dl.label, dl.tax_code, dl.debit, dl.credit, dl.party_id
        FROM core.draft_line dl WHERE dl.draft_id IN (SELECT draft_id FROM d)),
    g AS (
      SELECT l.key, sum(l.debit) AS debit, sum(l.credit) AS credit,
             (array_agg(p.name ORDER BY l.line_no) FILTER (WHERE p.name IS NOT NULL))[1] AS party,
             json_agg(json_build_object('account_no', l.account_no, 'account', a.label, 'label', l.label, 'tax_code', l.tax_code,
                                        'debit', round(l.debit, 2)::text, 'credit', round(l.credit, 2)::text) ORDER BY l.line_no) AS lines
        FROM l
        JOIN core.account a ON a.number = l.account_no
        LEFT JOIN core.party p ON p.id = l.party_id
       GROUP BY l.key),
    shown AS (
      SELECT r.*, g.party, coalesce(g.debit, 0) AS debit, coalesce(g.credit, 0) AS credit, coalesce(g.lines, '[]') AS lines
        FROM r LEFT JOIN g ON g.key = r.key),
    -- F3.1, F3.16 (every count and sum is the month's)
    rows AS (SELECT * FROM shown WHERE shown.here),
    -- R.6 (who may validate a draft: an active finance manager, never its maker)
    fm AS (
      SELECT u.id, u.full_name FROM core.user_directory u WHERE u.role = 'finance_manager' AND u.active),
    -- F3.1 (the active journals; one only for the system (the opening journal) when the month holds its rows)
    jn AS (
      SELECT j.code, j.label, array_position(v_kinds, j.kind) AS pos,
             (SELECT count(*) FROM rows WHERE rows.journal_code = j.code) AS n
        FROM core.journal j
       WHERE j.active AND (NOT j.system_only OR EXISTS (SELECT 1 FROM rows WHERE rows.journal_code = j.code))),
    -- F3.15, F3.23 (the month's rows, and the drafts of other months)
    listed AS (
      SELECT x.here, json_agg(json_build_object(
               'key', x.key, 'kind', x.kind, 'journal', x.journal_code, 'date', x.entry_date,
               'number', x.number, 'piece_ref', x.piece_ref, 'label', x.label, 'party', x.party, 'status', x.status,
               'receipt', x.receipt, 'document', x.document, 'document_id', x.document_id,
               'debit', round(x.debit, 2)::text, 'credit', round(x.credit, 2)::text, 'balanced', x.debit = x.credit,
               -- F3.14 (the side a row is drawn and listed by), C7.9 (a draft's difference, as core.v_draft gives it)
               'amount', round(greatest(x.debit, x.credit), 2)::text, 'difference', round(x.debit - x.credit, 2)::text,
               'maker', x.maker, 'checker', x.checker, 'validated_at', x.validated_at,
               -- F3.18
               'checkers', CASE WHEN x.kind = 'draft' THEN (
                 SELECT coalesce(json_agg(fm.full_name ORDER BY fm.full_name), '[]') FROM fm WHERE fm.id IS DISTINCT FROM x.created_by) END,
               'reversed_by', x.reversed_by_ref, 'reverses', x.reverses_ref, 'reverses_id', x.reverses_id,
               'maker_id', x.created_by, 'draft_id', x.draft_id, 'version', x.version, 'entry_id', x.entry_id,
               -- F3.18 (a draft sent back: the reason it was sent back with)
               'reason', x.reason,
               -- F3.26 (the invoice a draft is of, whose lines are changed there)
               'invoice_id', x.invoice_id,
               'lines', x.lines)
             ORDER BY x.entry_date, array_position(v_kinds, x.journal_kind), x.journal_code, x.kind DESC, x.seq, x.made, x.key) AS list
        FROM shown x GROUP BY x.here)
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
      'rows', coalesce((SELECT listed.list FROM listed WHERE listed.here), '[]'),
      'others', coalesce((SELECT listed.list FROM listed WHERE NOT listed.here), '[]')));
END
$$;

-- F3.22 (as a row of the month)
CREATE OR REPLACE FUNCTION core.journal_entry(entry_id bigint) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT json_build_object(
           'key', 'e' || x.id, 'kind', 'entry', 'journal', x.journal_code, 'date', x.entry_date, 'number', x.ref,
           'piece_ref', x.piece_ref, 'label', x.label,
           -- F3.19
           'party', (SELECT p.name FROM core.entry_line l JOIN core.party p ON p.id = l.party_id
                      WHERE l.entry_id = x.id ORDER BY l.line_no LIMIT 1),
           'status', x.status, 'receipt', x.document_id IS NOT NULL, 'document', doc.filename, 'document_id', x.document_id,
           'debit', round(x.total_debit, 2)::text, 'credit', round(x.total_credit, 2)::text,
           'balanced', x.total_debit = x.total_credit, 'amount', round(greatest(x.total_debit, x.total_credit), 2)::text,
           'difference', round(x.total_debit - x.total_credit, 2)::text,
           'maker', x.maker, 'checker', x.checker, 'validated_at', x.validated_at, 'checkers', NULL,
           'reversed_by', x.reversed_by_ref, 'reverses', x.reverses_ref, 'reverses_id', ee.reverses_entry_id,
           'maker_id', NULL, 'draft_id', NULL, 'version', NULL, 'entry_id', x.id, 'reason', NULL, 'invoice_id', NULL,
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

-- F3.27 (the months of the fiscal years up to the books' day, the latest first)
CREATE FUNCTION core.months() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT coalesce(json_agg(p.starts_on ORDER BY p.starts_on DESC), '[]') FROM core.period p WHERE p.starts_on <= core.today();
END;

-- F3.28 (as the caller)
CREATE FUNCTION core.entry_story(entry_id bigint) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT json_build_object(
           'entry_id', e.id, 'ref', e.ref, 'document_id', e.document_id,
           'maker', mk.full_name, 'made_at', d.created_at, 'checker', ck.full_name, 'validated_at', e.validated_at,
           'seal', (SELECT json_build_object('id', s.id, 'hash', encode(s.hash, 'hex')) FROM core.entry_seal s WHERE s.entry_id = e.id),
           'invoice_id', e.meta #>> '{inv,invoice_id}')
    FROM core.entry e
    LEFT JOIN core.draft_entry d ON d.id = e.draft_id
    LEFT JOIN core.user_directory mk ON mk.id = e.created_by
    LEFT JOIN core.user_directory ck ON ck.id = e.validated_by
   WHERE e.id = entry_story.entry_id;
END;

-- F3.28, R.36
CREATE FUNCTION core.entry_audit(entry_id bigint) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT coalesce(json_agg(json_build_object('id', a.id, 'at', a.at, 'action', a.action, 'user', u.full_name, 'reason', a.reason) ORDER BY a.id), '[]')
    FROM core.audit_log a LEFT JOIN core.user_directory u ON u.id = a.user_id
   WHERE (a.object_type = 'entry' AND a.object_id = entry_audit.entry_id::text)
      OR (a.object_type = 'draft_entry' AND a.object_id = (SELECT e.draft_id::text FROM core.entry e WHERE e.id = entry_audit.entry_id));
END;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION core.journal_month(date), core.months(), core.entry_story(bigint), core.entry_audit(bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.journal_month(date), core.months(), core.entry_story(bigint) TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION core.entry_audit(bigint) TO auditor;

-- migrate:down
