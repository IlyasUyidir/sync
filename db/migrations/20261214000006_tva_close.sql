-- migrate:up

-- TVA fixes for the annual close.
-- Rules: docs/build/features/tva.md.

SET LOCAL ROLE sync_tva;

-- F6.37, F6.38, F6.39 (stud 5)
CREATE OR REPLACE FUNCTION tva.t_lock_wall() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_k tva.lock;
BEGIN
  IF NEW.tax_code IS NULL AND NOT tva.is_tva_account(NEW.account_no) THEN
    RETURN NEW;
  END IF;
  -- F6.37
  IF NEW.tax_code IS NULL AND (SELECT e.journal_code FROM core.entry e WHERE e.id = NEW.entry_id) = 'AN' THEN
    RETURN NEW;
  END IF;
  -- F6.39 GUARD
  PERFORM pg_advisory_xact_lock_shared(hashtext('tva'));
  v_k := tva.lock_on(NEW.account_no, NEW.tax_code, (SELECT e.entry_date FROM core.entry e WHERE e.id = NEW.entry_id));
  IF v_k.return_id IS NOT NULL THEN
    PERFORM tva.raise('SYNC-TVA-01', tva.locked_message(v_k));
  END IF;
  RETURN NEW;
END
$$;

-- F6.41 (stud 6, wraps tva.check_locked)
CREATE FUNCTION tva.check_locked_an(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.draft_entry d WHERE d.id = $1 AND d.journal_code = 'AN')
     OR EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = $1 AND l.tax_code IS NOT NULL) THEN
    RETURN QUERY SELECT * FROM tva.check_locked($1, $2);
  END IF;
END
$$;

-- F6.61 (prepare inserts under the F6.28 lock)
CREATE FUNCTION tva.t_return_open_year() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = tva, pg_temp
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id
                  WHERE NEW.period_to BETWEEN p.starts_on AND p.ends_on AND y.status = 'open') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'No open fiscal year for this date', HINT = 'SYNC-ECR-07';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER b_open_year BEFORE INSERT ON tva.return FOR EACH ROW EXECUTE FUNCTION tva.t_return_open_year();

RESET ROLE;

-- C16.8
UPDATE core.draft_check SET fn = 'tva.check_locked_an(uuid, text)' WHERE code = 'tva_locked';
GRANT EXECUTE ON FUNCTION tva.check_locked_an(uuid, text) TO sync_engine;

-- migrate:down
