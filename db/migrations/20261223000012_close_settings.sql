-- migrate:up

-- The items of the close checklist as Settings shows them. Rule: docs/build/features/close.md (F8.32).

SET LOCAL ROLE sync_close;

-- F8.32 (as the caller)
CREATE FUNCTION close.settings() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = close, pg_temp
AS $$
  SELECT coalesce(json_agg(json_build_object('code', i.code, 'label', i.label, 'scope', i.scope, 'active', i.active) ORDER BY i.active DESC, i.scope, i.label), '[]') FROM close.checklist_item i
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION close.settings() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION close.settings() TO finance_manager;

-- migrate:down
