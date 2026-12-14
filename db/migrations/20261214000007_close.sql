-- migrate:up

-- Month checklist, annual close, opening entries. Rules: docs/build/features/close.md.
-- Objects belong to sync_close; functions run as sync_close and reach core through its studs (C16.1): reads (C16.2),
-- the close checks (C16.9), and the close plugin's own entries core.year_rollover, core.draft_create_system and
-- core.close_check_messages.

CREATE SCHEMA close AUTHORIZATION sync_close;
GRANT USAGE ON SCHEMA close TO accountant, finance_manager, auditor, sync_engine;

-- ---------------------------------------------------------------- reads of core (stud 1)

-- C16.2
GRANT SELECT ON core.entry, core.entry_line, core.draft_entry, core.draft_line, core.account, core.fiscal_year, core.period,
  core.close_check
  TO sync_close;
CREATE POLICY sync_close_select ON core.entry       FOR SELECT TO sync_close USING (true);
CREATE POLICY sync_close_select ON core.entry_line  FOR SELECT TO sync_close USING (true);
CREATE POLICY sync_close_select ON core.draft_entry FOR SELECT TO sync_close USING (true);
CREATE POLICY sync_close_select ON core.draft_line  FOR SELECT TO sync_close USING (true);
CREATE POLICY sync_close_select ON core.account     FOR SELECT TO sync_close USING (true);
CREATE POLICY sync_close_select ON core.fiscal_year FOR SELECT TO sync_close USING (true);
CREATE POLICY sync_close_select ON core.period      FOR SELECT TO sync_close USING (true);
CREATE POLICY sync_close_select ON core.close_check FOR SELECT TO sync_close USING (true);
GRANT EXECUTE ON FUNCTION core.today() TO sync_close;

SET LOCAL ROLE sync_close;

-- ---------------------------------------------------------------- tables

-- F8.2
CREATE TABLE close.checklist_item (
  code    text PRIMARY KEY CHECK (code ~ '^[a-z][a-z_]{1,39}$'),
  label   text NOT NULL CHECK (btrim(label) <> ''),
  scope   text NOT NULL CHECK (scope IN ('month', 'year')),
  active  boolean NOT NULL DEFAULT true
);

-- F8.4 (append-only). No foreign keys to core periods and years: their key check would need UPDATE here (G7.5);
-- close.tick_set and close.year_close name existing ones.
CREATE TABLE close.tick (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  item_code       text NOT NULL REFERENCES close.checklist_item,
  period_id       int,
  fiscal_year_id  int,
  state           boolean NOT NULL,
  note            text,
  created_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by      uuid NOT NULL,
  CHECK ((period_id IS NULL) <> (fiscal_year_id IS NULL))
);
CREATE INDEX tick_period ON close.tick (item_code, period_id) WHERE period_id IS NOT NULL;
CREATE INDEX tick_year ON close.tick (item_code, fiscal_year_id) WHERE fiscal_year_id IS NOT NULL;

-- F8.10, F8.17, F8.23 (append-only)
CREATE TABLE close.rollover (
  closed_year_id  int PRIMARY KEY,
  next_year_id    int NOT NULL UNIQUE,
  an_lines        int NOT NULL CHECK (an_lines >= 0),
  created_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by      uuid NOT NULL
);

-- ---------------------------------------------------------------- grants

-- G7.5
REVOKE UPDATE, DELETE, TRUNCATE ON close.tick, close.rollover FROM sync_close;
-- F8.2 (items change in place; nothing is deleted)
REVOKE DELETE, TRUNCATE ON close.checklist_item FROM sync_close;
-- R.35
GRANT SELECT ON ALL TABLES IN SCHEMA close TO accountant, finance_manager, auditor;

-- ---------------------------------------------------------------- row security

ALTER TABLE close.checklist_item ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE close.tick           ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE close.rollover       ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- sync_close is reached only through functions that check their caller with core.me().
-- R.35, R.42
DO $$
DECLARE
  t text;
  r text;
BEGIN
  FOREACH t IN ARRAY ARRAY['checklist_item', 'tick', 'rollover'] LOOP
    EXECUTE format('CREATE POLICY sync_close_select ON close.%I FOR SELECT TO sync_close USING (true)', t);
    EXECUTE format('CREATE POLICY sync_close_insert ON close.%I FOR INSERT TO sync_close WITH CHECK (true)', t);
    FOREACH r IN ARRAY ARRAY['accountant', 'finance_manager', 'auditor'] LOOP
      EXECUTE format('CREATE POLICY %I ON close.%I FOR SELECT TO %I USING (true)', r || '_select', t, r);
    END LOOP;
  END LOOP;
END
$$;
CREATE POLICY sync_close_update ON close.checklist_item FOR UPDATE TO sync_close USING (true) WITH CHECK (true);

-- ---------------------------------------------------------------- helpers

-- G6.3 (the HTTP status of each code close raises)
CREATE FUNCTION close.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-CLO-01', 'SYNC-CLO-02', 'SYNC-CLO-03', 'SYNC-CLO-04', 'SYNC-ECR-07', 'SYNC-ECR-10',
                                 'SYNC-REF-02') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

-- F8.20 (books readers)
CREATE FUNCTION close.check_reader() RETURNS void
  LANGUAGE plpgsql STABLE
  SET search_path = close, pg_temp
AS $$
BEGIN
  IF (SELECT m.role FROM core.me() m) NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    PERFORM close.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
END
$$;

-- F8.6 (the screen that fixes a blocker, from its code)
CREATE FUNCTION close.link(code text) RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = close, pg_temp
  RETURN CASE code WHEN 'drafts' THEN '/journal/drafts' WHEN 'an_posted' THEN '/journal/drafts'
                   WHEN 'bank_matched' THEN '/bank' WHEN 'tva_filed' THEN '/tva' WHEN 'bilan' THEN '/reports/bilan'
                   WHEN 'allocation' THEN '/journal/new' ELSE '/close' END;

-- F8.4, F8.5 (the state of the latest tick of an item for a target, greatest id; false with none)
CREATE FUNCTION close.latest(item_code text, target_id int) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = close, pg_temp
  RETURN coalesce((SELECT t.state FROM close.tick t
                    WHERE t.item_code = latest.item_code AND coalesce(t.period_id, t.fiscal_year_id) = latest.target_id
                    ORDER BY t.id DESC LIMIT 1), false);

-- F8.26 (the item list, shared or exclusive for an edit, then a target)
CREATE FUNCTION close.lock_items(exclusive boolean) RETURNS void
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
BEGIN
  IF exclusive THEN
    PERFORM pg_advisory_xact_lock(hashtext('close_items'));
  ELSE
    PERFORM pg_advisory_xact_lock_shared(hashtext('close_items'));
  END IF;
END
$$;

CREATE FUNCTION close.lock_target(scope text, target_id int, exclusive boolean) RETURNS void
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
BEGIN
  IF exclusive THEN
    PERFORM pg_advisory_xact_lock(hashtext('close_target:' || scope || ':' || target_id));
  ELSE
    PERFORM pg_advisory_xact_lock_shared(hashtext('close_target:' || scope || ':' || target_id));
  END IF;
END
$$;

-- F8.4 (backstop of close.tick_set: the target is the one of the item's scope)
CREATE FUNCTION close.t_tick_scope() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
BEGIN
  IF (SELECT i.scope FROM close.checklist_item i WHERE i.code = NEW.item_code) IS DISTINCT FROM
     (CASE WHEN NEW.period_id IS NOT NULL THEN 'month' ELSE 'year' END) THEN
    RAISE EXCEPTION USING ERRCODE = 'check_violation', MESSAGE = 'A tick names the target of its item''s scope';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER b_scope BEFORE INSERT ON close.tick FOR EACH ROW EXECUTE FUNCTION close.t_tick_scope();

-- ---------------------------------------------------------------- checklist

-- F8.2, F8.26 (finance_manager)
CREATE FUNCTION close.item_set(code text, label text, scope text, active boolean) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_old close.checklist_item;
  v_new close.checklist_item;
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
END
$$;

-- F8.4, F8.25, F8.26 (accountant, finance_manager); target_id: the period of a month item, the fiscal year of a year item.
CREATE FUNCTION close.tick_set(item_code text, target_id int, state boolean, note text DEFAULT NULL) RETURNS bigint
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
  SELECT i.* INTO v_i FROM close.checklist_item i WHERE i.code = tick_set.item_code;
  IF v_i.code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such checklist item';
  END IF;
  -- F8.26 (then read again: a close that held the target has committed)
  PERFORM close.lock_target(v_i.scope, tick_set.target_id, true);
  SELECT i.* INTO v_i FROM close.checklist_item i WHERE i.code = tick_set.item_code;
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

-- ---------------------------------------------------------------- close checks (stud 7)

-- F8.5, F8.26
CREATE FUNCTION close.check_checklist(period_id int) RETURNS SETOF text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p core.period;
BEGIN
  PERFORM core.me();
  SELECT x.* INTO v_p FROM core.period x WHERE x.id = check_checklist.period_id;
  IF v_p.id IS NULL OR v_p.status <> 'open' THEN
    RETURN;
  END IF;
  PERFORM close.lock_items(false);
  PERFORM close.lock_target('month', v_p.id, false);
  RETURN QUERY
    SELECT format('Checklist: %s is not ticked', i.label) FROM close.checklist_item i
     WHERE i.scope = 'month' AND i.active AND NOT close.latest(i.code, v_p.id)
     ORDER BY i.code;
END
$$;

-- F8.17, F8.23
CREATE FUNCTION close.check_an_posted(period_id int) RETURNS SETOF text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p core.period;
  v_r close.rollover;
BEGIN
  PERFORM core.me();
  SELECT x.* INTO v_p FROM core.period x WHERE x.id = check_an_posted.period_id;
  IF v_p.id IS NULL OR v_p.status <> 'open' THEN
    RETURN;
  END IF;
  SELECT r.* INTO v_r FROM close.rollover r WHERE r.next_year_id = v_p.fiscal_year_id;
  IF v_r.next_year_id IS NULL OR v_r.an_lines = 0
     OR v_p.starts_on <> (SELECT y.starts_on FROM core.fiscal_year y WHERE y.id = v_p.fiscal_year_id) THEN
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.entry e WHERE e.journal_code = 'AN' AND e.fiscal_year_id = v_p.fiscal_year_id) THEN
    RETURN NEXT 'Opening entries are not posted yet (SYNC-CLO-02)';
  END IF;
END
$$;

-- ---------------------------------------------------------------- trackers

-- F8.20 (the rows of the month tracker; also the period part of the year's)
CREATE FUNCTION close.month_rows(period_id int)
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
  -- F8.5
  RETURN QUERY
    SELECT 5, 'item', i.code, i.label, close.latest(i.code, v_p.id),
           CASE WHEN NOT close.latest(i.code, v_p.id) THEN format('Checklist: %s is not ticked', i.label) END, close.link('checklist')
      FROM close.checklist_item i WHERE i.scope = 'month' AND i.active ORDER BY i.code;
END
$$;

-- F8.7, F8.19, F8.20 (the rows of the year tracker; the annual close refuses on any that is not ok)
CREATE FUNCTION close.year_rows(year_id int)
  RETURNS TABLE (ord int, kind text, code text, label text, ok boolean, message text, link text)
  LANGUAGE plpgsql
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_y    core.fiscal_year;
  v_open text;
  v_n    bigint;
  v_c    record;
  v_m    record;
  v_any  boolean;
  v_b    record;
  v_bal  numeric;
BEGIN
  SELECT x.* INTO v_y FROM core.fiscal_year x WHERE x.id = year_rows.year_id;
  IF v_y.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
  END IF;
  -- F8.7 (core)
  SELECT string_agg(to_char(x.starts_on, 'MM/YYYY'), ', ' ORDER BY x.starts_on) INTO v_open
    FROM core.period x WHERE x.fiscal_year_id = v_y.id AND x.status <> 'closed';
  ord := 1; kind := 'core'; code := 'months_closed'; label := 'Every month closed'; ok := v_open IS NULL;
  message := CASE WHEN NOT ok THEN 'Months still open: ' || v_open END; link := close.link(code);
  RETURN NEXT;
  SELECT count(*) INTO v_n FROM core.draft_entry d
   WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN v_y.starts_on AND v_y.ends_on;
  ord := 2; kind := 'core'; code := 'drafts'; label := 'No draft dated in the year'; ok := v_n = 0;
  message := CASE WHEN NOT ok THEN format('%s draft(s) still dated in the year', v_n) END; link := close.link(code);
  RETURN NEXT;
  -- F8.7 (every close check again, for every period of the year; the checklist shows as items)
  FOR v_c IN SELECT c.code, c.label FROM core.close_check c WHERE c.code <> 'checklist' ORDER BY c.code LOOP
    v_any := false;
    FOR v_m IN SELECT to_char(p.starts_on, 'MM/YYYY') AS month, x.message
                 FROM core.period p CROSS JOIN LATERAL core.close_check_messages(p.id) x
                WHERE p.fiscal_year_id = v_y.id AND x.code = v_c.code ORDER BY p.starts_on LOOP
      ord := 3; kind := 'check'; code := v_c.code; label := v_c.label; ok := false;
      message := v_m.month || ': ' || v_m.message; link := close.link(v_c.code);
      v_any := true;
      RETURN NEXT;
    END LOOP;
    IF NOT v_any THEN
      ord := 3; kind := 'check'; code := v_c.code; label := v_c.label; ok := true; message := NULL; link := close.link(v_c.code);
      RETURN NEXT;
    END IF;
  END LOOP;
  -- F8.7 (the bilan: a balance outside classes 1 to 7 would leave the opening entries unbalanced)
  v_any := false;
  FOR v_b IN SELECT l.account_no, sum(l.debit - l.credit) AS bal
               FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id JOIN core.account a ON a.number = l.account_no
              WHERE e.fiscal_year_id = v_y.id AND a.class NOT BETWEEN 1 AND 7
              GROUP BY l.account_no HAVING sum(l.debit - l.credit) <> 0 ORDER BY l.account_no LOOP
    ord := 4; kind := 'check'; code := 'bilan'; label := 'Bilan balances'; ok := false;
    message := format('Bilan doesn''t balance: account %s has a balance of %s', v_b.account_no, core.fmt_amount(v_b.bal));
    link := close.link(code);
    v_any := true;
    RETURN NEXT;
  END LOOP;
  -- C16.12 (only once rep exists)
  IF NOT v_any AND to_regprocedure('rep.bilan_balanced(int)') IS NOT NULL THEN
    EXECUTE 'SELECT rep.bilan_balanced($1)' INTO v_any USING v_y.id;
    v_any := NOT coalesce(v_any, false);
    IF v_any THEN
      ord := 4; kind := 'check'; code := 'bilan'; label := 'Bilan balances'; ok := false;
      message := 'Bilan doesn''t balance; see the unmapped accounts'; link := close.link(code);
      RETURN NEXT;
    END IF;
  END IF;
  IF NOT v_any THEN
    ord := 4; kind := 'check'; code := 'bilan'; label := 'Bilan balances'; ok := true; message := NULL; link := close.link(code);
    RETURN NEXT;
  END IF;
  -- F8.7, F8.26
  PERFORM close.lock_items(false);
  PERFORM close.lock_target('year', v_y.id, false);
  RETURN QUERY
    SELECT 5, 'item', i.code, i.label, close.latest(i.code, v_y.id),
           CASE WHEN NOT close.latest(i.code, v_y.id) THEN format('Checklist: %s is not ticked', i.label) END, close.link('checklist')
      FROM close.checklist_item i WHERE i.scope = 'year' AND i.active ORDER BY i.code;
  -- F8.19 (a reminder: never a blocker)
  IF EXISTS (SELECT 1 FROM close.rollover r WHERE r.next_year_id = v_y.id) THEN
    SELECT sum(l.debit - l.credit) INTO v_bal FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
     WHERE e.fiscal_year_id = v_y.id AND l.account_no LIKE '1181%';
    IF coalesce(v_bal, 0) <> 0 THEN
      ord := 6; kind := 'reminder'; code := 'allocation'; label := 'Result allocated'; ok := true;
      message := format('Allocate the result of %s on 1181 after the shareholders'' meeting', core.fmt_amount(abs(v_bal)));
      link := close.link(code);
      RETURN NEXT;
    END IF;
  END IF;
END
$$;

-- F8.20 (books readers)
CREATE FUNCTION close.month_track(period_id int)
  RETURNS TABLE (kind text, code text, label text, ok boolean, message text, link text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
BEGIN
  PERFORM close.check_reader();
  RETURN QUERY SELECT r.kind, r.code, r.label, r.ok, r.message, r.link FROM close.month_rows(month_track.period_id) r;
END
$$;

CREATE FUNCTION close.year_track(year_id int)
  RETURNS TABLE (kind text, code text, label text, ok boolean, message text, link text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
BEGIN
  PERFORM close.check_reader();
  RETURN QUERY SELECT r.kind, r.code, r.label, r.ok, r.message, r.link FROM close.year_rows(year_track.year_id) r;
END
$$;

-- ---------------------------------------------------------------- annual close (finance_manager)

-- F8.7, F8.8, F8.9, F8.10, C11.12, C11.13
-- core.year_rollover locks the year row first; every check after it runs under that lock and the locks the checks take.
CREATE FUNCTION close.year_close(year_id int) RETURNS json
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
CREATE FUNCTION close.an_rebuild(year_id int) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = close, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_r    close.rollover;
  v_from date;
BEGIN
  PERFORM core.me_as('finance_manager');
  SELECT r.* INTO v_r FROM close.rollover r WHERE r.closed_year_id = an_rebuild.year_id;
  IF v_r.closed_year_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No annual close for this fiscal year';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('an_draft:' || v_r.next_year_id));
  SELECT y.starts_on INTO v_from FROM core.fiscal_year y WHERE y.id = v_r.next_year_id;
  IF NOT EXISTS (SELECT 1 FROM core.draft_entry d
                  WHERE d.journal_code = 'AN' AND d.status = 'rejected' AND d.entry_date = v_from) THEN
    PERFORM close.raise('SYNC-ECR-10', 'Wrong state for this action (e.g. already validated)');
  END IF;
  RETURN core.draft_create_system(an_rebuild.year_id);
END
$$;

-- ---------------------------------------------------------------- seeds

-- F8.3, P3.7 (as the owner role; the seed audit row is written below, P3.10)
INSERT INTO close.checklist_item (code, label, scope) VALUES
  ('cash_counted', 'Cash counted', 'month'),
  ('payroll_booked', 'Payroll booked', 'month'),
  ('stock_counted', 'Stock counted', 'year'),
  ('depreciation_booked', 'Depreciation booked', 'year'),
  ('corporate_tax_booked', 'Corporate tax booked', 'year');

RESET ROLE;

-- P3.10
SELECT core.audit('rule', 'seed', 'migration', 'close', NULL, jsonb_build_object('checklist_items', 5),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');

-- ---------------------------------------------------------------- triggers, checks

-- Created by the migration role: sync_close does not execute core.t_forbid_change.
-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON close.tick FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON close.tick FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON close.rollover FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON close.rollover FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();
-- F8.2 (deactivated, never deleted)
CREATE TRIGGER a_forbid_delete BEFORE DELETE ON close.checklist_item FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON close.checklist_item FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- C16.9
INSERT INTO core.close_check (code, plugin, fn, label) VALUES
  ('an_posted', 'close', 'close.check_an_posted(int)', 'Opening entries posted'),
  ('checklist', 'close', 'close.check_checklist(int)', 'Checklist ticked');

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA close FROM PUBLIC;

GRANT EXECUTE ON FUNCTION close.item_set(text, text, text, boolean), close.year_close(int), close.an_rebuild(int) TO finance_manager;
GRANT EXECUTE ON FUNCTION close.tick_set(text, int, boolean, text) TO accountant, finance_manager;
GRANT EXECUTE ON FUNCTION close.month_track(int), close.year_track(int) TO accountant, finance_manager, auditor;
-- C16.15
GRANT EXECUTE ON FUNCTION close.check_checklist(int), close.check_an_posted(int) TO sync_engine;

-- migrate:down
