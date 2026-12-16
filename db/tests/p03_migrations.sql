CREATE FUNCTION test."P3-5 seeds write one audit row each, signed by system"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT results_eq($q$SELECT l.action, l.object_id, u.role::text, l.prev_hash IS NULL FROM core.audit_log l LEFT JOIN core.app_user u ON u.id = l.user_id ORDER BY l.id LIMIT 2$q$,
                         $q$VALUES ('seed', 'ref_cgnc', 'system', true), ('seed', 'ref_rules', 'system', false)$q$, 'the first two rows');
  RETURN NEXT results_eq($q$SELECT object_id FROM core.audit_log WHERE action = 'seed' ORDER BY id$q$,
                         $q$VALUES ('ref_cgnc'), ('ref_rules'), ('ref_fixes'), ('tva'), ('close'), ('rep'), ('rep_fixes'), ('ref_report_accounts'), ('rep_layout_rules'), ('cmd')$q$, 'one per seed migration, the TVA defaults, the checklist and the command words included');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE action IN ('account_insert', 'journal_insert', 'tva_code_insert', 'tva_rate_insert', 'template_insert')),
                 0::bigint, 'no row per seeded row');
  RETURN NEXT is((SELECT (after ->> 'accounts')::int FROM core.audit_log WHERE object_id = 'ref_report_accounts'),
                 (SELECT count(*)::int FROM core.account WHERE created_by IS NULL), 'the count is right');
  RETURN NEXT is((SELECT after FROM core.audit_log WHERE object_id = 'tva'),
                 '{"cash_limits": 1, "account_roles": 5, "deadline_rules": 1, "nondeductible_prefixes": 1}'::jsonb, 'the TVA defaults counted');
END $$;

CREATE FUNCTION test."P3-6 every seeded template is valid and balances"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  x     record;
  lines jsonb;
  p     jsonb;
  r     t.result;
BEGIN
  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('both', 'Medina', true, '000000000000194');
  RETURN NEXT is((SELECT count(*) FROM core.template WHERE active), 14::bigint, 'fourteen active templates (TVA_NONDED retired)');
  FOR x IN SELECT t.code, t.label, t.journal_code FROM core.template t WHERE t.active AND t.created_by IS NULL ORDER BY t.code LOOP
    SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object('side', l.side, 'account_source', l.account_source, 'account_no', l.account_no,
             'account_param', l.account_param, 'allowed_prefix', l.allowed_prefix, 'amount_kind', l.amount_kind, 'with_party', l.with_party)) ORDER BY l.line_no)
      INTO lines FROM core.template_line l WHERE l.template_code = x.code AND l.template_version = 1;
    RETURN NEXT is((t.run('kenza', format('SELECT core.template_publish(%L, %L, %L, %L)', x.code, x.label, x.journal_code, lines))).code, NULL, x.code || ': republished');
    p := jsonb_build_object('date', '2025-06-10', 'party_id', t.party('Medina'), 'piece_ref', 'P-1', 'label', x.code);
    IF lines @> '[{"amount_kind": "amount"}]' THEN
      p := p || '{"amount": 100, "tva_code": "T20", "accounts": {"expense": "6131"}}';
    ELSE
      p := p || '{"items": [{"ht": 100, "tva_code": "T20", "accounts": {"expense": "6131", "asset": "2340", "revenue": "7111"}}]}';
    END IF;
    r := t.run('salma', format('SELECT sum(debit) = sum(credit) AND count(*) >= 2 AND sum(debit) > 0 FROM core.template_preview(%L, %L)', x.code, p));
    RETURN NEXT is(coalesce(r.value, r.code || ' ' || r.message), 'true', x.code || ': balanced');
  END LOOP;
END $$;

CREATE FUNCTION test."P3-7 seeded journals and rates are those of the rules"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT set_eq($q$SELECT code, kind, account_no, system_only FROM core.journal$q$,
    $q$VALUES ('ACH', 'purchases', NULL, false), ('VTE', 'sales', NULL, false), ('BQ', 'bank', '5141', false),
              ('CAI', 'cash', '5161', false), ('OD', 'general', NULL, false), ('AN', 'opening', NULL, true)$q$, 'journals');
  RETURN NEXT set_eq($q$SELECT code, rate, valid_from FROM core.tva_rate$q$,
    $q$VALUES ('T20', 0.20, '2020-01-01'::date), ('T10', 0.10, '2020-01-01'),
              ('T14', 0.14, '2020-01-01'), ('T14', 0.16, '2024-01-01'), ('T14', 0.18, '2025-01-01'), ('T14', 0.20, '2026-01-01'),
              ('T7', 0.07, '2020-01-01'), ('T7', 0.08, '2024-01-01'), ('T7', 0.09, '2025-01-01'), ('T7', 0.10, '2026-01-01'),
              ('T14_TR', 0.14, '2020-01-01'), ('T14_TR', 0.13, '2024-01-01'), ('T14_TR', 0.12, '2025-01-01'), ('T14_TR', 0.10, '2026-01-01'),
              ('T14_RI', 0.14, '2020-01-01'), ('T14_RI', 0.12, '2024-01-01'), ('T14_RI', 0.10, '2025-01-01'),
              ('T7_EM', 0.07, '2020-01-01'), ('T7_EM', 0.11, '2024-01-01'), ('T7_EM', 0.15, '2025-01-01'), ('T7_EM', 0.20, '2026-01-01'),
              ('EXO_D', 0, '2020-01-01'), ('EXO', 0, '2020-01-01'), ('EXPORT', 0, '2020-01-01'), ('SUSP', 0, '2020-01-01'), ('HC', 0, '2020-01-01')$q$,
    'rates');
  RETURN NEXT isnt((t.run('salma', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label) VALUES ('AN', '2025-06-10', 'x')$q$)).code,
                   NULL, 'no draft in AN by an accountant');
END $$;

CREATE FUNCTION test."P3-8 the seeds give the CGNC labels and every LF 2024 schedule"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT results_eq($q$SELECT number, label FROM core.account WHERE number IN ('2832', '2833', '6111') ORDER BY number$q$,
    $q$VALUES ('2832', 'Amortissements des constructions'), ('2833', 'Amortissements des installations techniques, matériel et outillage'),
              ('6111', 'Achats de marchandises (groupe A)')$q$, '2832 is buildings, 2833 equipment, official labels');
  RETURN NEXT is((t.preview(t.purchase(jsonb_build_array(t.item(1000, 'T14_TR', '6142'))))).value,
                 '6142 T14_TR D 1000.00 | 34552 T14_TR D 120.00 | 4411 C 1120.00', 'road freight in 2025: 12 %');
  RETURN NEXT is((SELECT active FROM core.template WHERE code = 'TVA_NONDED'), false, 'TVA_NONDED retired');
END $$;
