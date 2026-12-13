CREATE FUNCTION test."P3-5 seeds write one audit row each, signed by system"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT results_eq($q$SELECT l.action, l.object_id, u.role::text, l.prev_hash IS NULL FROM core.audit_log l LEFT JOIN core.app_user u ON u.id = l.user_id ORDER BY l.id LIMIT 2$q$,
                         $q$VALUES ('seed', 'ref_cgnc', 'system', true), ('seed', 'ref_rules', 'system', false)$q$, 'the first two rows');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE action = 'seed'), 2::bigint, 'two in all');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE action IN ('account_insert', 'journal_insert', 'tva_code_insert', 'tva_rate_insert', 'template_insert')),
                 0::bigint, 'no row per seeded row');
  RETURN NEXT is((SELECT (after ->> 'accounts')::int FROM core.audit_log WHERE object_id = 'ref_cgnc'),
                 (SELECT count(*)::int FROM core.account WHERE created_by IS NULL), 'the count is right');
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
  RETURN NEXT is((SELECT count(*) FROM core.template WHERE active), 15::bigint, 'fifteen templates');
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
              ('EXO_D', 0, '2020-01-01'), ('EXO', 0, '2020-01-01'), ('EXPORT', 0, '2020-01-01'), ('SUSP', 0, '2020-01-01'), ('HC', 0, '2020-01-01')$q$,
    'rates');
  RETURN NEXT isnt((t.run('salma', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label) VALUES ('AN', '2025-06-10', 'x')$q$)).code,
                   NULL, 'no draft in AN by an accountant');
END $$;
