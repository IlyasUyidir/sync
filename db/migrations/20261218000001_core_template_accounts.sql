-- migrate:up

-- A sub-account never takes away the fixed account of an active template. Rules: docs/build/core/referentials.md.

SET LOCAL ROLE sync_owner;

-- C3.3, C3.5, C3.6, C3.7, C3.13
CREATE OR REPLACE FUNCTION core.t_account_insert() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
DECLARE
  p      core.account;
  v_used text;
BEGIN
  IF NEW.number IS NULL OR NEW.number !~ '^[1-8][0-9]{3,7}$' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Account number must be 4–8 digits, classes 1–8', HINT = 'SYNC-REF-01';
  END IF;
  -- C3.3, C3.5, C3.13 (a template publish holds this lock shared until it commits)
  PERFORM pg_advisory_xact_lock(hashtext('account_tree'));
  IF EXISTS (SELECT 1 FROM core.account a WHERE a.number = NEW.number) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;
  SELECT a.* INTO p FROM core.account a
   WHERE NEW.number LIKE a.number || '%' AND a.number <> NEW.number
   ORDER BY length(a.number) DESC LIMIT 1;
  IF p.number IS NULL AND length(NEW.number) > 4 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Add the parent account of %s first', NEW.number), HINT = 'SYNC-REF-10';
  END IF;
  -- C3.13
  SELECT string_agg(DISTINCT tl.template_code, ', ' ORDER BY tl.template_code) INTO v_used
    FROM core.template_line tl
    JOIN core.template t ON t.code = tl.template_code AND t.version = tl.template_version AND t.active
   WHERE tl.account_source = 'fixed' AND tl.account_no = p.number;
  IF v_used IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = format('Account %s is in use by template %s', p.number, v_used), HINT = 'SYNC-REF-11';
  END IF;
  NEW.parent := p.number;
  IF p.number IS NOT NULL THEN
    NEW.needs_party := p.needs_party;
  END IF;
  RETURN NEW;
END
$$;

-- C3.13 (a sub-account added at the same moment waits for the publish, then sees its template)
CREATE FUNCTION core.t_template_line_tree() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM pg_advisory_xact_lock_shared(hashtext('account_tree'));
  RETURN NULL;
END
$$;

CREATE TRIGGER a_tree BEFORE INSERT ON core.template_line
  FOR EACH STATEMENT EXECUTE FUNCTION core.t_template_line_tree();

RESET ROLE;

-- migrate:down
