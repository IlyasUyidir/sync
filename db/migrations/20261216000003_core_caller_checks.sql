-- migrate:up

-- The two definer functions that books readers call without a check of their own now check their caller.
-- Rules: docs/build/SHARED.md.

-- C13.3, G5.4
CREATE OR REPLACE FUNCTION core.draft_core_messages(id uuid) RETURNS text[]
  LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
  RETURN (SELECT coalesce(array_agg(p.message ORDER BY p.ord), '{}')
            FROM core.me() m, core.draft_core_problems(draft_core_messages.id) p);

-- C10.5, C13.5, G5.4
-- Each check function is executed by sync_engine: its plugin grants EXECUTE.
CREATE OR REPLACE FUNCTION core.period_blockers(period_id int) RETURNS text[]
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_c record;
  v_m text;
  r   text[] := '{}';
BEGIN
  PERFORM core.me();
  FOR v_c IN SELECT n.nspname, p.proname
               FROM core.close_check c
               JOIN pg_catalog.pg_proc p ON p.oid = c.fn
               JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
              ORDER BY c.code LOOP
    FOR v_m IN EXECUTE format('SELECT x FROM %I.%I($1) x', v_c.nspname, v_c.proname) USING period_blockers.period_id LOOP
      r := r || v_m;
    END LOOP;
  END LOOP;
  RETURN r;
END
$$;

-- migrate:down
