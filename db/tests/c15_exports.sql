CREATE FUNCTION t.export(kind text DEFAULT 'trial_balance', params jsonb DEFAULT '{"date_from": "2025-01-01", "date_to": "2025-06-30"}') RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('SELECT core.export_log(%L, %L)', kind, params);

CREATE FUNCTION test."C15-2 the stamp carries the chain head"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  h text;
BEGIN
  PERFORM t.posted('2025-06-10');
  PERFORM t.posted('2025-06-11');
  s := t.must('omar', t.export());
  h := t.must('omar', $q$SELECT head_id || ' ' || encode(head_hash, 'hex') FROM core.verify_integrity() WHERE chain = 'ledger'$q$);
  RETURN NEXT is(concat_ws(' ', s ->> 'upto_seal', s ->> 'head_hash'), h, 'same id and hash as the check');
  RETURN NEXT is(concat_ws(' ', s ->> 'user_name', s ->> 'role', s ->> 'kind', s ->> 'period_from', s ->> 'period_to'),
                 'Omar auditor trial_balance 2025-01-01 2025-06-30', 'who, what, when');
END $$;

CREATE FUNCTION test."C15-3 one export writes one audit row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  last bigint := (SELECT max(id) FROM core.audit_log);
  s    jsonb := t.must('omar', t.export());
BEGIN
  RETURN NEXT results_eq(format('SELECT category, object_id, after -> ''params'' FROM core.audit_log WHERE id > %s', last),
    format('VALUES (''export'', %L, %L::jsonb)', s ->> 'export_id', '{"date_from": "2025-01-01", "date_to": "2025-06-30"}'), 'with its parameters');
  RETURN NEXT is((SELECT count(*) FROM core.export_log), 1::bigint, 'one export row');
END $$;

CREATE FUNCTION test."C15-4 an export names its period or its invoice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  x record;
BEGIN
  FOR x IN SELECT * FROM (VALUES
      ('omar',  'trial_balance', '{}', 'SYNC-REP-01'),
      ('omar',  'trial_balance', '{"date_from": "2025-01-01"}', 'SYNC-REP-01'),
      ('omar',  'trial_balance', '{"date_to": "2025-06-30"}', 'SYNC-REP-01'),
      ('omar',  'trial_balance', '{"date_from": "2025-06-30", "date_to": "2025-01-01"}', 'SYNC-REP-01'),
      ('omar',  'trial_balance', '{"date_from": "2025-06-01", "date_to": "2026-01-01"}', 'SYNC-REP-01'),
      ('omar',  'trial_balance', '{"as_of": "2030-01-01"}', 'SYNC-REP-01'),
      ('omar',  'trial_balance', '{"as_of": "2025-06-30"}', NULL),
      ('omar',  'trial_balance', '{"as_of": "2025-06-30", "with_drafts": true}', 'SYNC-EXP-02'),
      ('salma', 'invoice',       '{}', 'SYNC-EXP-04'),
      ('salma', 'invoice',       '{"invoice_id": ""}', 'SYNC-EXP-04'),
      ('salma', 'invoice',       '{"invoice_id": "7"}', NULL),
      ('omar',  'audit_extract', '{}', NULL)) v(who, kind, params, code) LOOP
    RETURN NEXT is((t.run(x.who, t.export(x.kind, x.params::jsonb))).code, x.code, x.kind || ' ' || x.params);
  END LOOP;
END $$;

CREATE FUNCTION test."C15-6 an export before any entry stays empty"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb := t.must('omar', t.export());
  q text := $q$SELECT count(*) FROM core.trial_balance('2025-01-01', '2025-06-30', false, %s) WHERE account_no IS NOT NULL$q$;
BEGIN
  RETURN NEXT is(s ->> 'upto_seal', '0', 'stamped 0');
  PERFORM t.posted('2025-06-10');
  RETURN NEXT is(t.must('omar', format(q, s ->> 'upto_seal')), '0', 'regenerated: no account');
  RETURN NEXT is(t.must('omar', format(q, 'NULL')), '2', 'without the stamp: two');
END $$;

-- The matrix of F11.11–F11.22, written out here rather than read from the table it checks.
CREATE FUNCTION test."C15-1 each export kind is refused outside its roles"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  books  text[] := ARRAY['salma', 'kenza', 'omar'];
  x      record;
  who    text;
  code   text;
BEGIN
  FOR x IN SELECT k, CASE k WHEN 'party_data' THEN ARRAY['kenza'] WHEN 'audit_extract' THEN ARRAY['omar']
                            WHEN 'security_log' THEN ARRAY['ilyas'] ELSE books END AS allowed
             FROM unnest(ARRAY['trial_balance', 'general_ledger', 'journal', 'cpc', 'bilan', 'tva_return', 'aged_balance', 'bank_reconciliation',
                         'invoice', 'ledger_csv', 'inventory_book', 'party_data', 'audit_extract', 'security_log']) k LOOP
    FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar', 'ilyas'] LOOP
      code := (t.run(who, t.export(x.k, '{"date_from": "2025-01-01", "date_to": "2025-06-30", "invoice_id": "1"}'))).code;
      RETURN NEXT is(code, CASE WHEN who = ANY (x.allowed) THEN NULL ELSE 'SYNC-EXP-01' END, x.k || ' by ' || who);
    END LOOP;
  END LOOP;
END $$;

CREATE FUNCTION test."C15-7 an invoice id in capitals is the same invoice"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i text := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
BEGIN
  PERFORM t.must('salma', t.export('invoice', jsonb_build_object('invoice_id', i)));
  PERFORM t.must('salma', t.export('invoice', jsonb_build_object('invoice_id', upper(i))));
  PERFORM t.must('salma', t.export('invoice', jsonb_build_object('invoice_id', ' ' || i || ' ')));
  RETURN NEXT is((SELECT string_agg(copy_no::text, ' ' ORDER BY id) FROM core.export_log WHERE kind = 'invoice'), '1 2 3', 'copies 1, 2, 3');
END $$;
