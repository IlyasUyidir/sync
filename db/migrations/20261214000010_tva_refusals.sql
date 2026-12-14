-- migrate:up

-- TVA preparation is sensitive (C11.12): a refusal leaves one refusal row. The AN wrapper of tva_locked checks its caller.
-- Rules: docs/build/features/tva.md.

SET LOCAL ROLE sync_tva;

-- F6.54, F6.27, F6.28, F6.32, F6.59, F6.62
CREATE OR REPLACE FUNCTION tva.prepare(period_from date, period_to date) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p    record;
  v_r    tva.return;
  v_last tva.return;
  v_next record;
  v_st   core.draft_status;
  v_out  jsonb;
  v_me   uuid;
  x_st   text;
  x_msg  text;
  x_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('accountant');
    -- F6.27
    SELECT x.* INTO v_p FROM tva.period_of(prepare.period_from) x;
    IF prepare.period_from IS NULL OR prepare.period_to IS NULL OR (v_p.period_from, v_p.period_to) <> (prepare.period_from, prepare.period_to)
       OR prepare.period_to >= core.today() THEN
      PERFORM tva.raise('SYNC-TVA-08', 'Prepare a whole month or quarter of the settings in force, once it is over');
    END IF;
    -- F6.28 (one prepare at a time)
    PERFORM pg_advisory_xact_lock(hashtext('tva_return'));
    SELECT x.* INTO v_r FROM tva.return x WHERE x.period_from = prepare.period_from AND x.period_to = prepare.period_to;
    IF v_r.id IS NOT NULL THEN
      SELECT d.status INTO v_st FROM core.draft_entry d WHERE d.id = v_r.draft_id;
      IF v_st IS DISTINCT FROM 'discarded' OR tva.is_validated(v_r.id) THEN
        PERFORM tva.raise('SYNC-TVA-04', format('A return for this period already exists (%s)', tva.fmt_period(v_r.period_from, v_r.period_to)));
      END IF;
      -- F6.28, F6.54 (R.4: the return stays its maker's)
      IF (SELECT d.created_by FROM core.draft_entry d WHERE d.id = v_r.draft_id) <> v_me THEN
        PERFORM tva.raise('SYNC-PERM-01', 'Not allowed for your role');
      END IF;
    ELSE
      SELECT x.* INTO v_last FROM tva.return x ORDER BY x.period_to DESC LIMIT 1;
      IF v_last.id IS NOT NULL THEN
        SELECT x.* INTO v_next FROM tva.period_of(v_last.period_to + 1) x;
        IF prepare.period_from <> v_last.period_to + 1 OR NOT tva.is_validated(v_last.id) THEN
          PERFORM tva.raise('SYNC-TVA-13', format('Returns go in period order: %s comes next',
            CASE WHEN tva.is_validated(v_last.id) THEN tva.fmt_period(v_next.period_from, v_next.period_to)
                 ELSE 'validating ' || tva.fmt_period(v_last.period_from, v_last.period_to) END));
        END IF;
      END IF;
      INSERT INTO tva.return (period_from, period_to) VALUES (prepare.period_from, prepare.period_to) RETURNING * INTO v_r;
    END IF;
    v_out := tva.build(v_r.id);
    PERFORM core.audit('plugin', 'tva_prepare', 'tva_return', v_r.id::text, NULL, v_out - 'warnings', NULL);
    RETURN v_out::json;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS x_st = RETURNED_SQLSTATE, x_msg = MESSAGE_TEXT, x_hint = PG_EXCEPTION_HINT;
    IF x_st LIKE 'PT4%' THEN
      RETURN core.refusal('tva_prepare', 'tva_return', prepare.period_from || '/' || prepare.period_to, x_st, x_msg, x_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- F6.54, F6.34
CREATE OR REPLACE FUNCTION tva.refresh(return_id uuid) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me  uuid;
  v_r   tva.return;
  v_d   core.draft_entry;
  v_out jsonb;
  x_st   text;
  x_msg  text;
  x_hint text;
BEGIN
  BEGIN
    v_me := core.me_as('accountant');
    PERFORM pg_advisory_xact_lock(hashtext('tva_return'));
    SELECT x.* INTO v_r FROM tva.return x WHERE x.id = refresh.return_id;
    IF v_r.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such return';
    END IF;
    SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = v_r.draft_id;
    IF v_d.id IS NULL OR v_d.status NOT IN ('draft', 'rejected') THEN
      PERFORM tva.raise('SYNC-ECR-10', 'Wrong state for this action (e.g. already validated)');
    END IF;
    IF v_d.created_by <> v_me THEN
      PERFORM tva.raise('SYNC-PERM-01', 'Not allowed for your role');
    END IF;
    -- F6.39 GUARD (before the discard takes the audit chain, as a validation takes this lock before its own)
    PERFORM pg_advisory_xact_lock(hashtext('tva'));
    PERFORM core.draft_discard(v_d.id, 'TVA return refreshed');
    v_out := tva.build(v_r.id);
    PERFORM core.audit('plugin', 'tva_refresh', 'tva_return', v_r.id::text, jsonb_build_object('draft_id', v_d.id), v_out - 'warnings', NULL);
    RETURN v_out::json;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS x_st = RETURNED_SQLSTATE, x_msg = MESSAGE_TEXT, x_hint = PG_EXCEPTION_HINT;
    IF x_st LIKE 'PT4%' THEN
      RETURN core.refusal('tva_refresh', 'tva_return', refresh.return_id::text, x_st, x_msg, x_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- F6.41 (stud 6, wraps tva.check_locked)
CREATE OR REPLACE FUNCTION tva.check_locked_an(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
BEGIN
  -- G5.4
  PERFORM core.me();
  IF NOT EXISTS (SELECT 1 FROM core.draft_entry d WHERE d.id = $1 AND d.journal_code = 'AN')
     OR EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = $1 AND l.tax_code IS NOT NULL) THEN
    RETURN QUERY SELECT * FROM tva.check_locked($1, $2);
  END IF;
END
$$;

RESET ROLE;

-- migrate:down
