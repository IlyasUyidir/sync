-- migrate:up

-- The core side of the annual close: roll a year into the next, build its opening entries, and read the close checks
-- one row per message. Only sync_close calls them. Rules: docs/build/features/close.md, docs/build/PLUGINS.md.

-- C16.19
-- Each check function is executed by sync_engine, as in core.period_blockers: its plugin grants EXECUTE.
CREATE FUNCTION core.close_check_messages(period_id int) RETURNS TABLE (code text, label text, message text)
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
      code := v_c.code; label := v_c.label; message := v_m;
      RETURN NEXT;
    END LOOP;
  END LOOP;
END
$$;

-- F8.8, F8.9
-- The year row is locked first, as period close and reopen lock it (C10.10): a reopen waits, then finds the year closed.
CREATE FUNCTION core.year_rollover(year_id int) RETURNS int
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
  SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = year_rollover.year_id FOR UPDATE;
  IF v_y.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
  END IF;
  -- F8.18
  IF v_y.status <> 'open' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  -- F8.7
  SELECT string_agg(core.fmt_period(p.id), ', ' ORDER BY p.starts_on) INTO v_open
    FROM core.period p WHERE p.fiscal_year_id = v_y.id AND p.status <> 'closed';
  IF v_open IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Year can''t close: months still open: ' || v_open, HINT = 'SYNC-CLO-01';
  END IF;
  SELECT string_agg(format('%s (%s)', x.label, to_char(x.entry_date, 'DD/MM/YYYY')), ', ' ORDER BY x.entry_date, x.label),
         bool_or(x.n > 10)
    INTO v_list, v_more
    FROM (SELECT d.label, d.entry_date, count(*) OVER () AS n
            FROM core.draft_entry d
           WHERE d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date BETWEEN v_y.starts_on AND v_y.ends_on
           ORDER BY d.entry_date, d.label LIMIT 10) x;
  IF v_list IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Year can''t close: drafts still dated in the year: ' || v_list || CASE WHEN v_more THEN ', …' ELSE '' END,
      HINT = 'SYNC-CLO-01';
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
  PERFORM core.audit('period', 'fiscal_year_close', 'fiscal_year', v_y.id::text,
                     jsonb_build_object('status', 'open'),
                     jsonb_build_object('status', 'closed', 'label', v_y.label, 'starts_on', v_y.starts_on, 'ends_on', v_y.ends_on), NULL);
  INSERT INTO core.fiscal_year (label, starts_on, ends_on, created_by) VALUES (v_try, v_start, v_end, v_me) RETURNING id INTO v_id;
  -- C5.18, C5.20 (as core.fiscal_year_open)
  v_s := v_start;
  WHILE v_s <= v_end LOOP
    v_e := least((date_trunc('month', v_s) + interval '1 month' - interval '1 day')::date, v_end);
    INSERT INTO core.period (fiscal_year_id, starts_on, ends_on) VALUES (v_id, v_s, v_e);
    v_np := v_np + 1;
    v_s := v_e + 1;
  END LOOP;
  PERFORM core.audit('period', 'fiscal_year_open', 'fiscal_year', v_id::text, NULL,
                     jsonb_build_object('label', v_try, 'starts_on', v_start, 'ends_on', v_end, 'periods', v_np,
                                        'after_year_id', v_y.id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

-- F8.13
-- F8.11, F8.12, F8.22, F8.23, F8.24 (year_id = the closed year; the draft opens the year that follows it. A rejected AN
-- draft of that year is discarded and built again; a draft or submitted one, or a posted AN entry, is refused. Returns
-- null when there is nothing to carry.)
CREATE OR REPLACE FUNCTION core.draft_create_system(year_id int) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud  text := current_setting('sync.audited', true);
  v_me   uuid;
  v_y    core.fiscal_year;
  v_next core.fiscal_year;
  v_sys  uuid;
  v_old  core.draft_entry;
  v_id   uuid;
  v_n    int;
  v_pb   record;
  v_ls   jsonb;
BEGIN
  v_me := core.me_as('finance_manager');
  SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = draft_create_system.year_id;
  IF v_y.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
  END IF;
  IF v_y.status <> 'closed' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  SELECT y.* INTO v_next FROM core.fiscal_year y WHERE y.starts_on = v_y.ends_on + 1;
  -- F8.13
  PERFORM pg_advisory_xact_lock(hashtext('an_draft:' || coalesce(v_next.id, 0)));
  IF v_next.id IS NULL OR v_next.status <> 'open' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'No open fiscal year for this date', HINT = 'SYNC-ECR-07';
  END IF;
  SELECT u.id INTO v_sys FROM core.app_user u WHERE u.role = 'system' ORDER BY u.created_at LIMIT 1;
  IF v_sys IS NULL THEN
    RAISE EXCEPTION 'the system user is missing';
  END IF;
  IF EXISTS (SELECT 1 FROM core.entry e WHERE e.journal_code = 'AN' AND e.fiscal_year_id = v_next.id) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;

  PERFORM set_config('sync.audited', 'on', true);
  FOR v_old IN SELECT x.* FROM core.draft_entry x
                WHERE x.journal_code = 'AN' AND x.status IN ('draft', 'submitted', 'rejected')
                  AND x.entry_date BETWEEN v_next.starts_on AND v_next.ends_on
                FOR UPDATE LOOP
    IF v_old.status <> 'rejected' THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
    END IF;
    UPDATE core.draft_entry x
       SET status = 'discarded', discarded_by = v_me, discarded_at = clock_timestamp()
     WHERE x.id = v_old.id;
    PERFORM core.audit('draft', 'draft_discard', 'draft_entry', v_old.id::text,
                       jsonb_build_object('status', 'rejected'), jsonb_build_object('status', 'discarded'),
                       'Opening entries rebuilt');
  END LOOP;
  -- F8.13 (an approval of the AN draft waited for above may have posted it)
  IF EXISTS (SELECT 1 FROM core.entry e WHERE e.journal_code = 'AN' AND e.fiscal_year_id = v_next.id) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Already exists', HINT = 'SYNC-REF-02';
  END IF;

  -- Classes 1 to 5: one group per account, or per party on collective accounts; then the result. F8.22: an account
  -- that became a parent goes onto its lowest-numbered postable sub-account.
  SELECT coalesce(jsonb_agg(jsonb_build_object('account_no', x.account_no, 'party_id', x.party_id, 'bal', x.bal)
                            ORDER BY x.grp, x.account_no, x.party_name, x.party_id), '[]'::jsonb)
    INTO v_ls
    FROM (
  SELECT b.grp, b.account_no, b.party_id, max(b.party_name) AS party_name, sum(b.bal) AS bal
    FROM (
      SELECT g.grp, coalesce(t.number, g.account_no) AS account_no, g.party_id, g.party_name, g.bal
        FROM (
          SELECT 1 AS grp, l.account_no, CASE WHEN a.needs_party THEN l.party_id END AS party_id,
                 max(CASE WHEN a.needs_party THEN pa.name END) AS party_name, sum(l.debit - l.credit) AS bal
            FROM core.entry_line l
            JOIN core.entry e ON e.id = l.entry_id
            JOIN core.account a ON a.number = l.account_no
            LEFT JOIN core.party pa ON pa.id = l.party_id
           WHERE e.fiscal_year_id = v_y.id AND a.class BETWEEN 1 AND 5
           GROUP BY l.account_no, CASE WHEN a.needs_party THEN l.party_id END
          UNION ALL
          -- F8.12
          SELECT 2, '1181', NULL, NULL, sum(l.debit - l.credit)
            FROM core.entry_line l
            JOIN core.entry e ON e.id = l.entry_id
            JOIN core.account a ON a.number = l.account_no
           WHERE e.fiscal_year_id = v_y.id AND a.class IN (6, 7)) g
        LEFT JOIN LATERAL (
          SELECT c.number FROM core.account c
           WHERE NOT core.is_postable(g.account_no) AND c.number LIKE g.account_no || '%' AND c.number <> g.account_no
             AND core.is_postable(c.number)
           ORDER BY c.number LIMIT 1) t ON true
       WHERE g.bal <> 0) b
   GROUP BY b.grp, b.account_no, b.party_id
  HAVING sum(b.bal) <> 0) x;

  -- F8.23
  v_n := jsonb_array_length(v_ls);
  IF v_n = 0 THEN
    PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
    RETURN NULL;
  END IF;
  -- F8.24, C7.7
  IF v_n > 500 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('At most 500 lines per entry; the opening entries need %s', v_n), HINT = 'SYNC-ECR-14';
  END IF;

  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, status, created_by)
  VALUES ('AN', v_next.starts_on, 'Opening entries ' || v_next.label, 'AN-' || v_next.label, 'draft', v_sys)
  RETURNING id INTO v_id;
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, debit, credit)
  SELECT v_id, x.n, x.l ->> 'account_no', (x.l ->> 'party_id')::uuid,
         greatest((x.l ->> 'bal')::numeric, 0), greatest(-(x.l ->> 'bal')::numeric, 0)
    FROM jsonb_array_elements(v_ls) WITH ORDINALITY x(l, n);
  -- F8.24 (C8.9, C8.10: the checks of validation that do not depend on the date)
  SELECT p.code, p.state, p.message INTO v_pb
    FROM core.draft_core_problems(v_id) p WHERE p.severity = 'block' AND p.ord <= 4 ORDER BY p.ord LIMIT 1;
  IF v_pb.code IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = v_pb.state, MESSAGE = v_pb.message, HINT = v_pb.code;
  END IF;
  UPDATE core.draft_entry x SET status = 'submitted', submitted_at = clock_timestamp() WHERE x.id = v_id;
  PERFORM core.audit('draft', 'draft_create_system', 'draft_entry', v_id::text, NULL, core.draft_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

ALTER FUNCTION core.close_check_messages(int) OWNER TO sync_engine;
ALTER FUNCTION core.year_rollover(int) OWNER TO sync_engine;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- Plugin only (R.31): the close plugin's entries into core (C16.1).
GRANT EXECUTE ON FUNCTION core.close_check_messages(int), core.year_rollover(int) TO sync_close;

-- migrate:down
