-- migrate:up

-- When a draft entered its status (C7.25), for the to-do of home (F9.13). Rules: docs/build/core/drafts.md.

ALTER TABLE core.draft_entry ADD COLUMN status_at timestamptz NOT NULL DEFAULT clock_timestamp();

-- Rows made before this column: the time of their last status change that is still recorded.
SET LOCAL session_replication_role = replica;
UPDATE core.draft_entry d
   SET status_at = coalesce(CASE d.status
                              WHEN 'submitted' THEN d.submitted_at
                              WHEN 'rejected'  THEN d.rejected_at
                              WHEN 'discarded' THEN d.discarded_at
                              WHEN 'posted'    THEN (SELECT e.validated_at FROM core.entry e WHERE e.id = d.posted_entry_id)
                            END, d.created_at);
SET LOCAL session_replication_role = origin;

SET LOCAL ROLE sync_owner;

-- C7.25 (the creation time on insert, then the time of each change of status; an edit keeps it; no one else sets it)
CREATE FUNCTION core.t_draft_status_at() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.status_at := NEW.created_at;
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    NEW.status_at := clock_timestamp();
  ELSE
    NEW.status_at := OLD.status_at;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER e_status_at BEFORE INSERT OR UPDATE ON core.draft_entry
  FOR EACH ROW EXECUTE FUNCTION core.t_draft_status_at();

RESET ROLE;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- migrate:down
