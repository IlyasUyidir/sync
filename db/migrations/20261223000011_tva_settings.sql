-- migrate:up

-- The TVA settings as Settings shows them. Rule: docs/build/features/tva.md (F6.68).

SET LOCAL ROLE sync_tva;

-- F6.68 (as the caller)
CREATE FUNCTION tva.settings() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = tva, pg_temp
AS $$
  SELECT json_build_object(
    'as_of', core.today(),
    'settings', (SELECT coalesce(json_agg(json_build_object('valid_from', s.valid_from, 'regime', s.regime, 'periodicity', s.periodicity, 'option_declared_on', s.option_declared_on) ORDER BY s.valid_from DESC), '[]') FROM tva.setting s),
    'limits', (SELECT coalesce(json_agg(json_build_object('valid_from', l.valid_from, 'per_day', l.per_day::text, 'per_month', l.per_month::text, 'over_limit', l.over_limit) ORDER BY l.valid_from DESC), '[]') FROM tva.cash_limit l),
    'deadlines', (SELECT coalesce(json_agg(json_build_object('valid_from', d.valid_from, 'months_after', d.months_after, 'day_of_month', d.day_of_month) ORDER BY d.valid_from DESC), '[]') FROM tva.deadline_rule d),
    'prefixes', (SELECT coalesce(json_agg(json_build_object('account_prefix', n.account_prefix, 'valid_from', n.valid_from, 'label', n.label) ORDER BY n.account_prefix), '[]') FROM tva.nondeductible_prefix n))
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION tva.settings() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tva.settings() TO finance_manager;

-- migrate:down
