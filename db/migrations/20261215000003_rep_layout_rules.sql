-- migrate:up

-- Reports layouts: a supplier account in credit goes to the suppliers line, no map for an account the CGNC does not
-- have (3945), map rows that can only name rubrics, and a refusal that names a missing grand total instead of
-- computing a difference without it. Rules: docs/build/features/reports.md.

-- ---------------------------------------------------------------- layouts (P3.7, P3.10)

-- The foreign key checks lock the rows they reference as the tables' owner, which F7.7 left without UPDATE.
GRANT UPDATE ON rep.layout_line TO sync_rep;

-- F7.9 (341 in credit is owed to suppliers, like 441: CGNC class 3 credit balances go to their class 4 line)
UPDATE rep.layout_map SET credit_line = 'P_FRS'
 WHERE layout_code = 'bilan' AND layout_version = 1 AND account_prefix = '341';

-- F7.8 (394 has 3941, 3942, 3943, 3946 and 3948; an account outside the CGNC is a mapping gap, not État)
DELETE FROM rep.layout_map WHERE layout_code = 'bilan' AND layout_version = 1 AND account_prefix = '3945';

-- F7.8 (a map row names rubrics of its own layout version, never a total; a mapped rubric cannot become a total)
ALTER TABLE rep.layout_line ADD UNIQUE (layout_code, layout_version, line_code, kind);
ALTER TABLE rep.layout_map
  ADD COLUMN line_kind text NOT NULL GENERATED ALWAYS AS ('rubric') STORED,
  DROP CONSTRAINT layout_map_layout_code_layout_version_debit_line_fkey,
  DROP CONSTRAINT layout_map_layout_code_layout_version_credit_line_fkey,
  ADD FOREIGN KEY (layout_code, layout_version, debit_line, line_kind)
      REFERENCES rep.layout_line (layout_code, layout_version, line_code, kind),
  ADD FOREIGN KEY (layout_code, layout_version, credit_line, line_kind)
      REFERENCES rep.layout_line (layout_code, layout_version, line_code, kind);

-- F7.7
REVOKE UPDATE ON rep.layout_line FROM sync_rep;

SELECT core.audit('rule', 'seed', 'migration', 'rep_layout_rules',
                  NULL, jsonb_build_object('lines', (SELECT count(*) FROM rep.layout_line),
                                           'maps', (SELECT count(*) FROM rep.layout_map)),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');

-- ---------------------------------------------------------------- rep

SET LOCAL ROLE sync_rep;

-- F7.23, F7.6, F7.13, C16.20 (run by core.export_log as sync_engine, at the stamp's seal and period, after core checked it)
CREATE OR REPLACE FUNCTION rep.export_check(kind text, params jsonb, upto_seal bigint) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
DECLARE
  v_y    core.fiscal_year;
  v_end  date := (export_check.params ->> 'date_to')::date;
  v_gaps text;
  v_diff numeric;
  v_miss text;
BEGIN
  PERFORM core.me();
  IF export_check.kind NOT IN ('cpc', 'bilan', 'inventory_book') THEN
    RETURN;
  END IF;
  SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = (export_check.params ->> 'year_id')::int;
  IF v_y.id IS NULL OR v_end NOT BETWEEN v_y.starts_on AND v_y.ends_on THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
  IF rep.layout_version('cpc', v_end) IS NULL OR rep.layout_version('bilan', v_end) IS NULL THEN
    PERFORM rep.raise('SYNC-REP-03', 'Choose a period with a statement layout');
  END IF;
  -- F7.6 (status and the year's last seal read in one statement, after the stamp's seal was taken)
  IF export_check.kind = 'inventory_book' AND NOT (
       SELECT y.status = 'closed' AND coalesce(max(s.id), 0) <= export_check.upto_seal
         FROM core.fiscal_year y LEFT JOIN core.entry e ON e.fiscal_year_id = y.id LEFT JOIN core.entry_seal s ON s.entry_id = e.id
        WHERE y.id = v_y.id GROUP BY y.status) THEN
    PERFORM rep.raise('SYNC-REP-04', 'Close the year before exporting the inventory book');
  END IF;
  -- F7.13 (the gaps; then a grand total the layout lacks, or else the difference between the two)
  IF rep.valid(v_y.id, v_end, export_check.upto_seal) IS NOT TRUE THEN
    SELECT string_agg(g.account_no || coalesce(' ' || pa.name, '') || ' ' || core.fmt_amount(g.balance), ', ') INTO v_gaps
      FROM rep.gaps(v_y.id, v_end, export_check.upto_seal) g LEFT JOIN core.party pa ON pa.id = g.party_id;
    SELECT string_agg(x.code, ', ' ORDER BY x.code) INTO v_miss FROM unnest(ARRAY['A_TG', 'P_TG']) x(code)
     WHERE NOT EXISTS (SELECT 1 FROM rep.layout_line l
                        WHERE l.layout_code = 'bilan' AND l.layout_version = rep.layout_version('bilan', v_end) AND l.line_code = x.code);
    IF v_miss IS NULL THEN
      SELECT sum(CASE s.line_code WHEN 'A_TG' THEN s.net ELSE -s.net END) INTO v_diff
        FROM rep.statement('bilan', v_y.id, v_end, export_check.upto_seal) s WHERE s.line_code IN ('A_TG', 'P_TG');
    END IF;
    PERFORM rep.raise('SYNC-REP-02', 'Bilan doesn''t balance; see the mapping gaps'
                      || coalesce(': ' || v_gaps, '')
                      || coalesce('; the layout lacks ' || v_miss, CASE WHEN v_gaps IS NULL THEN '; difference ' || core.fmt_amount(v_diff) END, ''));
  END IF;
END
$$;

RESET ROLE;

-- migrate:down
