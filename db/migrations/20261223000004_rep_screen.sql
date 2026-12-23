-- migrate:up

-- The Reports screen: the CPC and the bilan as blocks, one beside the other, and the trial balance, from the year's start to a
-- day, live drafts on demand. Rules: docs/build/features/reports.md (F7.28 to F7.31).

-- C16.2 (the day, the months to choose from, the journals to export)
GRANT EXECUTE ON FUNCTION core.today() TO sync_rep;
GRANT SELECT ON core.journal TO sync_rep;
CREATE POLICY sync_rep_select ON core.journal FOR SELECT TO sync_rep USING (true);
GRANT SELECT ON core.period TO sync_rep;
CREATE POLICY sync_rep_select ON core.period FOR SELECT TO sync_rep USING (true);

SET LOCAL ROLE sync_rep;

-- F7.28 (what each rubric holds on two days, placed by F7.8 and F7.9; the result apart, F7.11)
CREATE FUNCTION rep.placed(year_id int, on_day date, before date, with_drafts boolean)
  RETURNS TABLE (code text, line_code text, side text, label text, sort_order int, account_no text, amount numeric, previous numeric)
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
AS $$
  WITH moves AS (
    SELECT p.account_no, p.party_id, p.entry_date, p.debit - p.credit AS m FROM rep.posted(placed.year_id, placed.on_day, NULL) p
    UNION ALL
    SELECT l.account_no, l.party_id, d.entry_date, l.debit - l.credit
      FROM core.draft_entry d JOIN core.draft_line l ON l.draft_id = d.id JOIN core.fiscal_year y ON y.id = placed.year_id
     WHERE placed.with_drafts AND d.status IN ('draft', 'submitted', 'rejected') AND l.account_no IS NOT NULL AND d.entry_date BETWEEN y.starts_on AND placed.on_day),
  g AS (
    SELECT m.account_no, a.class, a.label, CASE WHEN a.needs_party THEN m.party_id END AS party_id,
           sum(m.m) AS now, coalesce(sum(m.m) FILTER (WHERE m.entry_date <= placed.before), 0) AS then
      FROM moves m JOIN core.account a ON a.number = m.account_no GROUP BY 1, 2, 3, 4),
  -- the same group can stand on one side now and on the other then
  s AS (
    SELECT g.account_no, g.class, g.now AS balance, g.now AS now, 0::numeric AS then FROM g WHERE g.now <> 0
    UNION ALL
    SELECT g.account_no, g.class, g.then, 0, g.then FROM g WHERE g.then <> 0)
  SELECT c.code, ll.line_code, coalesce(ll.side, '?'), ll.label, ll.sort_order, s.account_no,
         sum(CASE WHEN ll.side IN ('actif', 'charge') THEN s.now ELSE -s.now END), sum(CASE WHEN ll.side IN ('actif', 'charge') THEN s.then ELSE -s.then END)
    FROM s
    CROSS JOIN LATERAL (SELECT CASE WHEN s.class IN (6, 7) THEN 'cpc' ELSE 'bilan' END AS code) c
    CROSS JOIN LATERAL (SELECT rep.layout_version(c.code, placed.on_day) AS v) v
    LEFT JOIN LATERAL rep.map_of(c.code, v.v, s.account_no) m ON true
    LEFT JOIN rep.layout_line ll ON ll.layout_code = c.code AND ll.layout_version = v.v AND ll.line_code = CASE WHEN s.balance > 0 THEN m.debit_line ELSE m.credit_line END
   GROUP BY 1, 2, 3, 4, 5, 6
$$;

-- F7.29 (one column of blocks: its rubrics as the layout orders them, the smallest together when there are more than seven)
CREATE FUNCTION rep.blocks(items jsonb) RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  SET search_path = rep, pg_temp
AS $$
  WITH i AS (
    SELECT x ->> 'code' AS code, x ->> 'label' AS label, (x ->> 'sort')::int AS sort, (x ->> 'amount')::numeric AS amount, (x ->> 'previous')::numeric AS previous, x -> 'accounts' AS accounts
      FROM jsonb_array_elements(blocks.items) x WHERE (x ->> 'amount')::numeric <> 0),
  r AS (SELECT i.*, row_number() OVER (ORDER BY abs(i.amount) DESC, i.sort) <= 6 OR (SELECT count(*) FROM i) <= 7 AS own FROM i),
  b AS (
    SELECT r.code, r.label, r.sort, r.amount, r.previous, r.accounts, NULL::bigint AS n FROM r WHERE r.own
    UNION ALL
    SELECT 'others', 'Autres rubriques', 1000000, sum(r.amount), sum(r.previous), (SELECT jsonb_agg(a ORDER BY a ->> 'account_no') FROM r q CROSS JOIN LATERAL jsonb_array_elements(q.accounts) a WHERE NOT q.own), count(*)
      FROM r WHERE NOT r.own HAVING count(*) > 0)
  SELECT coalesce(jsonb_agg(jsonb_build_object('code', b.code, 'label', b.label, 'amount', round(b.amount, 2)::text, 'accounts', b.accounts, 'rubrics', b.n,
           -- a whole percent; none from nothing
           'change', CASE WHEN b.previous <> 0 THEN round((b.amount - b.previous) / abs(b.previous) * 100)::int END) ORDER BY b.sort, b.code), '[]') FROM b
$$;

-- F7.28 to F7.31
CREATE FUNCTION rep.screen_view(as_of date DEFAULT NULL, with_drafts boolean DEFAULT false) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today  date := core.today();
  v_y      core.fiscal_year;
  v_day    date;
  v_before date;
  v_sides  jsonb;
  v_res    record;
  v_gaps   jsonb;
  v_actif  numeric;
  v_passif numeric;
  v_n      bigint;
  v_kept   numeric;
BEGIN
  PERFORM rep.check_reader();
  -- a day given, else today, else the last day of the year before it
  SELECT x.* INTO v_y FROM core.fiscal_year x
   WHERE CASE WHEN screen_view.as_of IS NULL THEN x.starts_on <= v_today ELSE screen_view.as_of BETWEEN x.starts_on AND x.ends_on END ORDER BY x.starts_on DESC LIMIT 1;
  IF v_y.id IS NULL THEN
    IF screen_view.as_of IS NOT NULL THEN
      PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
    END IF;
    RETURN json_build_object('as_of', v_today, 'day', NULL, 'months', '[]'::json);
  END IF;
  v_day := coalesce(screen_view.as_of, least(v_today, v_y.ends_on));
  v_before := (date_trunc('month', v_day) - interval '1 day')::date;
  IF rep.layout_version('bilan', v_day) IS NULL OR rep.layout_version('cpc', v_day) IS NULL THEN
    PERFORM rep.raise('SYNC-REP-03', 'Choose a period with a statement layout');
  END IF;
  WITH p AS MATERIALIZED (SELECT * FROM rep.placed(v_y.id, v_day, v_before, screen_view.with_drafts)),
  l AS (
    SELECT p.side, p.line_code, p.label, p.sort_order, sum(p.amount) AS amount, sum(p.previous) AS previous,
           coalesce(jsonb_agg(jsonb_build_object('account_no', p.account_no, 'label', a.label, 'amount', round(p.amount, 2)::text) ORDER BY p.account_no) FILTER (WHERE p.amount <> 0), '[]') AS accounts
      FROM p JOIN core.account a ON a.number = p.account_no WHERE p.line_code IS NOT NULL GROUP BY 1, 2, 3, 4)
  SELECT (SELECT jsonb_object_agg(s.side, s.items) FROM (SELECT l.side, jsonb_agg(jsonb_build_object('code', l.line_code, 'label', l.label, 'sort', l.sort_order,
             'amount', l.amount, 'previous', l.previous, 'accounts', l.accounts)) AS items FROM l GROUP BY l.side) s),
         (SELECT coalesce(jsonb_agg(jsonb_build_object('account_no', p.account_no, 'label', a.label) ORDER BY p.account_no), '[]')
            FROM p JOIN core.account a ON a.number = p.account_no WHERE p.line_code IS NULL AND p.amount <> 0)
    INTO v_sides, v_gaps;
  SELECT coalesce(sum(x.amount) FILTER (WHERE x.side = 'produit'), 0) AS products, coalesce(sum(x.amount) FILTER (WHERE x.side = 'charge'), 0) AS charges,
         coalesce(sum(CASE x.side WHEN 'produit' THEN x.previous WHEN 'charge' THEN -x.previous END), 0) AS previous,
         coalesce(sum(x.amount) FILTER (WHERE x.side = 'actif'), 0) AS actif, coalesce(sum(x.amount) FILTER (WHERE x.side = 'passif'), 0) AS passif
    INTO v_res
    FROM (SELECT s.key AS side, (i.e ->> 'amount')::numeric AS amount, (i.e ->> 'previous')::numeric AS previous
            FROM jsonb_each(coalesce(v_sides, '{}')) s CROSS JOIN LATERAL jsonb_array_elements(s.value) i(e)) x;
  v_actif := v_res.actif;
  v_passif := v_res.passif + v_res.products - v_res.charges;
  SELECT count(*) INTO v_n FROM core.draft_entry d WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN v_y.starts_on AND v_day;
  -- the month before, alone; a year's first month has none
  IF v_before >= v_y.starts_on THEN
    SELECT coalesce(sum(CASE x.side WHEN 'produit' THEN x.amount WHEN 'charge' THEN -x.amount END), 0)
           - coalesce(sum(CASE x.side WHEN 'produit' THEN x.previous WHEN 'charge' THEN -x.previous END), 0) INTO v_kept
      FROM rep.placed(v_y.id, v_before, (date_trunc('month', v_before) - interval '1 day')::date, screen_view.with_drafts) x WHERE x.code = 'cpc';
  END IF;
  RETURN json_build_object(
    'as_of', v_today, 'day', v_day, 'before', v_before, 'year', json_build_object('id', v_y.id, 'label', v_y.label, 'starts_on', v_y.starts_on, 'ends_on', v_y.ends_on, 'status', v_y.status),
    -- the last day of each month begun, today for the one that runs
    'months', (SELECT json_agg(json_build_object('day', least(x.ends_on, greatest(v_today, x.starts_on)), 'starts_on', x.starts_on) ORDER BY x.starts_on DESC) FROM core.period x WHERE x.starts_on <= v_today),
    'journals', (SELECT json_agg(json_build_object('code', j.code, 'label', j.label, 'bank', CASE WHEN j.kind = 'bank' THEN j.account_no END) ORDER BY j.code) FROM core.journal j),
    'kept', round(v_res.products - v_res.charges - v_res.previous, 2)::text, 'kept_before', round(v_kept, 2)::text,
    'kept_change', CASE WHEN v_kept <> 0 THEN round((v_res.products - v_res.charges - v_res.previous - v_kept) / abs(v_kept) * 100)::int END,
    'drafts', v_n, 'pending', rep.pending(v_y.id, NULL),
    'products', round(v_res.products, 2)::text, 'charges', round(v_res.charges, 2)::text, 'result', round(v_res.products - v_res.charges, 2)::text,
    'loss', v_res.products < v_res.charges, 'result_abs', round(abs(v_res.products - v_res.charges), 2)::text,
    'cpc_total', round(greatest(v_res.products, v_res.charges), 2)::text,
    'result_change', CASE WHEN v_res.previous <> 0 THEN round((v_res.products - v_res.charges - v_res.previous) / abs(v_res.previous) * 100)::int END,
    'assets', round(v_actif, 2)::text, 'liabilities', round(v_passif, 2)::text, 'even', v_actif = v_passif AND v_gaps = '[]', 'gaps', v_gaps,
    'blocks', json_build_object('produit', rep.blocks(coalesce(v_sides -> 'produit', '[]')), 'charge', rep.blocks(coalesce(v_sides -> 'charge', '[]')),
                                'actif', rep.blocks(coalesce(v_sides -> 'actif', '[]')), 'passif', rep.blocks(coalesce(v_sides -> 'passif', '[]'))));
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION rep.placed(int, date, date, boolean), rep.blocks(jsonb), rep.screen_view(date, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION rep.screen_view(date, boolean) TO accountant, finance_manager, auditor;

-- migrate:down
