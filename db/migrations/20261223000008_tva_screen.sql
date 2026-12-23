-- migrate:up

-- The TVA screen: the periods, one return with where its figures come from, and what it still waits for.
-- Rules: docs/build/features/tva.md (F6.65 to F6.67).

SET LOCAL ROLE sync_tva;

-- F6.65 (the live or posted draft of a return, of one kind: has_draft's, F6.47, F6.56)
CREATE FUNCTION tva.draft_json(return_id uuid, kind text) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
AS $$
  SELECT json_build_object('id', d.id, 'version', d.version, 'status', d.status, 'date', d.entry_date, 'mine', d.created_by = (SELECT m.user_id FROM core.me() m),
                           'maker', (SELECT u.full_name FROM core.user_directory u WHERE u.id = d.created_by), 'reason', CASE WHEN d.status = 'rejected' THEN d.reject_reason END,
                           'entry_id', d.posted_entry_id, 'ref', (SELECT e.ref FROM core.entry e WHERE e.id = d.posted_entry_id))
    FROM core.draft_entry d
   WHERE d.meta -> 'tva' ->> 'return_id' = draft_json.return_id::text AND d.meta -> 'tva' ->> 'kind' = draft_json.kind
     AND (d.status IN ('draft', 'submitted', 'rejected') OR (d.status = 'posted' AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = d.posted_entry_id)))
   ORDER BY d.created_at DESC LIMIT 1
$$;

-- F6.65 to F6.67
CREATE FUNCTION tva.screen(period date DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today date := core.today();
  v_next  record;
  v_last  tva.return;
  v_p     record;
  v_r     record;
  v_f     record;
  v_ok    boolean;
BEGIN
  PERFORM tva.check_reader();
  SELECT x.* INTO v_last FROM tva.return x ORDER BY x.period_to DESC LIMIT 1;
  -- F6.28 (the period after the latest return, or the one that ended last)
  SELECT x.* INTO v_next FROM tva.period_of(coalesce(v_last.period_to + 1, (date_trunc('month', v_today) - interval '1 day')::date)) x;
  -- F6.49 (what is due first)
  IF screen.period IS NULL THEN
    SELECT x.period_from, x.period_to INTO v_p FROM tva.next_deadline() x;
  ELSE
    SELECT x.period_from, x.period_to INTO v_p FROM tva.period_of(screen.period) x;
  END IF;
  SELECT x.* INTO v_r FROM tva.returns() x WHERE x.period_from = v_p.period_from;
  IF v_r.id IS NULL AND v_p.period_from <> v_next.period_from THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No return of this period';
  END IF;
  v_ok := v_r.id IS NOT NULL AND tva.is_validated(v_r.id);
  IF v_r.id IS NULL THEN
    SELECT x.* INTO v_f FROM tva.figures(v_p.period_from, v_p.period_to) x;
  ELSE
    v_f := v_r;
  END IF;
  RETURN (
    WITH i AS MATERIALIZED (
      SELECT x.section, x.tax_code, x.item_date, x.base, x.tax, x.refused_tax, x.late, x.status, x.entry_id, x.payment_entry_id, x.party_id FROM tva.items(v_r.id) x WHERE v_r.id IS NOT NULL
      UNION ALL
      SELECT x.section, x.tax_code, x.item_date, x.base, x.tax, x.refused_tax, x.late, x.status, x.entry_id, x.payment_entry_id, x.party_id FROM tva.return_candidates(v_p.period_from, v_p.period_to) x WHERE v_r.id IS NULL),
    n AS (
      SELECT i.*, e.ref, e.entry_date, e.label, p.name AS party, pe.ref AS payment_ref, pe.entry_date AS payment_date,
             row_number() OVER (ORDER BY i.status <> 'counted' DESC, i.item_date, i.entry_id, i.section, i.tax_code) AS n
        FROM i LEFT JOIN core.entry e ON e.id = i.entry_id LEFT JOIN core.entry pe ON pe.id = i.payment_entry_id LEFT JOIN core.party p ON p.id = i.party_id)
    SELECT json_build_object(
      'as_of', v_today, 'regime', tva.regime_on(v_p.period_to), 'periodicity', tva.periodicity_on(v_p.period_to),
      'periods', (SELECT json_agg(x.j ORDER BY x.f DESC) FROM (
          SELECT r.period_from AS f, json_build_object('period_from', r.period_from, 'period_to', r.period_to, 'status', r.status, 'deadline', r.deadline, 'late', r.late,
                                                       'due', round(r.due, 2)::text, 'new_credit', round(r.new_credit, 2)::text) AS j FROM tva.returns() r
          UNION ALL
          SELECT v_next.period_from, json_build_object('period_from', v_next.period_from, 'period_to', v_next.period_to, 'status', CASE WHEN v_next.period_to < v_today THEN 'to_prepare' ELSE 'running' END,
                                                       'deadline', tva.deadline(v_next.period_to), 'late', tva.deadline(v_next.period_to) < v_today, 'due', NULL, 'new_credit', NULL)) x),
      'period_from', v_p.period_from, 'period_to', v_p.period_to, 'id', v_r.id, 'status', coalesce(v_r.status, CASE WHEN v_p.period_to < v_today THEN 'to_prepare' ELSE 'running' END), 'validated', v_ok,
      'deadline', tva.deadline(v_p.period_to), 'days_left', tva.deadline(v_p.period_to) - v_today, 'late', coalesce(v_r.late, tva.deadline(v_p.period_to) < v_today),
      -- F6.28 (the one before waits)
      'waits_for', CASE WHEN v_r.id IS NULL AND v_last.id IS NOT NULL AND NOT tva.is_validated(v_last.id) THEN v_last.period_from END,
      'collected', round(v_f.collected, 2)::text, 'deductible_goods', round(v_f.deductible_goods, 2)::text, 'deductible_assets', round(v_f.deductible_assets, 2)::text,
      'credit_in', round(v_f.credit_in, 2)::text, 'due', round(v_f.due, 2)::text, 'new_credit', round(v_f.new_credit, 2)::text,
      'refused', (SELECT round(coalesce(sum(i.refused_tax), 0), 2)::text FROM i WHERE i.status = 'counted'),
      'sections', (SELECT coalesce(json_agg(json_build_object('section', s.section, 'code', s.tax_code, 'label', c.label, 'base', round(s.base, 2)::text, 'tax', round(s.tax, 2)::text, 'refused', round(s.refused, 2)::text)
                                            ORDER BY s.section, s.tax_code), '[]')
                     FROM (SELECT i.section, i.tax_code, sum(i.base) AS base, sum(i.tax) AS tax, sum(i.refused_tax) AS refused FROM i WHERE i.status = 'counted' GROUP BY 1, 2) s JOIN core.tva_code c ON c.code = s.tax_code),
      'items', (SELECT coalesce(json_agg(json_build_object('section', n.section, 'code', n.tax_code, 'date', n.item_date, 'base', round(n.base, 2)::text, 'tax', round(n.tax, 2)::text, 'refused', round(n.refused_tax, 2)::text,
                                                           'late', n.late, 'status', n.status, 'entry_id', n.entry_id, 'ref', n.ref, 'entry_date', n.entry_date, 'label', n.label, 'party', n.party,
                                                           'payment_entry_id', n.payment_entry_id, 'payment_ref', n.payment_ref, 'payment_date', n.payment_date) ORDER BY n.n), '[]') FROM n WHERE n.n <= 1000),
      'items_more', (SELECT greatest(count(*) - 1000, 0) FROM n),
      -- F6.30
      'unmatched', CASE WHEN v_ok THEN '[]'::jsonb ELSE tva.unmatched_payments(v_p.period_from, v_p.period_to) END,
      'settlement', tva.draft_json(v_r.id, 'settlement'), 'payment', tva.draft_json(v_r.id, 'payment'), 'nonded', tva.draft_json(v_r.id, 'nonded'),
      'filed_on', v_r.filed_on, 'receipt', v_r.receipt_ref, 'paid', round(v_r.paid, 2)::text, 'paid_on', v_r.paid_on,
      'journals', (SELECT coalesce(json_agg(json_build_object('code', j.code, 'label', j.label) ORDER BY j.kind, j.code), '[]') FROM core.journal j WHERE j.kind IN ('bank', 'cash') AND j.active)));
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION tva.draft_json(uuid, text), tva.screen(date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tva.screen(date) TO accountant, finance_manager, auditor;

-- migrate:down
