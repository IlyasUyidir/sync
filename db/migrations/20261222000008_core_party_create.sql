-- migrate:up

-- A party made while a paper waits (F2.8), in one call; the parties the fields choose from come with their ICE (C7.29);
-- a document's drafts and entries are found by index, since every item of the Inbox asks for them (F2.4).
-- Rules: docs/build/core/referentials.md (C4.11), docs/build/core/drafts.md.

SET LOCAL ROLE sync_owner;

-- C4.11 (as the caller: R.40's policies, and the checks of C4.2 to C4.7 in the table's trigger)
CREATE FUNCTION core.party_create(party jsonb) RETURNS uuid
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  p       jsonb := party_create.party;
  v_ice   text;
  v_days  int;
  v_other text;
  v_id    uuid;
BEGIN
  IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'party must be an object';
  END IF;
  SELECT k INTO v_other FROM jsonb_object_keys(p) k
   WHERE k NOT IN ('kind', 'name', 'ice', 'if_number', 'rc_number', 'address', 'city', 'contact_name', 'email', 'phone',
                   'payment_terms_days', 'sector_decree_ref') LIMIT 1;
  IF v_other IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = format('A party has no %s', v_other);
  END IF;
  IF coalesce(btrim(p ->> 'name'), '') = '' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'The name is required';
  END IF;
  IF coalesce(p ->> 'kind', '') NOT IN ('customer', 'supplier', 'both') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'kind must be customer, supplier or both';
  END IF;
  -- C4.4 (its column would cut or pad it before the trigger reads it)
  v_ice := nullif(regexp_replace(p ->> 'ice', '[[:space:]]', '', 'g'), '');
  IF v_ice !~ '^[0-9]{15}$' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'ICE must be 15 digits for a professional party', HINT = 'SYNC-REF-03';
  END IF;
  -- C4.7
  IF p ->> 'payment_terms_days' !~ '^[0-9]{1,3}$' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = 'Payment terms must be 0 to 120 days, or up to 180 with a sector decree', HINT = 'SYNC-REF-06';
  END IF;
  v_days := coalesce((p ->> 'payment_terms_days')::int, 60);
  INSERT INTO core.party (kind, name, is_professional, ice, if_number, rc_number, address, city, contact_name, email, phone,
                          payment_terms_days, sector_decree_ref)
  -- C4.6
  VALUES (p ->> 'kind', btrim(p ->> 'name'), v_ice IS NOT NULL, v_ice, nullif(btrim(p ->> 'if_number'), ''), nullif(btrim(p ->> 'rc_number'), ''),
          nullif(btrim(p ->> 'address'), ''), nullif(btrim(p ->> 'city'), ''), nullif(btrim(p ->> 'contact_name'), ''),
          nullif(btrim(p ->> 'email'), ''), nullif(btrim(p ->> 'phone'), ''), v_days, nullif(btrim(p ->> 'sector_decree_ref'), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

REVOKE EXECUTE ON FUNCTION core.party_create(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.party_create(jsonb) TO accountant, finance_manager;

CREATE OR REPLACE FUNCTION core.draft_form() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
BEGIN ATOMIC
  SELECT json_build_object(
    'today', core.today(),
    'journals', (SELECT coalesce(json_agg(json_build_object('code', j.code, 'label', j.label, 'kind', j.kind, 'account_no', j.account_no)
                   ORDER BY array_position(ARRAY['purchases', 'sales', 'bank', 'cash', 'general'], j.kind), j.code), '[]')
                   FROM core.journal j WHERE j.active AND NOT j.system_only),
    -- C3.8
    'accounts', (SELECT coalesce(json_agg(json_build_object('number', a.number, 'label', a.label, 'needs_party', a.needs_party) ORDER BY a.number), '[]')
                   FROM core.account a WHERE a.active AND NOT EXISTS (SELECT 1 FROM core.account s WHERE s.parent = a.number)),
    'parties', (SELECT coalesce(json_agg(json_build_object('id', p.id, 'name', p.name, 'kind', p.kind, 'ice', btrim(p.ice)) ORDER BY lower(p.name), p.id), '[]')
                  FROM core.party p WHERE p.active),
    'tax_codes', (SELECT coalesce(json_agg(json_build_object('code', c.code, 'label', c.label) ORDER BY c.code), '[]')
                    FROM core.tva_code c WHERE c.active),
    -- the templates in the seeds' order (C6.18), then the added ones; without those another screen fills in
    'templates', (
      SELECT coalesce(json_agg(json_build_object(
               'code', t.code, 'label', t.label, 'journal', t.journal_code, 'kind', j.kind,
               -- C6.33 (items, or one amount)
               'items', NOT l.amounts, 'party', l.party, 'tva', NOT l.amounts OR l.advance, 'accounts', l.params, 'debit', l.debit, 'credit', l.credit)
               ORDER BY array_position(ARRAY['PUR_EXP', 'PUR_ASSET', 'PUR_CASH', 'PUR_CREDIT', 'BANK_FEE', 'SUPP_PAY', 'SUPP_PAY_CASH', 'CUST_PAY',
                                             'CUST_PAY_CASH', 'CUST_ADVANCE'], t.code), t.code), '[]')
        FROM core.template t
        JOIN core.journal j ON j.code = t.journal_code
        CROSS JOIN LATERAL (
          SELECT bool_or(tl.amount_kind = 'amount') AS amounts,
                 -- who its party is (N.8): a purchase's supplier, else as the account of its line says; `any` when nothing does
                 CASE WHEN bool_or(tl.with_party) THEN
                   CASE WHEN bool_or(tl.with_party AND x.account ~ '^(3421|4421)') THEN 'customer'
                        WHEN bool_or(tl.with_party AND x.account ~ '^(4411|4481)' OR tl.amount_kind = 'tva' AND x.account LIKE '3455%') THEN 'supplier'
                        ELSE 'any' END END AS party,
                 -- C6.30
                 bool_or(tl.amount_kind = 'amount' AND tl.side = 'C' AND tl.account_source = 'fixed' AND tl.account_no LIKE '4421%') AS advance,
                 coalesce(json_agg(json_build_object('param', tl.account_param, 'prefix', tl.allowed_prefix) ORDER BY tl.line_no)
                            FILTER (WHERE tl.account_source = 'param'), '[]') AS params,
                 coalesce(json_agg(x.account ORDER BY tl.line_no) FILTER (WHERE tl.side = 'D'), '[]') AS debit,
                 coalesce(json_agg(x.account ORDER BY tl.line_no) FILTER (WHERE tl.side = 'C'), '[]') AS credit
            FROM core.template_line tl
           CROSS JOIN LATERAL (SELECT CASE tl.account_source WHEN 'fixed' THEN tl.account_no WHEN 'journal' THEN j.account_no ELSE tl.allowed_prefix || '…' END AS account) x
           WHERE tl.template_code = t.code AND tl.template_version = t.version) l
       WHERE t.active AND t.code NOT IN ('SALE', 'SALE_CREDIT', 'ADVANCE_APPLY', 'TVA_PAY')));
END;

-- F2.4
CREATE INDEX entry_document_idx ON core.entry (document_id) WHERE document_id IS NOT NULL;
CREATE INDEX draft_entry_document_idx ON core.draft_entry (document_id) WHERE document_id IS NOT NULL;

RESET ROLE;

-- migrate:down
