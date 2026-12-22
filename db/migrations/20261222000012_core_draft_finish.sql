-- migrate:up

-- C7.19, C7.21, F3.7: the editor acts on the draft it opened or just saved. Hold the row
-- from the version check through the transition, including when no save was needed.
SET LOCAL ROLE sync_owner;

-- C7.19, C7.21
CREATE FUNCTION core.draft_finish(id uuid, version int, action text, reason text DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_me uuid := core.me_as('accountant');
  v_d  core.draft_entry;
BEGIN
  SELECT d.* INTO v_d FROM core.draft_entry d WHERE d.id = draft_finish.id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  IF v_d.version IS DISTINCT FROM draft_finish.version THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
  END IF;
  IF action = 'submit' THEN
    RETURN core.draft_submit(v_d.id);
  ELSIF action = 'discard' THEN
    PERFORM core.draft_discard(v_d.id, reason);
    RETURN NULL;
  END IF;
  RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'Expected submit or discard';
END
$$;

RESET ROLE;

ALTER FUNCTION core.draft_finish(uuid, int, text, text) OWNER TO sync_engine;
REVOKE EXECUTE ON FUNCTION core.draft_finish(uuid, int, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.draft_finish(uuid, int, text, text) TO accountant;

-- migrate:down
