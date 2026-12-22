-- migrate:up

-- The draft editor's save, reviewed: it takes only what a draft is, says which line has an amount it cannot read, gives a
-- draft back as it was, and never waits for a line a direct edit holds. Rules: docs/build/core/drafts.md (C7.26 to C7.28).

SET LOCAL ROLE sync_owner;

-- C7.26 (whether a draft as given has another shape than the one the rule names)
CREATE FUNCTION core.draft_shape_wrong(draft jsonb) RETURNS boolean
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF jsonb_typeof(draft) IS DISTINCT FROM 'object' OR jsonb_typeof(draft -> 'lines') IS DISTINCT FROM 'array' THEN
    RETURN true;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_each(draft) h WHERE h.key <> 'lines'
                AND NOT (h.key IN ('journal', 'date', 'label', 'piece_ref', 'document_id') AND jsonb_typeof(h.value) IN ('string', 'null')))
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(draft -> 'lines') l WHERE jsonb_typeof(l) <> 'object') THEN
    RETURN true;
  END IF;
  RETURN EXISTS (SELECT 1 FROM jsonb_array_elements(draft -> 'lines') l, jsonb_each(l) c
                  WHERE NOT (c.key IN ('account_no', 'party_id', 'label', 'tax_code') AND jsonb_typeof(c.value) IN ('string', 'null')
                             OR c.key IN ('debit', 'credit') AND jsonb_typeof(c.value) IN ('string', 'number', 'null')));
END
$$;

-- G2.2 (an amount as the API writes it: digits and a point; null if it is not one, 0 when empty)
CREATE FUNCTION core.draft_amount(given text) RETURNS numeric
  LANGUAGE sql IMMUTABLE
  SET search_path = core, pg_temp
  RETURN CASE WHEN coalesce(btrim(given), '') = '' THEN 0 WHEN btrim(given) ~ '^[0-9]{1,30}([.][0-9]{1,30})?$' THEN btrim(given)::numeric END;

-- C7.3, C7.4 (the lines of a draft its caller holds, held too. A direct edit of a line holds that line, then waits for the
-- draft: waiting for the line here would be a deadlock, so the draft is said to be changing)
CREATE FUNCTION core.draft_hold_lines(draft_id uuid) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM 1 FROM core.draft_line l WHERE l.draft_id = draft_hold_lines.draft_id ORDER BY l.line_no FOR UPDATE NOWAIT;
EXCEPTION WHEN lock_not_available THEN
  RAISE EXCEPTION USING ERRCODE = 'PT409',
    MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
END
$$;

RESET ROLE;

-- C7.26 (the lines as given, each with what keeps it from being a line, if anything)
CREATE OR REPLACE FUNCTION core.draft_lines_read(lines jsonb)
  RETURNS TABLE (line_no int, account_no text, party_id uuid, label text, tax_code text, debit numeric, credit numeric,
                 code text, state text, message text)
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT g.n, g.account_no, p.id, g.label, g.tax_code, g.debit, g.credit, w.code, w.state, w.message
    FROM (SELECT x.n::int AS n, nullif(btrim(x.l ->> 'account_no'), '') AS account_no, nullif(btrim(x.l ->> 'party_id'), '') AS party,
                 nullif(x.l ->> 'label', '') AS label, nullif(btrim(x.l ->> 'tax_code'), '') AS tax_code,
                 core.draft_amount(x.l ->> 'debit') AS debit, core.draft_amount(x.l ->> 'credit') AS credit
            FROM jsonb_array_elements(draft_lines_read.lines) WITH ORDINALITY x(l, n)
          -- (each value is read once, not at every place that uses it)
          OFFSET 0) g
    LEFT JOIN core.party p ON p.id = CASE WHEN pg_input_is_valid(g.party, 'uuid') THEN g.party::uuid END
    LEFT JOIN LATERAL (
      SELECT v.* FROM (VALUES
        -- C7.8
        (1, g.account_no IS NULL OR g.debit IS NULL OR g.credit IS NULL OR g.debit >= 1e12 OR g.credit >= 1e12 OR (g.debit = 0) = (g.credit = 0),
         'SYNC-ECR-19', 'PT422', format('Line %s needs an account and one amount, debit or credit', g.n)),
        -- C7.24
        (2, scale(g.debit) > 2 OR scale(g.credit) > 2, 'SYNC-ECR-18', 'PT422', 'Amounts have at most 2 decimals'),
        -- C3.9
        (3, NOT EXISTS (SELECT 1 FROM core.account a WHERE a.number = g.account_no),
         'SYNC-ECR-03', 'PT422', format('Account %s can''t take entries (inactive or has sub-accounts)', g.account_no)),
        -- G6.1
        (4, g.party IS NOT NULL AND p.id IS NULL, NULL, 'P0002', 'No such customer or supplier'),
        (5, g.tax_code IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.tva_code c WHERE c.code = g.tax_code), NULL, 'P0002', 'No such TVA code')
      ) v(ord, wrong, code, state, message) WHERE v.wrong ORDER BY v.ord LIMIT 1) w ON true
   ORDER BY g.n;
END;

-- C7.26, C7.27: writes the draft as given and returns what core.draft_save answers. `dry` (C7.27): the caller undoes it, so
-- a line that cannot be one is left out and listed, and nothing is audited.
CREATE OR REPLACE FUNCTION core.draft_write(draft jsonb, id uuid, version int, me uuid, dry boolean) RETURNS json
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  v_d      core.draft_entry;
  v_id     uuid := draft_write.id;
  v_lines  jsonb := draft_write.draft -> 'lines';
  v_date   date;
  v_doc    uuid;
  v_bad    record;
  v_before jsonb;
  v_was    text[];
  v_own    text[];
  v_new    record;
  v_after  jsonb;
  v_listed jsonb;
BEGIN
  -- the shape: the keys C7.26 names, each a text (an amount: a text or a number) or null, and the lines a list, given
  IF core.draft_shape_wrong(draft_write.draft) THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Not a draft: journal, date, label, piece_ref, document_id and lines';
  END IF;
  -- G3.1 (a day as the API writes it, whatever the session's date order)
  IF draft_write.draft ->> 'date' ~ '^\d{4}-\d{2}-\d{2}$' AND pg_input_is_valid(draft_write.draft ->> 'date', 'date') THEN
    v_date := (draft_write.draft ->> 'date')::date;
  ELSE
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'A draft needs a date of the calendar, as 2025-06-29';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.journal j WHERE j.code = draft_write.draft ->> 'journal') THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such journal';
  END IF;
  IF nullif(btrim(draft_write.draft ->> 'document_id'), '') IS NOT NULL THEN
    IF pg_input_is_valid(btrim(draft_write.draft ->> 'document_id'), 'uuid') THEN
      v_doc := (SELECT x.id FROM core.document x WHERE x.id = btrim(draft_write.draft ->> 'document_id')::uuid);
    END IF;
    IF v_doc IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such document';
    END IF;
  END IF;
  -- C7.7
  IF jsonb_array_length(v_lines) > 500 THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'At most 500 lines per entry', HINT = 'SYNC-ECR-14';
  END IF;
  IF NOT dry THEN
    SELECT r.code, r.state, r.message INTO v_bad FROM core.draft_lines_read(v_lines) r WHERE r.message IS NOT NULL ORDER BY r.line_no LIMIT 1;
    IF v_bad.message IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = v_bad.state, MESSAGE = v_bad.message, HINT = coalesce(v_bad.code, '');
    END IF;
  END IF;

  IF v_id IS NOT NULL THEN
    -- C7.3 (the maker, in `draft` or `rejected`, at the version opened)
    SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = v_id FOR UPDATE;
    IF v_d.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
    END IF;
    IF v_d.created_by <> draft_write.me THEN
      RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
    END IF;
    IF v_d.status NOT IN ('draft', 'rejected') THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
    END IF;
    IF v_d.version IS DISTINCT FROM draft_write.version THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409',
        MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
    END IF;
    PERFORM core.draft_hold_lines(v_id);
    v_before := core.draft_json(v_id);
    IF v_d.meta <> '{}' OR v_d.reverses_entry_id IS NOT NULL THEN
      -- the checks of the plugin that made it
      v_own := ARRAY(SELECT c.code FROM core.draft_check c JOIN core.plugin g ON g.code = c.plugin WHERE v_d.meta ? g.meta_key);
      v_was := ARRAY(SELECT p.message FROM core.draft_all_problems(v_id) p
                      WHERE p.severity = 'block' AND (p.source = ANY (v_own) OR p.code = 'SYNC-ECR-16'));
    END IF;
  END IF;

  PERFORM set_config('sync.audited', 'on', true);
  IF v_id IS NULL THEN
    INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, document_id, created_by)
    VALUES (draft_write.draft ->> 'journal', v_date, coalesce(btrim(draft_write.draft ->> 'label'), ''),
            nullif(btrim(draft_write.draft ->> 'piece_ref'), ''), v_doc, draft_write.me)
    RETURNING core.draft_entry.id INTO v_id;
  ELSE
    -- a trigger counts an edit only when a column changes (C7.6); a text given back as it is stays as it is (C7.28)
    UPDATE core.draft_entry x
       SET journal_code = draft_write.draft ->> 'journal', entry_date = v_date, document_id = v_doc,
           label = CASE WHEN draft_write.draft ->> 'label' = x.label THEN x.label ELSE coalesce(btrim(draft_write.draft ->> 'label'), '') END,
           piece_ref = CASE WHEN draft_write.draft ->> 'piece_ref' = x.piece_ref THEN x.piece_ref ELSE nullif(btrim(draft_write.draft ->> 'piece_ref'), '') END
     WHERE x.id = v_id;
  END IF;
  -- the lines, all together and only if they differ, compared by their order: an unchanged draft keeps its lines, their
  -- numbers and its version
  IF (SELECT coalesce(jsonb_agg(jsonb_build_array(l.account_no, l.party_id, nullif(l.label, ''), l.tax_code, l.debit, l.credit) ORDER BY l.line_no), '[]')
        FROM core.draft_line l WHERE l.draft_id = v_id)
     IS DISTINCT FROM
     (SELECT coalesce(jsonb_agg(jsonb_build_array(r.account_no, r.party_id, r.label, r.tax_code, round(r.debit, 2), round(r.credit, 2)) ORDER BY r.line_no), '[]')
        FROM core.draft_lines_read(v_lines) r WHERE r.message IS NULL) THEN
    DELETE FROM core.draft_line l WHERE l.draft_id = v_id;
    INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
    SELECT v_id, r.line_no, r.account_no, r.party_id, r.label, r.tax_code, r.debit, r.credit
      FROM core.draft_lines_read(v_lines) r WHERE r.message IS NULL;
  END IF;

  -- a draft a plugin made, or a reversal, is not saved with a blocker of theirs it did not have (F4.12, C9.2)
  IF NOT dry AND v_was IS NOT NULL THEN
    SELECT p.code, p.state, p.message INTO v_new FROM core.draft_all_problems(v_id) p
     WHERE p.severity = 'block' AND (p.source = ANY (v_own) OR p.code = 'SYNC-ECR-16') AND p.message <> ALL (v_was) LIMIT 1;
    IF v_new.message IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = v_new.state, MESSAGE = v_new.message, HINT = v_new.code;
    END IF;
  END IF;

  -- C11.4
  v_after := core.draft_json(v_id);
  IF NOT dry AND (v_before IS NULL OR (v_before ->> 'version') IS DISTINCT FROM (v_after ->> 'version')) THEN
    PERFORM core.audit('draft', CASE WHEN v_before IS NULL THEN 'draft_create' ELSE 'draft_edit' END, 'draft_entry', v_id::text, v_before, v_after, NULL);
  END IF;
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);

  SELECT coalesce(jsonb_agg(q.p ORDER BY q.a, q.b), '[]') INTO v_listed FROM (
    SELECT 1 AS a, r.line_no::bigint AS b, jsonb_build_object('line', r.line_no, 'source', 'core', 'severity', 'block', 'code', r.code, 'message', r.message) AS p
      FROM core.draft_lines_read(v_lines) r WHERE r.message IS NOT NULL
    UNION ALL
    SELECT 2, a.ord, jsonb_build_object('line', NULL, 'source', a.source, 'severity', a.severity, 'code', a.code, 'message', a.message)
      FROM core.draft_all_problems(v_id) WITH ORDINALITY a(source, severity, code, state, message, ord)) q;
  RETURN (SELECT json_build_object(
            'id', v_id, 'version', (v_after ->> 'version')::int,
            'debit', round(s.debit, 2)::text, 'credit', round(s.credit, 2)::text, 'balanced', s.debit = s.credit,
            'difference', round(s.debit - s.credit, 2)::text, 'problems', v_listed)
            FROM (SELECT coalesce(sum(l.debit), 0) AS debit, coalesce(sum(l.credit), 0) AS credit FROM core.draft_line l WHERE l.draft_id = v_id) s);
END
$$;

-- C7.18, as it was, holding the lines it replaces.
-- Header fields given in params replace the draft's; the lines are rebuilt.
CREATE OR REPLACE FUNCTION core.draft_regenerate(id uuid, version int, params jsonb) RETURNS int
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  p        jsonb := coalesce(draft_regenerate.params, '{}'::jsonb);
  v_me     uuid;
  v_d      core.draft_entry;
  v_before jsonb;
  v_ver    int;
BEGIN
  v_me := core.me_as('accountant');
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = draft_regenerate.id FOR UPDATE;
  IF v_d.id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  IF v_d.created_by <> v_me THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  IF v_d.status NOT IN ('draft', 'rejected') THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'Wrong state for this action (e.g. already validated)', HINT = 'SYNC-ECR-10';
  END IF;
  IF v_d.version IS DISTINCT FROM draft_regenerate.version THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409',
      MESSAGE = 'This draft changed since you opened it; reload it', HINT = 'SYNC-ECR-09';
  END IF;
  IF v_d.template_code IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'This draft was not made from a template';
  END IF;
  p := p || jsonb_build_object('journal', coalesce(p ->> 'journal', v_d.journal_code),
                               'date', coalesce((p ->> 'date')::date, v_d.entry_date));
  PERFORM core.draft_hold_lines(v_d.id);
  v_before := core.draft_json(v_d.id);
  PERFORM set_config('sync.audited', 'on', true);
  UPDATE core.draft_entry x
     SET journal_code = p ->> 'journal',
         entry_date   = (p ->> 'date')::date,
         label        = CASE WHEN p ? 'label' THEN coalesce(nullif(btrim(p ->> 'label'), ''), x.label) ELSE x.label END,
         piece_ref    = CASE WHEN p ? 'piece_ref' THEN nullif(btrim(p ->> 'piece_ref'), '') ELSE x.piece_ref END,
         document_id  = CASE WHEN p ? 'document_id' THEN (p ->> 'document_id')::uuid ELSE x.document_id END
   WHERE x.id = v_d.id;
  DELETE FROM core.draft_line l WHERE l.draft_id = v_d.id;
  -- C6.15
  INSERT INTO core.draft_line (draft_id, line_no, account_no, party_id, label, tax_code, debit, credit)
  SELECT v_d.id, l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit
    FROM core.engine_lines(v_d.template_code, v_d.template_version, p) l;
  PERFORM core.audit('draft', 'draft_regenerate', 'draft_entry', v_d.id::text, v_before, core.draft_json(v_d.id), NULL);
  SELECT x.version INTO v_ver FROM core.draft_entry x WHERE x.id = v_d.id;
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_ver;
END
$$;

SET LOCAL ROLE sync_owner;

-- C7.3, C7.4: a line added to a draft waits for whoever holds the draft before it exists, so the two never wait for each
-- other's line number
CREATE FUNCTION core.t_draft_line_waits() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM 1 FROM core.draft_entry d WHERE d.id = NEW.draft_id FOR NO KEY UPDATE;
  RETURN NEW;
END
$$;

CREATE TRIGGER a_waits BEFORE INSERT ON core.draft_line FOR EACH ROW EXECUTE FUNCTION core.t_draft_line_waits();

RESET ROLE;

ALTER FUNCTION core.draft_shape_wrong(jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_amount(text) OWNER TO sync_engine;
ALTER FUNCTION core.draft_hold_lines(uuid) OWNER TO sync_engine;
ALTER FUNCTION core.t_draft_line_waits() OWNER TO sync_engine;
REVOKE EXECUTE ON FUNCTION core.draft_shape_wrong(jsonb), core.draft_amount(text), core.draft_hold_lines(uuid), core.t_draft_line_waits() FROM PUBLIC;

-- migrate:down
