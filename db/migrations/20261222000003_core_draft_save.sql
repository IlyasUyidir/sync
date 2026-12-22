-- migrate:up

-- The draft editor's calls: one that saves a draft whole, one that says what saving it would give and writes nothing, one
-- that opens a draft, and the lists its fields choose from. Rules: docs/build/core/drafts.md (C7.26 to C7.29).

SET LOCAL ROLE sync_owner;

-- C7.26 (the lines as given, each with what keeps it from being a line, if anything)
CREATE FUNCTION core.draft_lines_read(lines jsonb)
  RETURNS TABLE (line_no int, account_no text, party_id uuid, label text, tax_code text, debit numeric, credit numeric,
                 code text, state text, message text)
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT g.n, g.account_no, g.party_id, g.label, g.tax_code, g.debit, g.credit, w.code, w.state, w.message
    FROM (SELECT x.n::int AS n, nullif(btrim(x.l ->> 'account_no'), '') AS account_no,
                 nullif(btrim(x.l ->> 'party_id'), '')::uuid AS party_id, nullif(btrim(x.l ->> 'label'), '') AS label,
                 nullif(btrim(x.l ->> 'tax_code'), '') AS tax_code,
                 coalesce(nullif(btrim(x.l ->> 'debit'), '')::numeric, 0) AS debit,
                 coalesce(nullif(btrim(x.l ->> 'credit'), '')::numeric, 0) AS credit
            FROM jsonb_array_elements(draft_lines_read.lines) WITH ORDINALITY x(l, n)) g
    LEFT JOIN LATERAL (
      SELECT v.* FROM (VALUES
        -- C7.8 (numeric NaN sorts above every number)
        (1, g.account_no IS NULL OR g.debit < 0 OR g.credit < 0 OR g.debit >= 1e12 OR g.credit >= 1e12 OR (g.debit = 0) = (g.credit = 0),
         'SYNC-ECR-19', 'PT422', format('Line %s needs an account and one amount, debit or credit', g.n)),
        -- C7.24
        (2, scale(g.debit) > 2 OR scale(g.credit) > 2, 'SYNC-ECR-18', 'PT422', 'Amounts have at most 2 decimals'),
        -- C3.9
        (3, NOT EXISTS (SELECT 1 FROM core.account a WHERE a.number = g.account_no),
         'SYNC-ECR-03', 'PT422', format('Account %s can''t take entries (inactive or has sub-accounts)', g.account_no)),
        -- G6.1
        (4, g.party_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.party p WHERE p.id = g.party_id), NULL, 'P0002', 'No such customer or supplier'),
        (5, g.tax_code IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.tva_code c WHERE c.code = g.tax_code), NULL, 'P0002', 'No such TVA code')
      ) v(ord, wrong, code, state, message) WHERE v.wrong ORDER BY v.ord LIMIT 1) w ON true
   ORDER BY g.n;
END;

-- C7.26, C7.27: writes the draft as given and returns what core.draft_save answers. `dry` (C7.27): the caller undoes it, so
-- a line that cannot be one is left out and listed, and nothing is audited.
CREATE FUNCTION core.draft_write(draft jsonb, id uuid, version int, me uuid, dry boolean) RETURNS json
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud    text := current_setting('sync.audited', true);
  v_d      core.draft_entry;
  v_id     uuid := draft_write.id;
  v_lines  jsonb := coalesce(draft_write.draft -> 'lines', '[]');
  v_date   date := (draft_write.draft ->> 'date')::date;
  v_bad    record;
  v_before jsonb;
  v_was    text[];
  v_own    text[];
  v_new    record;
  v_after  jsonb;
  v_listed jsonb;
BEGIN
  IF jsonb_typeof(draft_write.draft) IS DISTINCT FROM 'object' OR jsonb_typeof(v_lines) <> 'array'
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(draft_write.draft) k WHERE k NOT IN ('journal', 'date', 'label', 'piece_ref', 'document_id', 'lines'))
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l WHERE jsonb_typeof(l) <> 'object')
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_lines) l, jsonb_object_keys(l) k
                 WHERE k NOT IN ('account_no', 'party_id', 'label', 'tax_code', 'debit', 'credit')) THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Not a draft: journal, date, label, piece_ref, document_id and lines';
  END IF;
  IF v_date IS NULL OR NOT isfinite(v_date) THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'A draft needs a date';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.journal j WHERE j.code = draft_write.draft ->> 'journal') THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such journal';
  END IF;
  IF draft_write.draft ->> 'document_id' IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM core.document x WHERE x.id = (draft_write.draft ->> 'document_id')::uuid) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such document';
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
            nullif(btrim(draft_write.draft ->> 'piece_ref'), ''), (draft_write.draft ->> 'document_id')::uuid, draft_write.me)
    RETURNING core.draft_entry.id INTO v_id;
  ELSE
    -- a trigger counts an edit only when a column changes (C7.6)
    UPDATE core.draft_entry x
       SET journal_code = draft_write.draft ->> 'journal', entry_date = v_date, label = coalesce(btrim(draft_write.draft ->> 'label'), ''),
           piece_ref = nullif(btrim(draft_write.draft ->> 'piece_ref'), ''), document_id = (draft_write.draft ->> 'document_id')::uuid
     WHERE x.id = v_id;
  END IF;
  -- the lines, all together and only if they differ: an unchanged draft keeps its version
  IF EXISTS (
       (SELECT r.line_no, r.account_no, r.party_id, r.label, r.tax_code, r.debit, r.credit FROM core.draft_lines_read(v_lines) r WHERE r.message IS NULL
        EXCEPT SELECT l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit FROM core.draft_line l WHERE l.draft_id = v_id)
       UNION ALL
       (SELECT l.line_no, l.account_no, l.party_id, l.label, l.tax_code, l.debit, l.credit FROM core.draft_line l WHERE l.draft_id = v_id
        EXCEPT SELECT r.line_no, r.account_no, r.party_id, r.label, r.tax_code, r.debit, r.credit FROM core.draft_lines_read(v_lines) r WHERE r.message IS NULL)) THEN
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

-- C7.26
CREATE FUNCTION core.draft_save(draft jsonb, id uuid DEFAULT NULL, version int DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_me uuid := core.me_as('accountant');
BEGIN
  RETURN core.draft_write(draft_save.draft, draft_save.id, draft_save.version, v_me, false);
END
$$;

-- The draft is written in a subtransaction that is always undone: its rows, its locks, its settings.
-- C7.27
CREATE FUNCTION core.draft_check(draft jsonb, id uuid DEFAULT NULL, version int DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_me     uuid := core.me_as('accountant');
  v_answer jsonb;
BEGIN
  BEGIN
    v_answer := core.draft_write(draft_check.draft, draft_check.id, draft_check.version, v_me, true)::jsonb;
    RAISE EXCEPTION USING ERRCODE = 'SY000', MESSAGE = 'undone';
  EXCEPTION WHEN SQLSTATE 'SY000' THEN
    NULL;
  END;
  RETURN (v_answer - 'id' - 'version')::json;
END
$$;

-- C7.28
CREATE FUNCTION core.draft_open(id uuid) RETURNS json
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me uuid;
  v_r  json;
BEGIN
  SELECT m.user_id INTO v_me FROM core.me() m;
  SELECT json_build_object(
           'id', d.id, 'version', d.version, 'status', d.status, 'mine', d.created_by = v_me, 'maker', u.full_name,
           'journal', d.journal_code, 'date', d.entry_date, 'label', d.label, 'piece_ref', d.piece_ref,
           'document_id', d.document_id, 'document', doc.filename,
           'reason', CASE WHEN d.status = 'rejected' THEN d.reject_reason END, 'reverses', e.ref,
           -- the plugin whose data it carries (C7.2)
           'plugin', (SELECT p.code FROM core.plugin p WHERE d.meta ? p.meta_key ORDER BY p.code LIMIT 1),
           'debit', round(s.debit, 2)::text, 'credit', round(s.credit, 2)::text, 'balanced', s.debit = s.credit,
           'difference', round(s.debit - s.credit, 2)::text, 'lines', s.lines,
           -- C7.16
           'problems', (SELECT coalesce(json_agg(json_build_object('line', NULL, 'source', p.source, 'severity', p.severity, 'code', p.code,
                                                                   'message', p.message) ORDER BY p.ord), '[]')
                          FROM core.draft_all_problems(d.id) WITH ORDINALITY p(source, severity, code, state, message, ord)))
    INTO v_r
    FROM core.draft_entry d
    JOIN core.app_user u ON u.id = d.created_by
    LEFT JOIN core.document doc ON doc.id = d.document_id
    LEFT JOIN core.entry e ON e.id = d.reverses_entry_id
    CROSS JOIN LATERAL (
      SELECT coalesce(sum(l.debit), 0) AS debit, coalesce(sum(l.credit), 0) AS credit,
             coalesce(json_agg(json_build_object('account_no', l.account_no, 'account', a.label, 'party_id', l.party_id, 'party', p.name,
                                                 'label', l.label, 'tax_code', l.tax_code, 'debit', round(l.debit, 2)::text,
                                                 'credit', round(l.credit, 2)::text) ORDER BY l.line_no), '[]') AS lines
        FROM core.draft_line l JOIN core.account a ON a.number = l.account_no LEFT JOIN core.party p ON p.id = l.party_id
       WHERE l.draft_id = d.id) s
   WHERE d.id = draft_open.id;
  IF v_r IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such draft';
  END IF;
  RETURN v_r;
END
$$;

-- C7.29
CREATE FUNCTION core.draft_form() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT json_build_object(
    'today', core.today(),
    'journals', (SELECT coalesce(json_agg(json_build_object('code', j.code, 'label', j.label, 'account_no', j.account_no)
                   ORDER BY array_position(ARRAY['purchases', 'sales', 'bank', 'cash', 'general'], j.kind), j.code), '[]')
                   FROM core.journal j WHERE j.active AND NOT j.system_only),
    -- C3.8
    'accounts', (SELECT coalesce(json_agg(json_build_object('number', a.number, 'label', a.label, 'needs_party', a.needs_party) ORDER BY a.number), '[]')
                   FROM core.account a WHERE a.active AND NOT EXISTS (SELECT 1 FROM core.account s WHERE s.parent = a.number)),
    'parties', (SELECT coalesce(json_agg(json_build_object('id', p.id, 'name', p.name, 'kind', p.kind) ORDER BY lower(p.name), p.id), '[]')
                  FROM core.party p WHERE p.active),
    'tax_codes', (SELECT coalesce(json_agg(json_build_object('code', c.code, 'label', c.label) ORDER BY c.code), '[]')
                    FROM core.tva_code c WHERE c.active));
END;

RESET ROLE;

ALTER FUNCTION core.draft_lines_read(jsonb) OWNER TO sync_engine;
ALTER FUNCTION core.draft_write(jsonb, uuid, int, uuid, boolean) OWNER TO sync_engine;
ALTER FUNCTION core.draft_save(jsonb, uuid, int) OWNER TO sync_engine;
ALTER FUNCTION core.draft_check(jsonb, uuid, int) OWNER TO sync_engine;
ALTER FUNCTION core.draft_open(uuid) OWNER TO sync_engine;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION core.draft_lines_read(jsonb), core.draft_write(jsonb, uuid, int, uuid, boolean),
  core.draft_save(jsonb, uuid, int), core.draft_check(jsonb, uuid, int), core.draft_open(uuid), core.draft_form() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.draft_save(jsonb, uuid, int), core.draft_check(jsonb, uuid, int), core.draft_form() TO accountant;
GRANT EXECUTE ON FUNCTION core.draft_open(uuid) TO accountant, finance_manager, auditor;

-- migrate:down
