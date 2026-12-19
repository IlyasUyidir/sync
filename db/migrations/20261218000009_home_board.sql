-- migrate:up

-- Home's board: what is out of sync, for the Home screen of the mockup. Rules: docs/build/features/home.md (F9.14 to F9.22).
-- Runs with the caller's rights like the other home functions (F9.8); reads only what C16.12 lets home read.

SET LOCAL ROLE sync_home;

CREATE FUNCTION home.board() RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = home, pg_temp
AS $$
DECLARE
  v_me     json := core.whoami();
  v_role   text := v_me ->> 'role';
  v_today  date;
  v_month  date;
  v_drafts json;
  v_bank   json;
  v_inbox  json;
  v_late   json;
  v_close  json;
  v_tva    json;
  v_latest json;
BEGIN
  -- F9.8
  IF v_role IS DISTINCT FROM 'accountant' AND v_role IS DISTINCT FROM 'finance_manager' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  v_today := core.today();
  v_month := date_trunc('month', v_today)::date;

  -- F9.15 (the caller's to-do, in its order)
  WITH t AS (
    SELECT t.ordinality AS n, t.* FROM home.todo() WITH ORDINALITY t WHERE t.list <> 'to_close'),
  r AS (
    SELECT t.n, t.list, t.draft_id, t.piece_ref, t.label, t.maker_name, x.document_id IS NOT NULL AS document,
           (SELECT coalesce(sum(l.debit), 0) FROM core.draft_line l WHERE l.draft_id = t.draft_id) AS amount
      FROM t JOIN core.draft_entry x ON x.id = t.draft_id)
  SELECT json_build_object(
           'count', (SELECT count(*) FROM r),
           'total', (SELECT coalesce(sum(r.amount), 0) FROM r),
           'makers', (SELECT coalesce(json_agg(m.maker_name ORDER BY m.first), '[]')
                        FROM (SELECT r.maker_name, min(r.n) AS first FROM r GROUP BY r.maker_name) m),
           'in_month', (SELECT count(*) FROM core.draft_entry x
                         WHERE x.status IN ('draft', 'submitted', 'rejected')
                           AND x.entry_date BETWEEN v_month AND (v_month + interval '1 month - 1 day')::date),
           'rows', (SELECT coalesce(json_agg(json_build_object(
                      'draft_id', r.draft_id, 'status', r.list, 'piece_ref', r.piece_ref, 'label', r.label,
                      'amount', r.amount, 'document', r.document, 'maker_name', r.maker_name) ORDER BY r.n), '[]') FROM r))
    INTO v_drafts;

  -- F9.16 (each active account with a statement, while a fiscal year holds today)
  WITH a AS (
    SELECT b.account_no, r.*
      FROM bank.account b
      CROSS JOIN LATERAL bank.reconciliation(b.account_no, v_today, NULL) r
     WHERE b.active
       AND EXISTS (SELECT 1 FROM core.fiscal_year y WHERE v_today BETWEEN y.starts_on AND y.ends_on)),
  r AS (
    SELECT a.account_no, 1 AS side_order, 'statement' AS side, (s ->> 'op_date')::date AS on_date, s ->> 'label' AS label,
           (s ->> 'amount')::numeric AS amount, (s ->> 'statement_line_id')::bigint AS id
      FROM a, jsonb_array_elements(a.unmatched_statement) s
    UNION ALL
    SELECT a.account_no, 2, 'ledger', (s ->> 'entry_date')::date, s ->> 'label', (s ->> 'amount')::numeric,
           (s ->> 'entry_line_id')::bigint
      FROM a, jsonb_array_elements(a.unmatched_ledger) s)
  SELECT json_build_object(
           'statement', (SELECT coalesce(sum(a.statement_balance), 0) FROM a),
           'ledger', (SELECT coalesce(sum(a.ledger_balance), 0) FROM a),
           'gap', (SELECT coalesce(sum(a.statement_balance - a.ledger_balance), 0) FROM a),
           'open', (SELECT count(*) FROM r),
           'rows', (SELECT coalesce(json_agg(json_build_object(
                      'account_no', r.account_no, 'side', r.side, 'date', r.on_date, 'label', r.label, 'amount', r.amount)
                      ORDER BY r.account_no, r.side_order, r.on_date, r.id), '[]') FROM r))
    INTO v_bank;

  -- F9.17
  SELECT json_build_object(
           'count', count(*),
           'rows', coalesce(json_agg(json_build_object(
                     'document_id', i.document_id, 'filename', i.filename, 'received_at', i.received_at,
                     'received_by_name', i.received_by_name) ORDER BY i.received_at, i.document_id), '[]'))
    INTO v_inbox
    FROM inbox.v_item i
   WHERE i.state = 'new';

  -- F9.18
  SELECT json_build_object(
           'count', count(*),
           'total', coalesce(sum(v.open_amount), 0),
           'customers', count(DISTINCT v.party_id),
           'max_days', max(v.days_late),
           'rows', coalesce(json_agg(json_build_object(
                     'invoice_id', v.id, 'number', v.number, 'party_name', p.name, 'days_late', v.days_late,
                     'amount', v.open_amount) ORDER BY v.days_late DESC, v.number), '[]'))
    INTO v_late
    FROM inv.v_invoice v JOIN core.party p ON p.id = v.party_id
   WHERE v.kind = 'sale' AND v.status = 'overdue';

  -- F9.19 (the month holding today)
  SELECT json_build_object(
           'period_id', p.id, 'starts_on', p.starts_on, 'ends_on', p.ends_on, 'status', p.status,
           'drafts', s.drafts, 'bank', s.bank, 'tva', s.tva, 'checklist', s.checklist,
           'done', s.drafts::int + s.bank::int + s.tva::int + s.checklist::int)
    INTO v_close
    FROM core.period p
    CROSS JOIN LATERAL (
      SELECT coalesce(bool_and(m.ok) FILTER (WHERE m.code = 'drafts'), true) AS drafts,
             coalesce(bool_and(m.ok) FILTER (WHERE m.code = 'bank_matched'), true) AS bank,
             coalesce(bool_and(m.ok) FILTER (WHERE m.code = 'tva_filed'), true) AS tva,
             coalesce(bool_and(m.ok) FILTER (WHERE m.kind = 'item'), true) AS checklist
        FROM close.month_track(p.id) m) s
   WHERE v_today BETWEEN p.starts_on AND p.ends_on;

  -- F9.20
  SELECT json_build_object(
           'period_from', d.period_from, 'period_to', d.period_to, 'deadline', d.deadline, 'days_left', d.days_left,
           'alert', d.alert, 'return_id', d.return_id,
           'collected', r.collected, 'deductible', r.deductible_goods + r.deductible_assets, 'due', r.due)
    INTO v_tva
    FROM tva.next_deadline() d
    LEFT JOIN tva.returns() r ON r.id = d.return_id
   LIMIT 1;

  -- F9.21
  WITH e AS (
    SELECT 'validated' AS kind, x.validated_at AS at, x.validated_by AS user_id, x.piece_ref, x.label, 1 AS k, x.id::text AS id
      FROM core.entry x WHERE x.validated_at IS NOT NULL
    UNION ALL
    SELECT 'drafted', x.created_at, x.created_by, x.piece_ref, x.label, 2, x.id::text
      FROM core.draft_entry x
    UNION ALL
    SELECT 'rejected', x.rejected_at, x.rejected_by, x.piece_ref, x.label, 3, x.id::text
      FROM core.draft_entry x WHERE x.rejected_at IS NOT NULL),
  top AS (SELECT * FROM e ORDER BY e.at DESC, e.k, e.id LIMIT 3)
  SELECT coalesce(json_agg(json_build_object(
           'kind', top.kind, 'at', top.at, 'user_id', top.user_id, 'user_name', u.full_name,
           'piece_ref', top.piece_ref, 'label', top.label) ORDER BY top.at DESC, top.k, top.id), '[]')
    INTO v_latest
    FROM top LEFT JOIN core.user_directory u ON u.id = top.user_id;

  -- F9.22
  RETURN json_build_object('as_of', v_today, 'drafts', v_drafts, 'bank', v_bank, 'inbox', v_inbox, 'late', v_late,
                           'close', v_close, 'tva', v_tva, 'latest', v_latest);
END
$$;

-- F9.8
ALTER FUNCTION home.board() SET default_transaction_isolation = 'repeatable read';
REVOKE EXECUTE ON FUNCTION home.board() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION home.board() TO accountant, finance_manager;

RESET ROLE;

-- migrate:down
