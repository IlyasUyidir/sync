-- migrate:up

-- Fixes from the review of the close plugin: lock order and scope of ticks, refusals of item changes, trackers of closed
-- months and years, audit order of the annual close, rebuild refusals. Rules: docs/build/features/close.md.

SET LOCAL ROLE sync_close;

-- F8.4, F8.5 (only the target column of the item's scope counts; the state of the latest tick of an item for a target, greatest id; false with none)
CREATE OR REPLACE FUNCTION close.latest(item_code text, target_id int) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = close, pg_temp
  RETURN coalesce((SELECT t.state FROM close.tick t
                    WHERE t.item_code = latest.item_code
                      AND CASE (SELECT i.scope FROM close.checklist_item i WHERE i.code = latest.item_code)
                          WHEN 'month' THEN t.period_id ELSE t.fiscal_year_id END = latest.target_id
                    ORDER BY t.id DESC LIMIT 1), false);

-- F8.4, F8.25, F8.26 (accountant, finance_manager); target_id: the period of a month item, the fiscal year of a year item.
CREATE OR REPLACE FUNCTION close.tick_set(item_code text, target_id int, state boolean, note text DEFAULT NULL) RETURNS bigint
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me   record;
  v_i    close.checklist_item;
  v_open boolean;
  v_id   bigint;
BEGIN
  SELECT m.user_id, m.role INTO v_me FROM core.me() m;
  IF v_me.role NOT IN ('accountant', 'finance_manager') THEN
    PERFORM close.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  IF tick_set.state IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'state is true or false';
  END IF;
  -- F8.26 (the item list first: an edit of the item waits, or is waited for)
  PERFORM close.lock_items(false);
  SELECT i.* INTO v_i FROM close.checklist_item i WHERE i.code = tick_set.item_code;
  IF v_i.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such checklist item';
  END IF;
  -- F8.26 (then read again: a close that held the target has committed)
  PERFORM close.lock_target(v_i.scope, tick_set.target_id, true);
  IF v_i.scope = 'month' THEN
    SELECT p.status = 'open' AND y.status = 'open' INTO v_open
      FROM core.period p JOIN core.fiscal_year y ON y.id = p.fiscal_year_id WHERE p.id = tick_set.target_id;
  ELSE
    SELECT y.status = 'open' INTO v_open FROM core.fiscal_year y WHERE y.id = tick_set.target_id;
  END IF;
  IF v_open IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = CASE v_i.scope WHEN 'month' THEN 'No such period' ELSE 'No such fiscal year' END;
  END IF;
  -- F8.25
  IF NOT v_i.active OR NOT v_open THEN
    PERFORM close.raise('SYNC-CLO-04', 'Tick only an active item of an open month or year');
  END IF;
  INSERT INTO close.tick (item_code, period_id, fiscal_year_id, state, note, created_by)
  VALUES (v_i.code, CASE WHEN v_i.scope = 'month' THEN tick_set.target_id END, CASE WHEN v_i.scope = 'year' THEN tick_set.target_id END,
          tick_set.state, nullif(btrim(tick_set.note), ''), v_me.user_id)
  RETURNING id INTO v_id;
  PERFORM core.audit('period', 'checklist_tick', 'checklist_item', v_i.code, NULL,
                     jsonb_build_object('tick_id', v_id, 'scope', v_i.scope, 'target_id', tick_set.target_id,
                                        'state', tick_set.state, 'note', nullif(btrim(tick_set.note), '')), NULL);
  RETURN v_id;
END
$$;

DROP FUNCTION close.item_set(text, text, text, boolean);

-- F8.2, F8.26, C11.12, C11.13 (finance_manager; a rule change: a refusal is recorded)
CREATE FUNCTION close.item_set(code text, label text, scope text, active boolean) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_old  close.checklist_item;
  v_new  close.checklist_item;
  v_st   text;
  v_msg  text;
  v_hint text;
BEGIN
  BEGIN
    PERFORM core.me_as('finance_manager');
    IF item_set.scope IS NULL OR item_set.scope NOT IN ('month', 'year') OR item_set.active IS NULL
       OR coalesce(btrim(item_set.label), '') = '' OR item_set.code !~ '^[a-z][a-z_]{1,39}$' THEN
      RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'code: a-z and _, label: not blank, scope: month or year';
    END IF;
    PERFORM close.lock_items(true);
    SELECT i.* INTO v_old FROM close.checklist_item i WHERE i.code = item_set.code FOR UPDATE;
    IF v_old.code IS NULL THEN
      INSERT INTO close.checklist_item (code, label, scope, active)
      VALUES (item_set.code, btrim(item_set.label), item_set.scope, item_set.active) RETURNING * INTO v_new;
    ELSE
      -- F8.2
      IF v_old.scope <> item_set.scope AND EXISTS (SELECT 1 FROM close.tick t WHERE t.item_code = v_old.code) THEN
        PERFORM close.raise('SYNC-CLO-03', 'An item with ticks keeps its scope');
      END IF;
      UPDATE close.checklist_item i SET label = btrim(item_set.label), scope = item_set.scope, active = item_set.active
       WHERE i.code = v_old.code RETURNING * INTO v_new;
    END IF;
    PERFORM core.audit('rule', 'checklist_item_set', 'checklist_item', v_new.code,
                       CASE WHEN v_old.code IS NOT NULL THEN to_jsonb(v_old) END, to_jsonb(v_new), NULL);
    RETURN to_json(v_new);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('item_set', 'checklist_item', item_set.code, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- F8.20 (the rows of the month tracker; also the period part of the year's)
CREATE OR REPLACE FUNCTION close.month_rows(period_id int)
  RETURNS TABLE (ord int, kind text, code text, label text, ok boolean, message text, link text)
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p    core.period;
  v_n    bigint;
  v_open text;
  v_c    record;
  v_any  boolean;
  v_m    record;
BEGIN
  SELECT x.* INTO v_p FROM core.period x WHERE x.id = month_rows.period_id;
  IF v_p.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such period';
  END IF;
  -- F8.1 (core: C10.2, C10.3, C10.4)
  ord := 1; kind := 'core'; code := 'month_ended'; label := 'Month has ended'; ok := v_p.ends_on < core.today();
  message := CASE WHEN NOT ok THEN 'This month has not ended yet' END; link := close.link(code);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM core.draft_entry d
   WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN v_p.starts_on AND v_p.ends_on;
  ord := 2; kind := 'core'; code := 'drafts'; label := 'No draft dated in the month'; ok := v_n = 0;
  message := CASE WHEN NOT ok THEN format('%s draft(s) still dated in this month', v_n) END; link := close.link(code);
  RETURN NEXT;
  SELECT string_agg(to_char(x.starts_on, 'MM/YYYY'), ', ' ORDER BY x.starts_on) INTO v_open FROM core.period x
   WHERE x.fiscal_year_id = v_p.fiscal_year_id AND x.starts_on < v_p.starts_on AND x.status = 'open';
  ord := 3; kind := 'core'; code := 'earlier_months'; label := 'Earlier months closed'; ok := v_open IS NULL;
  message := CASE WHEN NOT ok THEN 'Close earlier months first: ' || v_open END; link := close.link(code);
  RETURN NEXT;
  -- F8.20 (each check's messages with its code; the checklist shows as its items below)
  FOR v_c IN SELECT c.code, c.label FROM core.close_check c WHERE c.code <> 'checklist' ORDER BY c.code LOOP
    v_any := false;
    FOR v_m IN SELECT x.message FROM core.close_check_messages(v_p.id) x WHERE x.code = v_c.code LOOP
      ord := 4; kind := 'check'; code := v_c.code; label := v_c.label; ok := false; message := v_m.message; link := close.link(v_c.code);
      v_any := true;
      RETURN NEXT;
    END LOOP;
    IF NOT v_any THEN
      ord := 4; kind := 'check'; code := v_c.code; label := v_c.label; ok := true; message := NULL; link := close.link(v_c.code);
      RETURN NEXT;
    END IF;
  END LOOP;
  -- F8.5, F8.20 (a closed month's items were final when it closed: today's list doesn't apply to it)
  IF v_p.status <> 'open' THEN
    RETURN;
  END IF;
  RETURN QUERY
    SELECT 5, 'item', i.code, i.label, close.latest(i.code, v_p.id),
           CASE WHEN NOT close.latest(i.code, v_p.id) THEN format('Checklist: %s is not ticked', i.label) END, close.link('checklist')
      FROM close.checklist_item i WHERE i.scope = 'month' AND i.active ORDER BY i.code;
END
$$;

CREATE OR REPLACE FUNCTION close.year_track(year_id int)
  RETURNS TABLE (kind text, code text, label text, ok boolean, message text, link text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
BEGIN
  PERFORM close.check_reader();
  -- F8.20 (a closed year's items were final when it closed; the annual close itself reads them all, F8.7)
  RETURN QUERY SELECT r.kind, r.code, r.label, r.ok, r.message, r.link FROM close.year_rows(year_track.year_id) r
                WHERE r.kind <> 'item' OR (SELECT y.status FROM core.fiscal_year y WHERE y.id = year_track.year_id) = 'open';
END
$$;

-- F8.7, F8.8, F8.9, F8.10, C11.12, C11.13
-- core.year_rollover locks the year row first; every check after it runs under that lock and the locks the checks take,
-- and the audit lock comes last (F8.8).
CREATE OR REPLACE FUNCTION close.year_close(year_id int) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me     uuid;
  v_next   int;
  v_blocks text;
  v_an     uuid;
  v_n      int := 0;
  v_st     text;
  v_msg    text;
  v_hint   text;
  v_y      core.fiscal_year;
BEGIN
  BEGIN
    v_me := core.me_as('finance_manager');
    v_next := core.year_rollover(year_close.year_id);
    SELECT string_agg(r.message, '; ' ORDER BY r.ord) INTO v_blocks FROM close.year_rows(year_close.year_id) r WHERE NOT r.ok;
    IF v_blocks IS NOT NULL THEN
      PERFORM close.raise('SYNC-CLO-01', 'Year can''t close: ' || v_blocks);
    END IF;
    -- F8.24
    BEGIN
      v_an := core.draft_create_system(year_close.year_id);
    EXCEPTION WHEN others THEN
      GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
      IF v_st LIKE 'PT4%' THEN
        PERFORM close.raise('SYNC-CLO-01', 'Year can''t close: opening entries: ' || v_msg || ' (' || v_hint || ')');
      END IF;
      RAISE;
    END;
    IF v_an IS NOT NULL THEN
      SELECT count(*) INTO v_n FROM core.draft_line l WHERE l.draft_id = v_an;
    END IF;
    INSERT INTO close.rollover (closed_year_id, next_year_id, an_lines, created_by) VALUES (year_close.year_id, v_next, v_n, v_me);
    -- F8.8 (the year rows written by core.year_rollover, audited once every check holds its locks)
    SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = year_close.year_id;
    PERFORM core.audit('period', 'fiscal_year_close', 'fiscal_year', v_y.id::text, jsonb_build_object('status', 'open'),
                       jsonb_build_object('status', 'closed', 'label', v_y.label, 'starts_on', v_y.starts_on, 'ends_on', v_y.ends_on), NULL);
    SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = v_next;
    PERFORM core.audit('period', 'fiscal_year_open', 'fiscal_year', v_y.id::text, NULL,
                       jsonb_build_object('label', v_y.label, 'starts_on', v_y.starts_on, 'ends_on', v_y.ends_on,
                                          'periods', (SELECT count(*) FROM core.period p WHERE p.fiscal_year_id = v_y.id),
                                          'after_year_id', year_close.year_id), NULL);
    PERFORM core.audit('period', 'year_close', 'fiscal_year', year_close.year_id::text,
                       jsonb_build_object('status', 'open'),
                       jsonb_build_object('status', 'closed', 'next_year_id', v_next, 'an_draft_id', v_an, 'an_lines', v_n), NULL);
    RETURN json_build_object('next_year_id', v_next, 'an_draft_id', v_an);
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS v_st = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_hint = PG_EXCEPTION_HINT;
    IF v_st LIKE 'PT4%' THEN
      RETURN core.refusal('year_close', 'fiscal_year', year_close.year_id::text, v_st, v_msg, v_hint);
    END IF;
    RAISE;
  END;
END
$$;

-- F8.15, F8.13 (year_id = the closed year). The builder's lock first: a rebuild that waited for another sees its draft.
CREATE OR REPLACE FUNCTION close.an_rebuild(year_id int) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_r    close.rollover;
  v_from date;
  v_id   uuid;
BEGIN
  PERFORM core.me_as('finance_manager');
  SELECT r.* INTO v_r FROM close.rollover r WHERE r.closed_year_id = an_rebuild.year_id;
  IF v_r.closed_year_id IS NULL THEN
    IF NOT EXISTS (SELECT 1 FROM core.fiscal_year y WHERE y.id = an_rebuild.year_id) THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
    END IF;
    PERFORM close.raise('SYNC-ECR-10', 'Wrong state for this action (e.g. already validated)');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('an_draft:' || v_r.next_year_id));
  SELECT y.starts_on INTO v_from FROM core.fiscal_year y WHERE y.id = v_r.next_year_id;
  IF NOT EXISTS (SELECT 1 FROM core.draft_entry d
                  WHERE d.journal_code = 'AN' AND d.status = 'rejected' AND d.entry_date = v_from) THEN
    PERFORM close.raise('SYNC-ECR-10', 'Wrong state for this action (e.g. already validated)');
  END IF;
  v_id := core.draft_create_system(an_rebuild.year_id);
  -- F8.15 (the rollover promised opening entries: an empty rebuild would leave nothing to post, so it is refused and the
  -- rejected draft stays)
  IF v_id IS NULL THEN
    PERFORM close.raise('SYNC-ECR-02', 'An entry needs at least two lines');
  END IF;
  RETURN v_id;
END
$$;

RESET ROLE;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA close FROM PUBLIC;
GRANT EXECUTE ON FUNCTION close.item_set(text, text, text, boolean) TO finance_manager;

-- migrate:down
