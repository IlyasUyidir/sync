-- migrate:up

-- tva.returns() works out the figures of a return once, not once for each column that reads them. What it returns is unchanged.

SET LOCAL ROLE sync_tva;

-- F6.58, F6.48, F6.4: every return with its figures, status, deadline and `late`.
CREATE OR REPLACE FUNCTION tva.returns()
  RETURNS TABLE (id uuid, period_from date, period_to date, draft_id uuid, collected numeric, deductible_goods numeric,
                 deductible_assets numeric, credit_in numeric, due numeric, new_credit numeric, status text, deadline date,
                 filed_on date, receipt_ref text, paid numeric, paid_on date, late boolean)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_today date := core.today();
BEGIN
  PERFORM tva.check_reader();
  RETURN QUERY
  WITH b AS MATERIALIZED (
    SELECT r.*, tva.is_validated(r.id) AS ok, d.status AS draft_status, f.filed_on, f.receipt_ref, tva.deadline(r.period_to) AS deadline,
           CASE WHEN tva.is_validated(r.id) THEN (SELECT to_jsonb(x) FROM tva.posted_figures(r.id) x)
                ELSE (SELECT to_jsonb(x) FROM tva.figures(r.period_from, r.period_to) x) END AS fig
      FROM tva.return r LEFT JOIN core.draft_entry d ON d.id = r.draft_id LEFT JOIN tva.filing f ON f.return_id = r.id),
  c AS (
    SELECT b.*, (b.fig ->> 'due')::numeric AS due, p.paid, p.paid_on
      FROM b CROSS JOIN LATERAL tva.paid(b.id, (b.fig ->> 'due')::numeric) p)
  SELECT c.id, c.period_from, c.period_to, c.draft_id, (c.fig ->> 'collected')::numeric(14,2), (c.fig ->> 'deductible_goods')::numeric(14,2),
         (c.fig ->> 'deductible_assets')::numeric(14,2), (c.fig ->> 'credit_in')::numeric(14,2), c.due::numeric(14,2),
         (c.fig ->> 'new_credit')::numeric(14,2),
         CASE WHEN NOT c.ok THEN CASE WHEN c.draft_status = 'submitted' THEN 'submitted' ELSE 'preparing' END
              WHEN c.filed_on IS NULL THEN 'validated'
              WHEN c.due > 0 AND c.paid_on IS NOT NULL THEN 'paid'
              ELSE 'filed' END,
         c.deadline, c.filed_on, c.receipt_ref, c.paid, c.paid_on,
         -- F6.48
         coalesce(coalesce(c.filed_on, CASE WHEN v_today > c.deadline THEN v_today END) > c.deadline, false)
           OR (c.due > 0 AND coalesce(coalesce(c.paid_on, CASE WHEN v_today > c.deadline THEN v_today END) > c.deadline, false))
    FROM c ORDER BY c.period_from;
END
$$;

RESET ROLE;

-- migrate:down
