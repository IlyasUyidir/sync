-- migrate:up

-- The checklist over the months of the year being closed, for Settings: which check held in each month, which tick was given. It reads only.

SET LOCAL ROLE sync_close;

-- F8.32 (as the caller; the year as close.screen() finds it). A closed month passed every check of Sync, and has the ticks it was
-- given; a month that ended and is still open is read as Close reads it (F8.1); one not over yet has nothing.
CREATE FUNCTION close.checklist() RETURNS json
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
DECLARE
  v_y core.fiscal_year;
BEGIN
  SELECT y.* INTO v_y FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id
   ORDER BY p.status <> 'open', CASE WHEN p.status = 'open' THEN p.starts_on END, p.starts_on DESC LIMIT 1;
  IF v_y.id IS NULL THEN
    RETURN json_build_object('year', NULL, 'months', '[]'::json, 'given', '[]'::json);
  END IF;
  RETURN json_build_object(
    'year', json_build_object('label', v_y.label, 'status', v_y.status),
    'months', (SELECT json_agg(json_build_object('starts_on', p.starts_on, 'status', p.status, 'over', p.ends_on < core.today(), 'checks',
                 CASE WHEN p.status = 'open' AND p.ends_on < core.today() THEN
                        (SELECT json_object_agg(t.code, t.ok) FROM (SELECT r.code, bool_and(r.ok) AS ok FROM close.month_track(p.id) r WHERE r.code NOT IN ('month_ended', 'earlier_months') GROUP BY r.code) t)
                      WHEN p.status <> 'open' THEN
                        (SELECT json_object_agg(t.code, t.ok) FROM (SELECT DISTINCT ON (k.item_code) k.item_code AS code, k.state AS ok FROM close.tick k WHERE k.period_id = p.id ORDER BY k.item_code, k.id DESC) t WHERE t.ok)
                 END) ORDER BY p.starts_on)
                 FROM core.period p WHERE p.fiscal_year_id = v_y.id),
    'given', (SELECT coalesce(json_agg(t.code), '[]') FROM (SELECT DISTINCT ON (k.item_code) k.item_code AS code, k.state AS ok FROM close.tick k WHERE k.fiscal_year_id = v_y.id ORDER BY k.item_code, k.id DESC) t WHERE t.ok));
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION close.checklist() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION close.checklist() TO finance_manager;

-- migrate:down
