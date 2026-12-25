-- Reports (features/reports.md).

INSERT INTO core.party (kind, name, is_professional, ice) VALUES
  ('customer', 'Souk', true, '000000000000388'), ('customer', 'Medina', true, '000000000000194');

-- ---------------------------------------------------------------- helpers of this file

CREATE FUNCTION t.today(d date) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.company SET demo_today = d;
END;

-- An entry written by hand, posted: lines [[account, debit, credit, party name]].
CREATE FUNCTION t.hand(on_date date, lines jsonb, journal text DEFAULT 'OD') RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''By hand'', ''H-1'') RETURNING id', journal, on_date));
BEGIN
  PERFORM t.must('aya', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, party_id) SELECT %L, n, l ->> 0, (l ->> 1)::numeric, (l ->> 2)::numeric, (l ->> 3)::uuid FROM jsonb_array_elements(%L) WITH ORDINALITY x(l, n)',
    d, (SELECT jsonb_agg(CASE WHEN l ->> 3 IS NULL THEN l ELSE jsonb_set(l, '{3}', to_jsonb(t.party(l ->> 3))) END ORDER BY n)
          FROM jsonb_array_elements(lines) WITH ORDINALITY x(l, n))));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d))::bigint;
END
$$;

CREATE FUNCTION t.y(label text DEFAULT '2025') RETURNS int
  LANGUAGE sql STABLE
  RETURN (SELECT id FROM core.fiscal_year WHERE fiscal_year.label = y.label);

CREATE FUNCTION t.seal() RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT coalesce(max(id), 0) FROM core.entry_seal);

-- A report as text, read as Aya: its rows joined by ' | ', each row's columns by spaces.
CREATE FUNCTION t.rep(q text) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format($f$SELECT string_agg(concat_ws(' ', VARIADIC (SELECT array_agg(v) FROM json_each_text(row_to_json(x)) j(k, v))), ' | ') FROM (%s) x$f$, q));

-- Lines of the bilan with an amount: code gross/amort/net.
CREATE FUNCTION t.bilan(year_label text DEFAULT '2025', as_of date DEFAULT NULL, seal bigint DEFAULT NULL) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format($q$SELECT string_agg(line_code || ' ' || concat_ws('/', gross, amort, net), ' | ')
                                    FROM rep.bilan(%s, %L, %L) WHERE kind = 'rubric' AND net <> 0$q$, t.y(year_label), as_of, seal));

CREATE FUNCTION t.line(year_label text, code text, as_of date DEFAULT NULL) RETURNS numeric
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT net FROM rep.bilan(%s, %L) WHERE line_code = %L', t.y(year_label), as_of, code))::numeric;

CREATE FUNCTION t.export(kind text, params jsonb) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('SELECT core.export_log(%L, %L)', kind, params);

-- ---------------------------------------------------------------- tests

CREATE FUNCTION test."F7-1 trial balance by month and level, one total, unbounded totals"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  tb text := 'SELECT * FROM rep.trial_balance(%s, %L, %L, %L)';
BEGIN
  PERFORM t.hand('2025-01-10', '[["5161", 100, 0], ["1111", 0, 100]]');
  PERFORM t.hand('2025-02-10', '[["6111", 30, 0], ["5161", 0, 30]]');
  RETURN NEXT is(t.rep(format(tb, t.y(), '2025-02-01', '2025-02-28', 'full')),
                 '1111 Capital social -100.00 0.00 0.00 -100.00 | 5161 Caisses 100.00 0.00 30.00 70.00 | 6111 Achats de marchandises (groupe A) 0.00 30.00 0.00 30.00 | Total 0.00 30.00 30.00 0.00',
                 'February: openings, movements, closings and one total row');
  RETURN NEXT is(t.rep(format(tb, t.y(), '2025-01-01', '2025-02-28', '2')),
                 '11 0.00 0.00 100.00 -100.00 | 51 0.00 100.00 30.00 70.00 | 61 0.00 30.00 0.00 30.00 | Total 0.00 130.00 130.00 0.00',
                 'by 2 digits: each exact row counted once');
  PERFORM t.hand('2025-03-10', '[["5161", 600000000000, 0], ["1111", 0, 600000000000]]');
  PERFORM t.hand('2025-03-11', '[["5161", 600000000000, 0], ["1111", 0, 600000000000]]');
  RETURN NEXT is(t.must('aya', format('SELECT closing FROM rep.trial_balance(%s, NULL, NULL) WHERE account_no = ''5161''', t.y())),
                 '1200000000070.00', 'a total past the line limit');
END $$;

CREATE FUNCTION test."F7-2 every seeded account has one rubric, on the side its sign belongs to"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((SELECT string_agg(a.number, ', ') FROM core.account a
                   WHERE core.is_postable(a.number) AND a.class BETWEEN 1 AND 7 AND a.number NOT IN ('1191', '1199')
                     AND (rep.map_of(CASE WHEN a.class IN (6, 7) THEN 'cpc' ELSE 'bilan' END, 1, a.number)).account_prefix IS NULL),
                 NULL, 'no seeded account without a rubric');
  RETURN NEXT is((SELECT count(*) FROM rep.layout_map m WHERE m.account_prefix LIKE '119%'), 0::bigint, 'none for 1191 and 1199');
  RETURN NEXT is((SELECT string_agg(m.account_prefix, ', ') FROM rep.layout_map m
                   JOIN rep.layout_line d ON (d.layout_code, d.layout_version, d.line_code) = (m.layout_code, m.layout_version, m.debit_line)
                   JOIN rep.layout_line c ON (c.layout_code, c.layout_version, c.line_code) = (m.layout_code, m.layout_version, m.credit_line)
                  WHERE m.debit_line <> m.credit_line AND (d.side <> 'actif' OR c.side <> 'passif')),
                 NULL, 'a split row sends a debit to assets and a credit to liabilities');
  RETURN NEXT is((SELECT count(*) FROM rep.layout_line WHERE kind = 'rubric'
                   AND line_code NOT IN (SELECT debit_line FROM rep.layout_map UNION SELECT credit_line FROM rep.layout_map UNION SELECT 'P_RESULTAT' UNION SELECT 'P_VERSE')),
                 0::bigint, 'every rubric is reachable');
  RETURN NEXT is((t.run('aya', $q$INSERT INTO rep.layout (code, version, valid_from) VALUES ('cpc', 9, '2025-01-01')$q$)).code, '42501',
                 'the app cannot write a layout');
  RETURN NEXT is((SELECT count(*) FROM rep.layout l WHERE l.code = 'bilan'
                     AND (SELECT count(*) FROM rep.layout_line x WHERE (x.layout_code, x.layout_version) = (l.code, l.version)
                                                                   AND x.line_code IN ('A_TG', 'P_TG')) <> 2),
                 0::bigint, 'every bilan layout has both grand totals');
  RETURN NEXT is((SELECT string_agg(x.line_code || ' ' || f, ', ') FROM rep.layout_line x
                   CROSS JOIN LATERAL regexp_split_to_table(btrim(x.formula), '\s+') f
                  WHERE x.kind = 'total' AND (f !~ '^[+-]' OR NOT EXISTS (
                          SELECT 1 FROM rep.layout_line y WHERE (y.layout_code, y.layout_version, y.line_code) = (x.layout_code, x.layout_version, substr(f, 2))))),
                 NULL, 'formulas name lines of their own layout');
  RETURN NEXT is((SELECT string_agg(a || ' ' || (rep.map_of('bilan', 1, a)).debit_line, ' | ') FROM unnest(ARRAY['29411', '29481', '29511', '29581', '2711', '2721', '1711', '1721']) a),
                 '29411 A_PRETS | 29481 A_ACF | 29511 A_TP | 29581 A_ATI | 2711 A_ECA1 | 2721 A_ECA2 | 1711 P_ECP1 | 1721 P_ECP2',
                 'provisions and conversion differences by their own prefix');
  RETURN NEXT is((rep.map_of('bilan', 1, '3945')).account_prefix, NULL, 'no rubric for 3945, which the CGNC does not have');
  RETURN NEXT is((rep.map_of('bilan', 1, '3946')).debit_line, 'A_ASSOC', '3946 keeps its own');
  -- layouts changed as a migration would; the foreign keys between them check as their owner
  GRANT UPDATE ON rep.layout_line, rep.layout_map TO sync_rep;
  RETURN NEXT throws_ok($q$INSERT INTO rep.layout_map (layout_code, layout_version, account_prefix, debit_line, credit_line) VALUES ('cpc', 1, '7111', 'C_PE', 'C_PE')$q$,
                        '23503', NULL, 'a map row cannot name a total');
  RETURN NEXT throws_ok($q$UPDATE rep.layout_line SET kind = 'total', formula = '+A_FP' WHERE layout_code = 'bilan' AND layout_version = 1 AND line_code = 'A_CR'$q$,
                        '23503', NULL, 'a mapped rubric cannot become a total');
END $$;

CREATE FUNCTION test."F7-3 a small year's bilan balances; its result is the CPC's, and June's own"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.today('2025-12-31');
  PERFORM t.hand('2025-01-10', '[["5141", 1000, 0], ["1111", 0, 1000]]', 'BQ');
  PERFORM t.hand('2025-03-10', '[["5161", 100, 0], ["7111", 0, 100]]');
  PERFORM t.hand('2025-10-10', '[["6111", 60, 0], ["5161", 0, 60]]');
  RETURN NEXT is(t.bilan(), 'A_BANQ 1000.00/0.00/1000.00 | A_CAISSE 40.00/0.00/40.00 | P_CAP 1000.00 | P_VERSE 1000.00 | P_RESULTAT 40.00', 'year end');
  RETURN NEXT is(t.line('2025', 'A_TG') || '/' || t.line('2025', 'P_TG'), '1040.00/1040.00', 'it balances');
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(line_code || ' ' || amount, ' | ') FROM rep.cpc(%s) WHERE kind = 'rubric' AND amount <> 0$q$, t.y())),
                 'C_VM 100.00 | C_ARM 60.00', 'the CPC');
  RETURN NEXT is(t.must('aya', format($q$SELECT amount FROM rep.cpc(%s) WHERE line_code = 'C_RN'$q$, t.y()))::numeric, t.line('2025', 'P_RESULTAT'),
                 'the bilan''s result is the CPC''s');
  RETURN NEXT is(t.rep(format($q$SELECT line_code, amount FROM rep.cpc(%s) WHERE line_code IN ('C_RN', 'C_TP', 'C_TC', 'C_RNT')$q$, t.y())),
                 'C_RN 40.00 | C_TP 100.00 | C_TC 60.00 | C_RNT 40.00', 'XIII, then XIV, XV and XVI');
  RETURN NEXT is(t.bilan('2025', '2025-06-30'), 'A_BANQ 1000.00/0.00/1000.00 | A_CAISSE 100.00/0.00/100.00 | P_CAP 1000.00 | P_VERSE 1000.00 | P_RESULTAT 100.00',
                 'at 30 June: the result through June');
  RETURN NEXT is(t.must('aya', format($q$SELECT bool_and(valid) FROM rep.bilan(%s, '2025-06-30')$q$, t.y())), 'true', 'valid');
END $$;

CREATE FUNCTION test."F7-4 balances are placed by their own sign, per party"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-03-10', '[["3421", 120, 0, "Souk"], ["7111", 0, 120]]');
  PERFORM t.hand('2025-03-11', '[["5161", 70, 0], ["3421", 0, 70, "Medina"]]');
  PERFORM t.hand('2025-03-12', '[["4411", 50, 0, "Atlas"], ["5161", 0, 50]]');
  PERFORM t.hand('2025-03-13', '[["6111", 500, 0], ["5141", 0, 500]]', 'BQ');
  RETURN NEXT is(t.bilan(), 'A_FDAA 50.00/0.00/50.00 | A_CLIENTS 120.00/0.00/120.00 | A_CAISSE 20.00/0.00/20.00 | P_RESULTAT -380.00 | P_CLCRED 70.00 | P_BANQ 500.00',
                 'customer A in assets, customer B in liabilities, a supplier in debit in assets, the overdrawn bank in liabilities');
  RETURN NEXT is(t.line('2025', 'A_TG'), t.line('2025', 'P_TG'), 'balanced');
  PERFORM t.hand('2025-03-14', '[["5161", 70, 0], ["3411", 0, 70]]');
  RETURN NEXT is(t.line('2025', 'P_FRS') || '/' || t.line('2025', 'P_AC'), '70.00/0.00', 'a supplier advance in credit is owed to suppliers');
END $$;

CREATE FUNCTION test."F7-5 a preview adds the drafts, never with a seal nor in an export"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q text := 'SELECT debit FROM rep.trial_balance(%s, NULL, NULL, ''full'', %L) WHERE account_no = ''6131''';
BEGIN
  PERFORM t.posted('2025-05-10', 300);
  PERFORM t.draft('2025-05-12', 'aya', 1000);
  RETURN NEXT is(t.must('aya', format(q, t.y(), false)), '300.00', 'official: the validated entry');
  RETURN NEXT is(t.must('aya', format(q, t.y(), true)), '1300.00', 'preview: with the draft');
  RETURN NEXT is((t.run('aya', format('SELECT * FROM rep.trial_balance(%s, NULL, NULL, ''full'', true, 5)', t.y()))).code, 'SYNC-REP-05',
                 'a preview with a seal is refused');
  RETURN NEXT is((t.run('aya', t.export('trial_balance', jsonb_build_object('year_id', t.y(), 'with_drafts', true)))).code, 'SYNC-EXP-02',
                 'its export is refused');
END $$;

CREATE FUNCTION test."F7-6 the journal report keeps each entry's own number"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-01-10', '[["6111", 10, 0], ["1111", 0, 10]]');
  PERFORM t.hand('2025-02-02', '[["6111", 20, 0], ["1111", 0, 20]]');
  PERFORM t.hand('2025-01-20', '[["6111", 30, 0], ["1111", 0, 30]]');
  RETURN NEXT is(t.rep(format($q$SELECT number, debit, credit FROM rep.journal_report('OD', '2025-01-01', '2025-12-31')$q$)),
                 '1 10.00 10.00 | 2 20.00 20.00 | 3 30.00 30.00 | 60.00 60.00', 'the year: no gap');
  RETURN NEXT is(t.rep(format($q$SELECT number, debit, credit FROM rep.journal_report('OD', '2025-01-01', '2025-01-31')$q$)),
                 '1 10.00 10.00 | 3 30.00 30.00 | 40.00 40.00', 'January: its own numbers 1 and 3, totals 40');
END $$;

CREATE FUNCTION test."F7-7 the N-1 column is the closed year's own figures"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-03-10', '[["5161", 100, 0], ["7111", 0, 100]]');
  RETURN NEXT is(t.must('aya', format('SELECT count(*) FROM rep.bilan(%s) WHERE net_n1 IS NOT NULL', t.y())), '0', 'a first year has none');
  PERFORM t.opening_draft();
  RETURN NEXT is(t.rep(format('SELECT line_code, net_n1 FROM rep.bilan(%s)', t.y('2026'))),
                 t.rep(format('SELECT line_code, net FROM rep.bilan(%s)', t.y('2025'))), 'the bilan''s N-1 = 2025''s own');
  RETURN NEXT ok(t.rep(format('SELECT line_code, net_n1 FROM rep.bilan(%s)', t.y('2026'))) LIKE '%P_RESULTAT 100.00%', 'its result included');
  RETURN NEXT is(t.rep(format('SELECT line_code, amount_n1 FROM rep.cpc(%s)', t.y('2026'))),
                 t.rep(format('SELECT line_code, amount FROM rep.cpc(%s)', t.y('2025'))), 'the CPC''s too');
END $$;

CREATE FUNCTION test."F7-8 one fiscal year at a time"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  tb text := 'SELECT * FROM rep.trial_balance(%s, %L, %L)';
BEGIN
  RETURN NEXT is((t.run('aya', format(tb, 'NULL', '2025-12-01', '2026-01-31'))).code, 'SYNC-REP-01', 'across two years');
  RETURN NEXT is((t.run('aya', format(tb, t.y(), '2024-12-01', '2024-12-31'))).code, 'SYNC-REP-01', 'outside the year named');
  RETURN NEXT is((t.run('aya', format(tb, t.y(), '2025-06-30', '2025-06-01'))).code, 'SYNC-REP-01', 'reversed');
  RETURN NEXT is((t.run('aya', $q$SELECT * FROM rep.general_ledger('5', '5', '2025-12-01', '2026-01-31')$q$)).code, 'SYNC-REP-01', 'the ledger too');
  RETURN NEXT is((t.run('aya', format(tb, 'NULL', '2025-02-01', NULL))).code, 'SYNC-REP-01', 'a start alone');
  RETURN NEXT is((t.run('aya', format(tb, t.y(), '2025-02-01', NULL))).code, 'SYNC-REP-01', 'a start alone, with a year');
  RETURN NEXT is((t.run('aya', format(tb, t.y(), NULL, '2025-06-30'))).code, 'SYNC-REP-01', 'an end alone, with a year');
  RETURN NEXT is((t.run('aya', format(tb, t.y(), NULL, NULL))).code, NULL, 'a year alone: the whole year');
  RETURN NEXT is((t.run('aya', format(tb, 99999, NULL, NULL))).code, 'P0002', 'an unknown year: not found');
END $$;

CREATE FUNCTION test."F7-9 the livre d'inventaire of a closed year, at one seal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  st json;
BEGIN
  PERFORM t.hand('2025-03-10', '[["3111", 80, 0], ["1111", 0, 80]]');
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('31111', 'Marchandises A')$q$);
  PERFORM t.hand('2025-03-11', '[["31111", 20, 0], ["1111", 0, 20]]');
  RETURN NEXT is((t.run('aya', t.export('inventory_book', jsonb_build_object('year_id', t.y())))).code, 'SYNC-REP-04', 'an open year: refused');
  PERFORM t.opening_draft();
  st := t.must('aya', t.export('inventory_book', jsonb_build_object('year_id', t.y())))::json;
  RETURN NEXT is((st ->> 'upto_seal')::bigint, t.seal(), 'closed: stamped at the last seal');
  RETURN NEXT is(t.rep(format($q$SELECT account_no, closing FROM rep.trial_balance(%s, NULL, NULL, 'full', false, %s) WHERE account_no IS NOT NULL$q$,
                             t.y(), st ->> 'upto_seal')),
                 '1111 -100.00 | 3111 80.00 | 31111 20.00', 'its closing trial balance, the old parent included');
  RETURN NEXT is(t.rep(format($q$SELECT account_no, closing FROM rep.trial_balance(%s, NULL, NULL, '4', false, %s) WHERE account_no IS NOT NULL$q$,
                             t.y(), st ->> 'upto_seal')),
                 '1111 -100.00 | 3111 100.00', 'by 4 digits, once');
  RETURN NEXT is(t.bilan('2025', NULL, (st ->> 'upto_seal')::bigint), 'A_MARCH 100.00/0.00/100.00 | P_CAP 100.00 | P_VERSE 100.00', 'its bilan at that seal');
END $$;

CREATE FUNCTION test."F7-10 unmapped balances are listed though the totals agree"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n  bigint := (SELECT max(id) FROM core.audit_log);
  ex bigint := (SELECT count(*) FROM core.export_log);
BEGIN
  -- class 8 accounts, added as the migrations would; 342 unmapped by hand
  INSERT INTO core.account (number, label) VALUES ('8811', 'Résultat test'), ('8812', 'Résultat test 2');
  DELETE FROM rep.layout_map WHERE account_prefix = '342';
  PERFORM t.hand('2025-03-10', '[["8811", 100, 0], ["8812", 0, 100]]');
  PERFORM t.hand('2025-03-11', '[["3421", 120, 0, "Souk"], ["3421", 0, 120, "Medina"]]');
  RETURN NEXT is(t.line('2025', 'A_TG'), t.line('2025', 'P_TG'), 'the totals agree');
  RETURN NEXT is(t.rep(format('SELECT account_no, party_name, balance FROM rep.mapping_gaps(%s)', t.y())),
                 '3421 Medina -120.00 | 3421 Souk 120.00 | 8811 100.00 | 8812 -100.00', 'every group listed, per party');
  RETURN NEXT is(t.must('aya', format('SELECT bool_and(NOT valid) FROM rep.bilan(%s)', t.y())), 'true', 'the bilan is not valid');
  n := (SELECT max(id) FROM core.audit_log);
  RETURN NEXT is((t.run('aya', t.export('bilan', jsonb_build_object('year_id', t.y())))).code, 'SYNC-REP-02', 'its export is refused');
  RETURN NEXT results_eq(format('SELECT category, action FROM core.audit_log WHERE id > %s', n), $q$VALUES ('refusal', 'export_log')$q$,
                         'one refusal row');
  RETURN NEXT is((SELECT count(*) FROM core.export_log), ex, 'no export row');
END $$;

CREATE FUNCTION test."F7-11 the pending flag"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  pend text := 'SELECT bool_and(pending) FROM rep.bilan(%s, NULL, %L)';
  d    uuid;
  s0   bigint;
BEGIN
  RETURN NEXT is(t.must('aya', format(pend, t.y(), NULL)), 'false', 'a first year: never');
  PERFORM t.opening_draft();
  RETURN NEXT is(t.must('aya', format(pend, t.y('2026'), NULL)), 'false', 'nothing carried: never');
  -- an AN draft, as the builder would make it
  INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref, created_by)
  VALUES ('AN', '2026-01-01', 'Opening entries 2026', 'AN-2026', (SELECT id FROM core.app_user WHERE role = 'system'))
  RETURNING id INTO d;
  INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (d, 1, '5161', 10, 0), (d, 2, '1111', 0, 10);
  UPDATE core.draft_entry SET status = 'submitted', submitted_at = now() WHERE id = d;
  RETURN NEXT is(t.must('aya', format(pend, t.y('2026'), NULL)), 'true', 'while the AN draft is live');
  s0 := t.seal();
  PERFORM t.must('ilyas', t.approve(d));
  RETURN NEXT is(t.must('aya', format(pend, t.y('2026'), NULL)), 'false', 'cleared once posted');
  RETURN NEXT is(t.must('aya', format(pend, t.y('2026'), s0)), 'true', 'still pending at a seal before its posting');
END $$;

CREATE FUNCTION test."F7-12 the annual close checks the reports' bilan"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
BEGIN
  -- a class 5 account with no rubric, added as the migrations would
  INSERT INTO core.account (number, label) VALUES ('5211', 'Compte test');
  PERFORM t.hand('2025-03-10', '[["5161", 90, 0], ["1111", 0, 90]]');
  PERFORM t.hand('2025-03-11', '[["5161", 40, 0], ["7111", 0, 40]]');
  PERFORM t.hand('2025-03-12', '[["5211", 25, 0], ["5161", 0, 25]]');
  PERFORM t.today('2026-01-10');
  PERFORM t.close_upto('2025-12-31');
  r := t.run('ilyas', format('SELECT close.year_close(%s)', t.y()));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-CLO-01 Year can''t close: Bilan doesn''t balance; see the unmapped accounts',
                 'an unmapped balance refuses the close, through the reports');
  RETURN NEXT is((SELECT count(*) FROM core.fiscal_year), 1::bigint, 'nothing rolled');
  PERFORM t.must('ilyas', format('SELECT core.period_reopen(%s, %L)', t.month('2025-12-01'), 'Clear account 5211'));
  PERFORM t.hand('2025-12-31', '[["5161", 25, 0], ["5211", 0, 25]]');
  PERFORM t.must('ilyas', t.close('2025-12-01'));
  RETURN NEXT is((t.run('ilyas', format('SELECT close.year_close(%s)', t.y()))).code, NULL, 'cleared: the year closes');
  RETURN NEXT is(t.bilan(), 'A_CAISSE 130.00/0.00/130.00 | P_CAP 90.00 | P_VERSE 90.00 | P_RESULTAT 40.00', 'closed, its bilan still shows its result');
  RETURN NEXT is(t.must('aya', format('SELECT bool_and(valid) FROM rep.bilan(%s)', t.y())), 'true', 'and balances');
END $$;

CREATE FUNCTION test."F7-13 assets show gross, depreciation and provisions, net"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-03-10', '[["2321", 1000, 0], ["1111", 0, 1000]]');
  PERFORM t.hand('2025-03-11', '[["6193", 200, 0], ["2832", 0, 200]]');
  PERFORM t.hand('2025-03-12', '[["3421", 120, 0, "Souk"], ["7111", 0, 120]]');
  PERFORM t.hand('2025-03-13', '[["6196", 20, 0], ["3942", 0, 20]]');
  RETURN NEXT is(t.bilan(), 'A_CONS 1000.00/200.00/800.00 | A_CLIENTS 120.00/20.00/100.00 | P_CAP 1000.00 | P_VERSE 1000.00 | P_RESULTAT -100.00',
                 'buildings and a receivable, with their deductions');
  RETURN NEXT is(t.must('aya', format($q$SELECT concat_ws('/', gross, amort, net) FROM rep.bilan(%s) WHERE line_code = 'A_CORP'$q$, t.y())),
                 '1000.00/200.00/800.00', 'and their totals');
  -- a fixture: no 258 account is seeded; the provision accounts and 6392 are (P3.5)
  INSERT INTO core.account (number, label) VALUES ('2581', 'Titres test');
  PERFORM t.hand('2025-03-14', '[["2411", 100, 0], ["2486", 100, 0], ["2510", 100, 0], ["2581", 100, 0], ["1111", 0, 400]]');
  PERFORM t.hand('2025-03-15', '[["6392", 100, 0], ["2941", 0, 10], ["2948", 0, 20], ["2951", 0, 30], ["2958", 0, 40]]');
  RETURN NEXT is(t.must('aya', format($q$SELECT string_agg(line_code || ' ' || concat_ws('/', gross, amort, net), ' | ') FROM rep.bilan(%s)
                                          WHERE line_code IN ('A_PRETS', 'A_ACF', 'A_TP', 'A_ATI')$q$, t.y())),
                 'A_PRETS 100.00/10.00/90.00 | A_ACF 100.00/20.00/80.00 | A_TP 100.00/30.00/70.00 | A_ATI 100.00/40.00/60.00',
                 'each provision reduces its own financial asset');
END $$;

CREATE FUNCTION test."F7-14 the general ledger runs from each account's own balance"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-04-10', '[["5161", 100, 0], ["1111", 0, 100]]');
  PERFORM t.hand('2025-05-02', '[["6111", 30, 0], ["5161", 0, 30]]');
  PERFORM t.hand('2025-05-02', '[["5161", 10, 0], ["1111", 0, 10]]');
  RETURN NEXT is(t.rep($q$SELECT account_no, label, balance FROM rep.general_ledger('5161', '5161', '2025-05-01', '2025-05-31')$q$),
                 '5161 Opening balance 100.00 | 5161 By hand 70.00 | 5161 By hand 80.00', '70 then 80, in entry order');
  RETURN NEXT is(t.rep($q$SELECT account_no, balance FROM rep.general_ledger('1111', '5161', '2025-05-01', '2025-05-31') WHERE account_no = '1111'$q$),
                 '1111 -100.00 | 1111 -110.00', 'another account from its own balance');
  RETURN NEXT is(t.must('aya', $q$SELECT count(*) FROM rep.general_ledger('1111', '5161', '2025-05-01', '2025-05-31') WHERE entry_id IS NULL AND label <> 'Opening balance'$q$),
                 '0', 'each line names its entry');
END $$;

CREATE FUNCTION test."F7-15 every report reads only what is sealed at its seal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s1 bigint;
BEGIN
  PERFORM t.hand('2025-03-10', '[["5161", 100, 0], ["7111", 0, 100]]');
  s1 := t.seal();
  PERFORM t.hand('2025-03-09', '[["6111", 40, 0], ["5161", 0, 40]]');
  RETURN NEXT is(t.must('aya', format($q$SELECT debit FROM rep.trial_balance(%s, NULL, NULL, 'full', false, 0) WHERE account_no IS NULL$q$, t.y())),
                 '0.00', 'seal 0: nothing');
  RETURN NEXT is(t.must('aya', format($q$SELECT debit FROM rep.trial_balance(%s, NULL, NULL, 'full', false, %s) WHERE account_no IS NULL$q$, t.y(), s1)),
                 '100.00', 'the first seal: the first entry only, though the second is dated earlier');
  RETURN NEXT is(t.rep(format($q$SELECT balance FROM rep.general_ledger('5161', '5161', '2025-01-01', '2025-12-31', %s)$q$, s1)), '0.00 | 100.00', 'the ledger');
  RETURN NEXT is(t.rep(format($q$SELECT number FROM rep.journal_report('OD', '2025-01-01', '2025-12-31', %s) WHERE number IS NOT NULL$q$, s1)), '1', 'the journal');
  RETURN NEXT is(t.bilan('2025', NULL, s1), 'A_CAISSE 100.00/0.00/100.00 | P_RESULTAT 100.00', 'the bilan');
  RETURN NEXT is(t.must('aya', format($q$SELECT amount FROM rep.cpc(%s, %s) WHERE line_code = 'C_RN'$q$, t.y(), s1)), '100.00', 'the CPC');
  RETURN NEXT is(t.bilan(), 'A_CAISSE 60.00/0.00/60.00 | P_RESULTAT 60.00', 'unpinned: both');
END $$;

CREATE FUNCTION test."F7-16 statement exports are checked; the bilan check is for close and the readers only"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('ilyas', t.export('inventory_book', jsonb_build_object('year_id', t.y())))).code, 'SYNC-REP-04', 'an inventory book of an open year');
  RETURN NEXT is((t.run('ilyas', t.export('bilan', jsonb_build_object('year_id', t.y())))).code, NULL, 'a valid bilan exports');
  UPDATE rep.layout SET valid_from = '2030-01-01' WHERE code = 'cpc';
  RETURN NEXT is((t.run('ilyas', t.export('cpc', jsonb_build_object('year_id', t.y())))).code, 'SYNC-REP-03', 'a CPC before a CPC layout');
  UPDATE rep.layout SET valid_from = '2000-01-01' WHERE code = 'cpc';
  -- a charge with no rubric, added as the migrations would
  INSERT INTO core.account (number, label) VALUES ('6911', 'Charge test');
  PERFORM t.hand('2025-03-10', '[["6911", 10, 0], ["5161", 0, 10]]');
  RETURN NEXT is((t.run('ilyas', t.export('cpc', jsonb_build_object('year_id', t.y())))).code, 'SYNC-REP-02', 'a CPC with an unmapped charge');
  RETURN NEXT is((SELECT string_agg(rolname, ', ' ORDER BY rolname) FROM pg_roles WHERE NOT rolsuper AND rolname <> 'sync_rep'
                    AND has_function_privilege(oid, 'rep.bilan_balanced(int)', 'EXECUTE')),
                 'accountant, auditor, finance_manager, sync_close', 'rep.bilan_balanced: of all roles, books readers and sync_close');
  RETURN NEXT is((t.run('admin', format('SELECT rep.bilan_balanced(%s)', t.y()))).code, '42501', 'not the Sysadmin');
END $$;

CREATE FUNCTION test."F7-19 a bilan without its grand totals, or with totals apart, is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
BEGIN
  -- layouts changed as a migration would
  UPDATE rep.layout_line SET formula = '+A_T1 +A_T2' WHERE layout_code = 'bilan' AND line_code = 'A_TG';
  PERFORM t.hand('2025-03-10', '[["5161", 25, 0], ["1111", 0, 25]]');
  RETURN NEXT is(t.rep(format('SELECT account_no FROM rep.mapping_gaps(%s)', t.y())), NULL, 'no gap');
  r := t.run('aya', t.export('bilan', jsonb_build_object('year_id', t.y())));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REP-02 Bilan doesn''t balance; see the mapping gaps; difference −25,00',
                 'totals apart with no gap: the refusal names the difference');
  -- the foreign key from the maps checks them as their owner
  GRANT UPDATE ON rep.layout_line, rep.layout_map TO sync_rep;
  DELETE FROM rep.layout_line WHERE layout_code = 'bilan' AND line_code = 'P_TG';
  r := t.run('aya', t.export('bilan', jsonb_build_object('year_id', t.y())));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REP-02 Bilan doesn''t balance; see the mapping gaps; the layout lacks P_TG',
                 'one grand total missing: named, with no difference computed without it');
  DELETE FROM rep.layout_line WHERE layout_code = 'bilan' AND line_code = 'A_TG';
  RETURN NEXT is(t.must('aya', format('SELECT bool_and(valid) FROM rep.bilan(%s)', t.y())), 'false', 'no grand totals: not valid');
  r := t.run('aya', t.export('bilan', jsonb_build_object('year_id', t.y())));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REP-02 Bilan doesn''t balance; see the mapping gaps; the layout lacks A_TG, P_TG', 'nor exported, both named');
END $$;

CREATE FUNCTION test."F7-20 a refusal shows a gap of any size in full"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
BEGIN
  PERFORM t.hand('2025-03-10', '[["5161", 600000000000, 0], ["1191", 0, 600000000000]]');
  PERFORM t.hand('2025-03-11', '[["5161", 600000000000, 0], ["1191", 0, 600000000000]]');
  r := t.run('aya', t.export('bilan', jsonb_build_object('year_id', t.y())));
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REP-02 Bilan doesn''t balance; see the mapping gaps: 1191 −1 200 000 000 000,00',
                 'thirteen digits, in full');
END $$;

CREATE FUNCTION test."F7-21 called and paid capital; conversion differences in detail"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-03-10', '[["1119", 300, 0], ["3462", 100, 0], ["5161", 600, 0], ["1111", 0, 1000]]');
  RETURN NEXT is(t.rep(format($q$SELECT line_code, net FROM rep.bilan(%s) WHERE line_code IN ('P_CAP', 'P_ACTNA', 'P_CAPAP', 'P_VERSE', 'P_CP')$q$, t.y())),
                 'P_CAP 1000.00 | P_ACTNA -300.00 | P_CAPAP 700.00 | P_VERSE 600.00 | P_CP 700.00', 'called 700, paid 600, equity 700 counted once');
  PERFORM t.hand('2025-03-11', '[["2710", 30, 0], ["2720", 20, 0], ["1710", 0, 15], ["1720", 0, 25], ["5161", 0, 10]]');
  RETURN NEXT is(t.rep(format($q$SELECT line_code, net FROM rep.bilan(%s) WHERE line_code IN ('A_ECA1', 'A_ECA2', 'A_ECA', 'P_ECP1', 'P_ECP2', 'P_ECP')$q$, t.y())),
                 'A_ECA1 30.00 | A_ECA2 20.00 | A_ECA 50.00 | P_ECP1 15.00 | P_ECP2 25.00 | P_ECP 40.00', 'each difference on its own line');
  RETURN NEXT is(t.must('aya', format('SELECT bool_and(valid) FROM rep.bilan(%s)', t.y())), 'true', 'and the bilan balances');
END $$;

-- A block of the screen: amount, change and what it holds.
CREATE FUNCTION t.block(s jsonb, side text, code text) RETURNS text
  LANGUAGE sql STABLE
  RETURN (SELECT concat_ws(' ', b ->> 'amount', coalesce(b ->> 'change', '-'), (SELECT string_agg((a ->> 'account_no') || '=' || (a ->> 'amount'), ',') FROM jsonb_array_elements(b -> 'accounts') a))
            FROM jsonb_array_elements(s -> 'blocks' -> block.side) b WHERE b ->> 'code' = block.code);

CREATE FUNCTION test."F7-22 the screen: blocks, drafts, changes, a loss, the smallest"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  d uuid;
BEGIN
  PERFORM t.today('2025-06-20');
  PERFORM t.hand('2025-01-05', '[["5161", 1000, 0], ["1111", 0, 1000]]');
  PERFORM t.hand('2025-04-08', '[["5161", 30, 0], ["7111", 0, 30]]');
  PERFORM t.hand('2025-05-10', '[["6111", 40, 0], ["5161", 0, 40]]');
  PERFORM t.hand('2025-05-31', '[["3421", 50, 0, "Souk"], ["7111", 0, 50]]');
  PERFORM t.hand('2025-06-01', '[["3421", 12, 0, "Medina"], ["5161", 0, 12]]');
  PERFORM t.hand('2025-06-02', '[["5161", 80, 0], ["3421", 0, 80, "Souk"]]');
  PERFORM t.hand('2025-06-03', '[["6111", 5.55, 0], ["6114", 4.45, 0], ["5161", 0, 10]]');
  PERFORM t.hand('2025-06-20', '[["5161", 200, 0], ["7111", 0, 200]]');
  s := t.must('omar', 'SELECT rep.screen_view()')::jsonb;
  RETURN NEXT is(concat_ws(' ', s ->> 'day', s ->> 'before', s ->> 'products', s ->> 'charges', s ->> 'result', s ->> 'assets', s ->> 'liabilities', s ->> 'even', s ->> 'pending'),
                 '2025-06-20 2025-05-31 280.00 50.00 230.00 1260.00 1260.00 true false', 'today, from the year''s start; both sides meet with the result');
  RETURN NEXT is(t.block(s, 'charge', 'C_ARM') || ' | ' || t.block(s, 'produit', 'C_VM'), '50.00 25 6111=45.55,6114=4.45 | 280.00 250 7111=280.00', 'each block is the sum of its accounts');
  RETURN NEXT is(t.block(s, 'actif', 'A_CLIENTS') || ' | ' || t.block(s, 'passif', 'P_CLCRED'), '12.00 -76 3421=12.00 | 30.00 - 3421=30.00', 'one customer owes, the other, who did in May, is owed: neither nets the other, and no change from nothing');
  RETURN NEXT is(concat_ws(' ', s ->> 'kept', s ->> 'kept_before', s ->> 'kept_change', s ->> 'result_change', s ->> 'drafts'), '190.00 10.00 1800 475 0', 'June alone against May alone');
  RETURN NEXT is((SELECT string_agg(m ->> 'day', ' ') FROM jsonb_array_elements(s -> 'months') m), '2025-06-20 2025-05-31 2025-04-30 2025-03-31 2025-02-28 2025-01-31', 'the months begun, today for the one that runs');
  d := t.must('aya', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-06-19', 'x', 'X') RETURNING id$q$);
  PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 1, '6131', 7, 0), (%L, 2, '5161', 0, 7)$q$, d, d));
  -- one dated after the day is not of the period
  PERFORM t.must('aya', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-06-21', 'x', 'X')$q$);
  RETURN NEXT is((SELECT concat_ws(' ', x ->> 'drafts', x ->> 'result') FROM (SELECT t.must('aya', 'SELECT rep.screen_view()')::jsonb) y(x)), '1 230.00', 'a draft is counted and left out');
  s := t.must('aya', 'SELECT rep.screen_view(NULL, true)')::jsonb;
  RETURN NEXT is((s ->> 'result') || ' ' || t.block(s, 'charge', 'C_ACE') || ' ' || t.block(s, 'actif', 'A_CAISSE'), '223.00 7.00 - 6131=7.00 1241.00 25 5161=1241.00', 'and in, when asked');
  RETURN NEXT is((SELECT sum((b ->> 'amount')::numeric) FROM jsonb_each(s -> 'blocks') k(side, l), jsonb_array_elements(l) b WHERE side IN ('charge', 'produit')),
                 t.must('aya', format($q$SELECT sum(abs(closing)) FROM rep.trial_balance(%s, '2025-01-01', '2025-06-20', 'full', true) WHERE account_no ~ '^[67]'$q$, t.y()))::numeric, 'the trial balance with drafts says the same');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', d));
  s := t.must('aya', $q$SELECT rep.screen_view('2025-01-31')$q$)::jsonb;
  RETURN NEXT is(concat_ws(' ', s ->> 'day', s ->> 'result', coalesce(s ->> 'kept_before', 'none'), t.block(s, 'actif', 'A_CAISSE')), '2025-01-31 0.00 none 1000.00 - 5161=1000.00', 'January has no month before it');
  RETURN NEXT is((t.run('aya', $q$SELECT rep.screen_view('2031-01-31')$q$)).code || ' ' || (t.run('admin', 'SELECT rep.screen_view()')).code, 'SYNC-REP-01 42501', 'a day in no year; the administrator has none');
  -- nine kinds of charges, and a loss (two accounts added as the migrations would)
  INSERT INTO core.account (number, label) VALUES ('6182', 'Other costs'), ('6331', 'Exchange losses');
  PERFORM t.hand('2025-06-20', '[["6121", 900, 0], ["6131", 800, 0], ["6161", 700, 0], ["6171", 600, 0], ["6182", 3, 0], ["6193", 500, 0], ["6311", 2, 0], ["6331", 1, 0], ["5161", 0, 3506]]');
  s := t.must('aya', 'SELECT rep.screen_view()')::jsonb;
  RETURN NEXT is((SELECT string_agg(b ->> 'code', ' ' ORDER BY o) FROM jsonb_array_elements(s -> 'blocks' -> 'charge') WITH ORDINALITY x(b, o)) || ' ' || t.block(s, 'charge', 'others'),
                 'C_ARM C_ACMF C_ACE C_IT C_CPERS C_DE others 6.00 - 6182=3.00,6311=2.00,6331=1.00', 'the six largest, then the three others as one');
  RETURN NEXT is(concat_ws(' ', s ->> 'loss', s ->> 'result', s ->> 'result_abs', s ->> 'cpc_total', s ->> 'even'), 'true -3276.00 3276.00 3556.00 true', 'a loss');
  -- F7.13
  INSERT INTO core.account (number, label) VALUES ('6911', 'Charge test'), ('6912', 'Charge test');
  PERFORM t.hand('2025-06-20', '[["6911", 10, 0], ["6912", 0, 10]]');
  s := t.must('aya', 'SELECT rep.screen_view()')::jsonb;
  RETURN NEXT is((s #>> '{gaps,0,account_no}') || ' ' || (s #>> '{gaps,1,account_no}') || ' ' || (s ->> 'even'), '6911 6912 false', 'accounts with no rubric are named, though the totals agree');
END $$;

CREATE FUNCTION test."F7-24 a ledger and a journal come whole, as one answer"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  l constant text := $q$SELECT rep.ledger_lines(%L, %L, '2025-01-01', '2025-12-31'%s)$q$;
  w jsonb;
BEGIN
  INSERT INTO core.account (number, label, parent) VALUES ('51611', 'Caisse B', '5161') ON CONFLICT DO NOTHING;
  FOR i IN 1..6 LOOP
    PERFORM t.hand(('2025-03-0' || i)::date, format('[["%s", %s, 0], ["7111", 0, %s]]', CASE WHEN i % 2 = 0 THEN '51611' ELSE '1111' END, i, i)::jsonb);
  END LOOP;
  w := t.must('aya', format(l, '1', '9', ''))::jsonb;
  RETURN NEXT is((w ->> 'count')::bigint, t.must('aya', $q$SELECT count(*) FROM rep.general_ledger('1', '9', '2025-01-01', '2025-12-31')$q$)::bigint, 'every line counted');
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x ->> 'account_no', x ->> 'entry_id', x ->> 'balance'), '|' ORDER BY o) FROM jsonb_array_elements(w -> 'rows') WITH ORDINALITY y(x, o)),
                 t.must('aya', $q$SELECT string_agg(concat_ws(' ', account_no, entry_id, balance), '|' ORDER BY o) FROM rep.general_ledger('1', '9', '2025-01-01', '2025-12-31') WITH ORDINALITY g(account_no, entry_id, a, b, c, d, e, f, h, i, balance, o)$q$), 'the same lines in the same order');
  w := t.must('aya', format(l, '7111', '7111', ', most => 2'))::jsonb;
  RETURN NEXT is(concat_ws(' ', w ->> 'count', jsonb_array_length(w -> 'rows'), w #>> '{rows,1,balance}'), '7 2 -1.00', 'the first ones, and how many there are');
  RETURN NEXT is(concat_ws(' ', t.must('aya', format(l, '5161', '5161', ''))::jsonb ->> 'count', t.must('aya', format(l, '5161', '5161', ', exact => true'))::jsonb ->> 'count'), '4 0', 'its sub-accounts too, or not');
  RETURN NEXT is(t.must('omar', $q$SELECT string_agg(concat_ws(' ', x ->> 'number', x ->> 'debit'), '|' ORDER BY o) FROM json_array_elements(rep.journal_lines('OD', '2025-01-01', '2025-12-31')) WITH ORDINALITY y(x, o)$q$),
                 t.must('omar', $q$SELECT string_agg(concat_ws(' ', number, debit), '|' ORDER BY o) FROM rep.journal_report('OD', '2025-01-01', '2025-12-31') WITH ORDINALITY g(a, number, b, c, d, debit, e, o)$q$), 'a journal and its total');
  RETURN NEXT is(concat_ws(' ', t.must('aya', format(l, '1', '9', ', upto_seal => 0'))::jsonb ->> 'count', t.must('aya', $q$SELECT json_array_length(rep.journal_lines('OD', '2025-01-01', '2025-12-31', 0))$q$)), '0 1', 'at seal 0: no line, and a total of nothing');
  RETURN NEXT is((t.run('admin', format(l, '1', '9', ''))).code || ' ' || (t.run('admin', $q$SELECT rep.journal_lines('OD', '2025-01-01', '2025-12-31')$q$)).code, '42501 42501', 'not the administrator');
END $$;

CREATE FUNCTION test."F7-34 one account month by month"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q constant text := $q$SELECT string_agg(concat_ws(' ', x ->> 'day', x ->> 'debit', x ->> 'credit', x ->> 'balance', x ->> 'lines'), ' | ') FROM json_array_elements(rep.ledger_months('5141', '2025-01-01', %L) -> 'months') x$q$;
BEGIN
  PERFORM t.today('2025-03-20');
  PERFORM t.hand('2025-01-10', '[["5141", 1000, 0], ["7111", 0, 1000]]');
  PERFORM t.hand('2025-01-20', '[["6147", 100, 0], ["5141", 0, 100]]');
  PERFORM t.hand('2025-03-05', '[["6147", 1200, 0], ["5141", 0, 1200]]');
  RETURN NEXT is(t.must('omar', format(q, '2025-03-15')), '2025-01-31 1000.00 100.00 900.00 2 | 2025-02-28 0.00 0.00 900.00 0 | 2025-03-15 0.00 1200.00 -300.00 1', 'each month, up to the day; a still one keeps its balance');
  RETURN NEXT is(t.must('aya', $q$SELECT concat_ws(' ', x ->> 'debit', x ->> 'credit') FROM rep.ledger_months('5141', '2025-01-01', '2025-03-31') x$q$), '1000.00 1300.00', 'and the whole');
  RETURN NEXT is(t.must('aya', format(q, '2025-01-05')), '2025-01-05 0.00 0.00 0.00 0', 'nothing yet');
  RETURN NEXT is((t.run('admin', format(q, '2025-01-05'))).code, '42501', 'the administrator reads none');
END $$;
