-- migrate:up

-- Lock fixes for the annual close and period close, from the review of the close plugin.
-- Rules: docs/build/core/ledger.md, docs/build/features/close.md, docs/build/PLUGINS.md.

-- Both lock the fiscal year row first, so closes and reopens of one year run one at a time (C10.10). FOR NO KEY UPDATE
-- (C10.9): a validation's key checks on that row (journal_counter, entry) pass, so one holding the month never deadlocks.
CREATE OR REPLACE FUNCTION core.period_close(period_id int) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  v_me     uuid;
  v_p      core.period;
  v_list   text;
  v_more   boolean;
  v_blocks text[];
  v_st     text;
  v_msg    text;
  v_hint   text;
BEGIN
  BEGIN
    v_me := core.me_as('finance_manager');
    PERFORM 1 FROM core.fiscal_year y
     WHERE y.id = (SELECT x.fiscal_year_id FROM core.period x WHERE x.id = period_close.period_id) FOR NO KEY UPDATE;
    SELECT x.* INTO v_p FROM core.period x WHERE x.id = period_close.period_id FOR UPDATE;
    IF v_p.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such period';
    END IF;
    IF v_p.status <> 'open' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    -- C10.2 GUARD
    IF NOT v_p.ends_on < core.today() THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'This month has not ended yet', HINT = 'SYNC-PER-06';
    END IF;
    -- C10.3
    SELECT string_agg(format('%s (%s)', x.label, to_char(x.entry_date, 'DD/MM')), ', ' ORDER BY x.entry_date, x.label),
           bool_or(x.n > 10)
      INTO v_list, v_more
      FROM (SELECT d.label, d.entry_date, count(*) OVER () AS n
              FROM core.draft_entry d
             WHERE d.status IN ('draft', 'submitted', 'rejected')
               AND d.entry_date BETWEEN v_p.starts_on AND v_p.ends_on
             ORDER BY d.entry_date, d.label LIMIT 10) x;
    IF v_list IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Drafts still dated in this month: ' || v_list || CASE WHEN v_more THEN ', …' ELSE '' END,
        HINT = 'SYNC-PER-01';
    END IF;
    -- C10.4
    IF EXISTS (SELECT 1 FROM core.period x
                WHERE x.fiscal_year_id = v_p.fiscal_year_id AND x.starts_on < v_p.starts_on AND x.status = 'open') THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Close earlier months first', HINT = 'SYNC-PER-02';
    END IF;
    -- C10.5
    v_blocks := core.period_blockers(v_p.id);
    IF cardinality(v_blocks) > 0 THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Blocked by: ' || array_to_string(v_blocks, '; '), HINT = 'SYNC-PER-05';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.period x SET status = 'closed', closed_at = clock_timestamp(), closed_by = v_me WHERE x.id = v_p.id;
    PERFORM core.audit('period', 'period_close', 'period', v_p.id::text,
                       jsonb_build_object('status', 'open'),
                       jsonb_build_object('status', 'closed', 'starts_on', v_p.starts_on, 'ends_on', v_p.ends_on), NULL);
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('period_close', 'period', period_close.period_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- C10.7
-- "Most recently closed" = the latest closed period of the open fiscal year; a closed year has none.
CREATE OR REPLACE FUNCTION core.period_reopen(period_id int, reason text) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_p    core.period;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF coalesce(btrim(period_reopen.reason), '') = '' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'A reason is required', HINT = 'SYNC-PER-04';
    END IF;
    PERFORM 1 FROM core.fiscal_year y
     WHERE y.id = (SELECT x.fiscal_year_id FROM core.period x WHERE x.id = period_reopen.period_id) FOR NO KEY UPDATE;
    SELECT x.* INTO v_p FROM core.period x WHERE x.id = period_reopen.period_id FOR UPDATE;
    IF v_p.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such period';
    END IF;
    IF v_p.status <> 'closed' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM core.fiscal_year y WHERE y.id = v_p.fiscal_year_id AND y.status = 'open')
       OR EXISTS (SELECT 1 FROM core.period x
                   WHERE x.fiscal_year_id = v_p.fiscal_year_id AND x.status = 'closed' AND x.starts_on > v_p.starts_on) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Only the latest closed month can reopen', HINT = 'SYNC-PER-03';
    END IF;
    PERFORM set_config('sync.audited', 'on', true);
    UPDATE core.period x SET status = 'open', closed_at = NULL, closed_by = NULL WHERE x.id = v_p.id;
    PERFORM core.audit('period', 'period_reopen', 'period', v_p.id::text,
                       jsonb_build_object('status', 'closed', 'closed_at', v_p.closed_at, 'closed_by', v_p.closed_by),
                       jsonb_build_object('status', 'open'), btrim(period_reopen.reason));
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('period_reopen', 'period', period_reopen.period_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- F8.8, F8.9
-- The year row is locked first, as period close and reopen lock it (C10.9): a reopen waits, then finds the year closed.
-- No audit row here: close.year_close writes them once its checks hold their locks (F8.8), the audit lock coming last.
CREATE OR REPLACE FUNCTION core.year_rollover(year_id int) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud   text := current_setting('sync.audited', true);
  v_me    uuid;
  v_y     core.fiscal_year;
  v_open  text;
  v_list  text;
  v_more  boolean;
  v_start date;
  v_end   date;
  v_label text;
  v_try   text;
  v_n     int := 1;
  v_id    int;
  v_s     date;
  v_e     date;
  v_np    int := 0;
BEGIN
  v_me := core.me_as('finance_manager');
  SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = year_rollover.year_id FOR NO KEY UPDATE;
  IF v_y.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
  END IF;
  -- F8.18
  IF v_y.status <> 'open' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  -- F8.7 (both core blockers in one refusal)
  SELECT string_agg(core.fmt_period(p.id), ', ' ORDER BY p.starts_on) INTO v_open
    FROM core.period p WHERE p.fiscal_year_id = v_y.id AND p.status <> 'closed';
  SELECT string_agg(format('%s (%s)', x.label, to_char(x.entry_date, 'DD/MM/YYYY')), ', ' ORDER BY x.entry_date, x.label),
         bool_or(x.n > 10)
    INTO v_list, v_more
    FROM (SELECT d.label, d.entry_date, count(*) OVER () AS n
            FROM core.draft_entry d
           WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN v_y.starts_on AND v_y.ends_on
           ORDER BY d.entry_date, d.label LIMIT 10) x;
  IF v_open IS NOT NULL OR v_list IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', HINT = 'SYNC-CLO-01',
      MESSAGE = 'Year can''t close: ' || concat_ws('; ', 'months still open: ' || v_open,
                'drafts still dated in the year: ' || v_list || CASE WHEN v_more THEN ', …' ELSE '' END);
  END IF;

  -- F8.21, C5.14
  v_start := v_y.ends_on + 1;
  v_end := CASE WHEN v_y.ends_on = (date_trunc('month', v_y.ends_on) + interval '1 month' - interval '1 day')::date
                THEN (date_trunc('month', v_y.ends_on + interval '12 months') + interval '1 month' - interval '1 day')::date
                ELSE (v_y.ends_on + interval '12 months')::date END;
  v_label := CASE WHEN to_char(v_start, 'MM-DD') = '01-01' THEN to_char(v_start, 'YYYY')
                  ELSE to_char(v_start, 'YYYY') || '/' || to_char(v_end, 'YY') END;
  v_try := v_label;
  WHILE EXISTS (SELECT 1 FROM core.fiscal_year y WHERE y.label = v_try) LOOP
    v_n := v_n + 1;
    v_try := v_label || '-' || v_n;
  END LOOP;

  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.fiscal_year y SET status = 'closed', closed_at = clock_timestamp(), closed_by = v_me WHERE y.id = v_y.id;
  INSERT INTO core.fiscal_year (label, starts_on, ends_on, created_by) VALUES (v_try, v_start, v_end, v_me) RETURNING id INTO v_id;
  -- C5.18, C5.20 (as core.fiscal_year_open)
  v_s := v_start;
  WHILE v_s <= v_end LOOP
    v_e := least((date_trunc('month', v_s) + interval '1 month' - interval '1 day')::date, v_end);
    INSERT INTO core.period (fiscal_year_id, starts_on, ends_on) VALUES (v_id, v_s, v_e);
    v_np := v_np + 1;
    v_s := v_e + 1;
  END LOOP;
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- C16.19, C16.9 (every row blocks; a null message reads as the check's label)
-- Each check function is executed by sync_engine, as in core.period_blockers: its plugin grants EXECUTE.
CREATE OR REPLACE FUNCTION core.close_check_messages(period_id int) RETURNS TABLE (code text, label text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_c record;
  v_m text;
BEGIN
  PERFORM core.me();
  FOR v_c IN SELECT c.code, c.label, n.nspname, p.proname
               FROM core.close_check c
               JOIN pg_catalog.pg_proc p ON p.oid = c.fn
               JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
              ORDER BY c.code LOOP
    FOR v_m IN EXECUTE format('SELECT x FROM %I.%I($1) x', v_c.nspname, v_c.proname) USING close_check_messages.period_id LOOP
      code := v_c.code; label := v_c.label; message := coalesce(v_m, v_c.label);
      RETURN NEXT;
    END LOOP;
  END LOOP;
END
$$;

-- migrate:down
