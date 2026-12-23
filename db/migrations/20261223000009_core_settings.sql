-- migrate:up

-- What Settings shows and writes of the core: parties, accounts, the company, journals, TVA rates, templates, and who changed what.
-- Rules: docs/build/features/shell.md (F1.30, F1.31), docs/build/core/referentials.md (C3.14, C4.12, C4.13).

SET LOCAL ROLE sync_owner;

-- C4.12 (as the caller; a name, an ICE or a city that holds what is typed)
CREATE FUNCTION core.party_list(search text DEFAULT NULL, all_of_them boolean DEFAULT false) RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  WITH p AS (
    SELECT x.*, row_number() OVER (ORDER BY lower(x.name), x.id) AS n FROM core.party x
     WHERE (party_list.all_of_them OR x.active)
       AND (coalesce(btrim(party_list.search), '') = '' OR position(lower(btrim(party_list.search)) IN lower(x.name)) > 0 OR position(lower(btrim(party_list.search)) IN lower(coalesce(x.city, ''))) > 0
            OR position(regexp_replace(party_list.search, '[[:space:]]', '', 'g') IN coalesce(btrim(x.ice), '')) > 0))
  SELECT json_build_object(
    'count', (SELECT count(*) FROM p),
    'rows', (SELECT coalesce(json_agg(json_build_object('id', p.id, 'kind', p.kind, 'name', p.name, 'is_professional', p.is_professional, 'ice', btrim(p.ice), 'if_number', p.if_number, 'rc_number', p.rc_number,
                                                        'address', p.address, 'city', p.city, 'contact_name', p.contact_name, 'email', p.email, 'phone', p.phone, 'payment_terms_days', p.payment_terms_days,
                                                        'sector_decree_ref', p.sector_decree_ref, 'active', p.active) ORDER BY p.n), '[]') FROM p WHERE p.n <= 200))
$$;

-- C4.13 (as the caller: the checks of C4 refuse it as a direct write; a field left out stays as it is)
CREATE FUNCTION core.party_update(id uuid, party jsonb) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p       jsonb := party_update.party;
  v_ice   text;
  v_other text;
BEGIN
  IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'party must be an object';
  END IF;
  SELECT k INTO v_other FROM jsonb_object_keys(p) k
   WHERE k NOT IN ('kind', 'name', 'ice', 'if_number', 'rc_number', 'address', 'city', 'contact_name', 'email', 'phone', 'payment_terms_days', 'sector_decree_ref', 'active') LIMIT 1;
  IF v_other IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = format('A party has no %s', v_other);
  END IF;
  IF p ? 'name' AND coalesce(btrim(p ->> 'name'), '') = '' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The name is required';
  END IF;
  IF p ? 'kind' AND coalesce(p ->> 'kind', '') NOT IN ('customer', 'supplier', 'both') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'kind must be customer, supplier or both';
  END IF;
  -- C4.4
  v_ice := nullif(regexp_replace(p ->> 'ice', '[[:space:]]', '', 'g'), '');
  IF v_ice !~ '^[0-9]{15}$' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'ICE must be 15 digits for a professional party', HINT = 'SYNC-REF-03';
  END IF;
  -- C4.7
  IF p ->> 'payment_terms_days' !~ '^[0-9]{1,3}$' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'Payment terms must be 0 to 120 days, or up to 180 with a sector decree', HINT = 'SYNC-REF-06';
  END IF;
  UPDATE core.party x SET
    kind               = CASE WHEN p ? 'kind' THEN p ->> 'kind' ELSE x.kind END,
    name               = CASE WHEN p ? 'name' THEN btrim(p ->> 'name') ELSE x.name END,
    -- C4.6
    is_professional    = CASE WHEN p ? 'ice' THEN v_ice IS NOT NULL ELSE x.is_professional END,
    ice                = CASE WHEN p ? 'ice' THEN v_ice ELSE x.ice END,
    if_number          = CASE WHEN p ? 'if_number' THEN nullif(btrim(p ->> 'if_number'), '') ELSE x.if_number END,
    rc_number          = CASE WHEN p ? 'rc_number' THEN nullif(btrim(p ->> 'rc_number'), '') ELSE x.rc_number END,
    address            = CASE WHEN p ? 'address' THEN nullif(btrim(p ->> 'address'), '') ELSE x.address END,
    city               = CASE WHEN p ? 'city' THEN nullif(btrim(p ->> 'city'), '') ELSE x.city END,
    contact_name       = CASE WHEN p ? 'contact_name' THEN nullif(btrim(p ->> 'contact_name'), '') ELSE x.contact_name END,
    email              = CASE WHEN p ? 'email' THEN nullif(btrim(p ->> 'email'), '') ELSE x.email END,
    phone              = CASE WHEN p ? 'phone' THEN nullif(btrim(p ->> 'phone'), '') ELSE x.phone END,
    payment_terms_days = CASE WHEN p ? 'payment_terms_days' THEN coalesce((p ->> 'payment_terms_days')::int, 60) ELSE x.payment_terms_days END,
    sector_decree_ref  = CASE WHEN p ? 'sector_decree_ref' THEN nullif(btrim(p ->> 'sector_decree_ref'), '') ELSE x.sector_decree_ref END,
    active             = CASE WHEN p ? 'active' THEN (p ->> 'active')::boolean ELSE x.active END
   WHERE x.id = party_update.id;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
END
$$;

-- C3.14 (as the caller, as C4.12 and C4.13)
CREATE FUNCTION core.account_list() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT coalesce(json_agg(json_build_object('number', a.number, 'label', a.label, 'parent', a.parent, 'active', a.active, 'needs_party', a.needs_party,
                                             'postable', a.active AND NOT EXISTS (SELECT 1 FROM core.account c WHERE c.parent = a.number)) ORDER BY a.number), '[]') FROM core.account a
$$;

CREATE FUNCTION core.account_create(number text, label text) RETURNS text
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  IF coalesce(btrim(account_create.label), '') = '' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The name is required';
  END IF;
  INSERT INTO core.account (number, label) VALUES (btrim(account_create.number), btrim(account_create.label));
  RETURN btrim(account_create.number);
END
$$;

CREATE FUNCTION core.account_update(number text, label text DEFAULT NULL, active boolean DEFAULT NULL) RETURNS void
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  UPDATE core.account a SET label = coalesce(nullif(btrim(account_update.label), ''), a.label), active = coalesce(account_update.active, a.active) WHERE a.number = account_update.number;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such account';
  END IF;
END
$$;

-- F1.30 (the Finance manager's own settings, as they stand)
CREATE FUNCTION core.settings() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT json_build_object(
    'as_of', core.today(), 'company', core.company_card(), 'missing', (SELECT coalesce(json_agg(m), '[]') FROM core.company_ready_for_sales() m),
    'years', (SELECT coalesce(json_agg(json_build_object('id', y.id, 'label', y.label, 'starts_on', y.starts_on, 'ends_on', y.ends_on, 'status', y.status) ORDER BY y.starts_on), '[]') FROM core.fiscal_year y),
    'journals', (SELECT json_agg(json_build_object('code', j.code, 'label', j.label, 'kind', j.kind, 'account_no', j.account_no, 'active', j.active, 'system', j.system_only) ORDER BY j.system_only, j.code) FROM core.journal j),
    'codes', (SELECT json_agg(json_build_object('code', c.code, 'label', c.label, 'treatment', c.treatment, 'active', c.active,
                                                'rates', (SELECT coalesce(json_agg(json_build_object('rate', trim_scale(r.rate * 100)::text, 'valid_from', r.valid_from, 'label', r.label) ORDER BY r.valid_from DESC), '[]')
                                                            FROM core.tva_rate r WHERE r.code = c.code)) ORDER BY c.code) FROM core.tva_code c),
    'templates', (SELECT json_agg(json_build_object('code', t.code, 'version', t.version, 'label', t.label, 'journal', t.journal_code, 'active', t.active,
                                                    'lines', (SELECT json_agg(json_build_object('side', l.side, 'account_source', l.account_source, 'account_no', l.account_no, 'account_param', l.account_param,
                                                                                                'allowed_prefix', l.allowed_prefix, 'amount_kind', l.amount_kind, 'with_party', l.with_party) ORDER BY l.line_no)
                                                                FROM core.template_line l WHERE l.template_code = t.code AND l.template_version = t.version)) ORDER BY t.active DESC, t.label, t.code)
                    FROM core.template t WHERE t.version = (SELECT max(x.version) FROM core.template x WHERE x.code = t.code)))
$$;

-- F1.31 (the audit log is not theirs to read: only the settings each role opens, F1.14, F1.15)
CREATE FUNCTION core.setting_changes(object_types text[], object_id text DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_role core.app_role := (SELECT m.role FROM core.me() m);
  v_mine text[] := CASE v_role WHEN 'accountant' THEN ARRAY['party', 'account']
                               WHEN 'finance_manager' THEN ARRAY['party', 'account', 'company', 'journal', 'tva_code', 'tva_rate', 'template', 'bank_account', 'bank_import_profile', 'bank_rule', 'tva_setting',
                                                                 'tva_deadline_rule', 'tva_cash_limit', 'tva_nondeductible_prefix', 'checklist_item'] END;
BEGIN
  IF v_mine IS NULL OR NOT setting_changes.object_types <@ v_mine THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'Not allowed for your role', HINT = 'SYNC-PERM-01';
  END IF;
  RETURN (SELECT coalesce(json_agg(json_build_object('id', x.id, 'at', x.at, 'user', u.full_name, 'action', x.action, 'object_type', x.object_type, 'object_id', x.object_id, 'before', x.before, 'after', x.after)
                                   ORDER BY x.id DESC), '[]')
            FROM (SELECT l.* FROM core.audit_log l
                   WHERE l.category IN ('referential', 'rule') AND l.object_type = ANY (setting_changes.object_types) AND l.user_id IS NOT NULL
                     AND (setting_changes.object_id IS NULL OR l.object_id = setting_changes.object_id)
                   ORDER BY l.id DESC LIMIT 50) x
            LEFT JOIN core.app_user u ON u.id = x.user_id);
END
$$;

RESET ROLE;

-- the engine reads the audit log (R.20)
ALTER FUNCTION core.setting_changes(text[], text) OWNER TO sync_engine;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION core.party_list(text, boolean), core.party_update(uuid, jsonb), core.account_list(), core.account_create(text, text), core.account_update(text, text, boolean), core.settings(),
  core.setting_changes(text[], text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.party_list(text, boolean), core.account_list() TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION core.party_update(uuid, jsonb), core.account_create(text, text), core.account_update(text, text, boolean), core.setting_changes(text[], text) TO accountant, finance_manager;
GRANT EXECUTE ON FUNCTION core.settings() TO finance_manager;

-- migrate:down
