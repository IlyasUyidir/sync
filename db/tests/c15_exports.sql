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
      ('omar',  'trial_balance', '{"as_of": "2025-06-30", "date_to": "2025-12-31"}', 'SYNC-REP-01'),
      ('omar',  'trial_balance', jsonb_build_object('year_id', (SELECT id FROM core.fiscal_year WHERE label = '2025'), 'date_from', '2025-02-01')::text, 'SYNC-REP-01'),
      ('omar',  'trial_balance', jsonb_build_object('year_id', (SELECT id FROM core.fiscal_year WHERE label = '2025'), 'date_to', '2025-06-30')::text, 'SYNC-REP-01'),
      ('ilyas', 'security_log',  jsonb_build_object('year_id', (SELECT id FROM core.fiscal_year WHERE label = '2025'))::text, 'SYNC-REP-01'),
      ('ilyas', 'security_log',  '{"year_id": 99999}', 'SYNC-REP-01'),
      ('ilyas', 'security_log',  '{"date_from": "2020-01-01", "date_to": "2020-12-31"}', NULL),
      ('salma', 'invoice',       '{}', 'SYNC-EXP-04'),
      ('salma', 'invoice',       '{"invoice_id": ""}', 'SYNC-EXP-04'),
      ('salma', 'invoice',       '{"invoice_id": "   "}', 'SYNC-EXP-04'),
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
      -- the role decision only: what follows it (the period, the plugins' checks) is tested where it is decided
      RETURN NEXT is(code IS NOT DISTINCT FROM 'SYNC-EXP-01', who <> ALL (x.allowed), x.k || ' by ' || who);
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

CREATE FUNCTION test."C15-8 an export's period lies in its year"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y  int := (SELECT id FROM core.fiscal_year WHERE label = '2025');
  x  record;
  n  bigint;
  ex bigint;
BEGIN
  RETURN NEXT is((t.run('salma', t.export('trial_balance', jsonb_build_object('year_id', y, 'date_from', '2024-12-01', 'date_to', '2024-12-31')))).code,
                 'SYNC-REP-01', 'dates outside the year named');
  RETURN NEXT is((t.run('salma', t.export('trial_balance', jsonb_build_object('date_from', '2025-06-30', 'date_to', '2025-06-01')))).code,
                 'SYNC-REP-01', 'reversed dates');
  -- the kinds with no fiscal year: the same audited refusal, no export row
  FOR x IN SELECT * FROM (VALUES ('kenza', 'party_data'), ('omar', 'audit_extract'), ('ilyas', 'security_log')) v(who, k) LOOP
    n := coalesce((SELECT max(id) FROM core.audit_log), 0);
    ex := (SELECT count(*) FROM core.export_log);
    RETURN NEXT is((t.run(x.who, t.export(x.k, '{"date_from": "2025-06-30", "date_to": "2025-06-01"}'))).code, 'SYNC-REP-01', x.k || ': reversed dates');
    RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE id > n AND category = 'refusal' AND action = 'export_log' AND reason LIKE 'SYNC-REP-01 %'),
                   1::bigint, x.k || ': one refusal row');
    RETURN NEXT is((SELECT count(*) FROM core.export_log), ex, x.k || ': no export row');
  END LOOP;
  RETURN NEXT is((t.run('salma', t.export('trial_balance', jsonb_build_object('year_id', y, 'as_of', '2024-06-30')))).code,
                 'SYNC-REP-01', 'an as_of outside the year named');
  RETURN NEXT is((t.run('salma', t.export('bilan', jsonb_build_object('year_id', y, 'as_of', '2025-06-30', 'date_to', '2025-12-31')))).code,
                 'SYNC-REP-01', 'an as_of with an end of its own');
  RETURN NEXT is((t.run('salma', t.export('cpc', jsonb_build_object('year_id', y, 'as_of', '2025-06-30')))).code, 'SYNC-REP-01', 'a CPC to June');
  RETURN NEXT is((t.run('salma', t.export('inventory_book', jsonb_build_object('year_id', y, 'date_from', '2025-04-01', 'date_to', '2025-06-30')))).code,
                 'SYNC-REP-01', 'an inventory book of one quarter');
  RETURN NEXT is((t.run('salma', t.export('bilan', jsonb_build_object('date_from', '2025-04-01', 'date_to', '2025-12-31')))).code,
                 'SYNC-REP-01', 'a bilan from April');
  RETURN NEXT is((t.run('salma', t.export('cpc', jsonb_build_object('year_id', y)))).code, NULL, 'a CPC of its whole year');
  RETURN NEXT is((SELECT concat_ws(' ', s ->> 'period_from', s ->> 'period_to')
                    FROM (SELECT t.must('salma', t.export('bilan', jsonb_build_object('year_id', y, 'as_of', '2025-06-30')))::json s) x),
                 '2025-01-01 2025-06-30', 'an as_of ends the period, which starts with the year');
  RETURN NEXT is((t.run('salma', t.export('trial_balance', '{"year_id": 99999}'))).code, 'P0002', 'an unknown year: not found');
END $$;

-- C15-9: an export check that refuses a journal export and records the seal it was given.
-- It also records how many export rows exist while it runs, and the period it was given.
CREATE TABLE t.seen (seal bigint, export_rows bigint, period text);
GRANT USAGE ON SCHEMA t TO sync_engine;
CREATE FUNCTION t.export_stub(kind text, params jsonb, upto_seal bigint) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
AS $$
BEGIN
  INSERT INTO t.seen VALUES (upto_seal, (SELECT count(*) FROM core.export_log), concat_ws(' ', params ->> 'year_id', params ->> 'date_from', params ->> 'date_to'));
  IF kind = 'journal' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'Choose a period with a statement layout', HINT = 'SYNC-REP-03';
  END IF;
END
$$;
GRANT EXECUTE ON FUNCTION t.export_stub(text, jsonb, bigint) TO sync_engine;

CREATE FUNCTION test."C15-9 an export check refuses before anything is written"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n  bigint;
  ex bigint := (SELECT count(*) FROM core.export_log);
  st json;
BEGIN
  INSERT INTO core.export_check (code, plugin, fn) VALUES ('stub', 'rep', 't.export_stub(text, jsonb, bigint)');
  PERFORM t.posted('2025-06-10');
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('salma', t.export('journal', '{"date_from": "2025-01-01", "date_to": "2025-06-30"}'))).code, 'SYNC-REP-03', 'its code');
  RETURN NEXT results_eq(format('SELECT category, action FROM core.audit_log WHERE id > %s', n), $q$VALUES ('refusal', 'export_log')$q$, 'one refusal row');
  RETURN NEXT is((SELECT count(*) FROM core.export_log), ex, 'no export row');
  DELETE FROM t.seen;
  st := t.must('salma', t.export('trial_balance'))::json;
  RETURN NEXT is((SELECT array_agg(seal) FROM t.seen), ARRAY[(st ->> 'upto_seal')::bigint], 'the check got the stamp''s seal');
  RETURN NEXT is((SELECT array_agg(export_rows) FROM t.seen), ARRAY[ex], 'before the export row was written');
  RETURN NEXT is((SELECT array_agg(period) FROM t.seen), ARRAY[concat_ws(' ', (SELECT id FROM core.fiscal_year WHERE label = '2025'), st ->> 'period_from', st ->> 'period_to')],
                 'and the stamp''s period');
  -- a check whose function is dropped (a migration fault)
  ex := (SELECT count(*) FROM core.export_log);
  CREATE FUNCTION t.gone(kind text, params jsonb, upto_seal bigint) RETURNS void LANGUAGE plpgsql AS 'BEGIN END';
  INSERT INTO core.export_check (code, plugin, fn) VALUES ('stub_gone', 'rep', 't.gone(text, jsonb, bigint)');
  DROP FUNCTION t.gone(text, jsonb, bigint);
  RETURN NEXT is((t.run('salma', t.export('trial_balance'))).code, '42883', 'a lost check: an error');
  RETURN NEXT is((SELECT count(*) FROM core.export_log), ex, 'and no export row');
END $$;
