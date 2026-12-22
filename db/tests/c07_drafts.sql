CREATE FUNCTION test."C7-1 an edit adds one to the version"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  v int := (SELECT version FROM core.draft_entry WHERE id = d);
BEGIN
  PERFORM t.must('aya', format('UPDATE core.draft_line SET debit = 900 WHERE draft_id = %L AND line_no = 1', d));
  RETURN NEXT is((SELECT version FROM core.draft_entry WHERE id = d), v + 1, 'a line changed');
  PERFORM t.must('aya', format('DELETE FROM core.draft_line WHERE draft_id = %L AND line_no = 2', d));
  RETURN NEXT is((SELECT version FROM core.draft_entry WHERE id = d), v + 2, 'a line deleted');
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET label = ''Office rent'' WHERE id = %L', d));
  RETURN NEXT is((SELECT version FROM core.draft_entry WHERE id = d), v + 3, 'the label changed');
END $$;

CREATE FUNCTION test."C7-2 nobody edits a submitted draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d      uuid := t.submitted('2025-06-10');
  before jsonb := core.draft_json(d);
  who    text;
  s      text;
BEGIN
  FOREACH who IN ARRAY ARRAY['aya', 'youssef', 'ilyas', 'omar', 'admin'] LOOP
    FOREACH s IN ARRAY ARRAY[
      'UPDATE core.draft_entry SET label = ''x'' WHERE id = %L',
      'UPDATE core.draft_line SET label = ''x'' WHERE draft_id = %L',
      'DELETE FROM core.draft_line WHERE draft_id = %L',
      'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit) VALUES (%L, 3, ''6131'', 1)'] LOOP
      PERFORM t.run(who, format(s, d));
      RETURN NEXT is(core.draft_json(d), before, who || ': ' || left(s, 30));
    END LOOP;
  END LOOP;
END $$;

CREATE FUNCTION test."C7-3 an unbalanced draft saves but is not submitted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  r t.result;
BEGIN
  PERFORM t.must('aya', format('UPDATE core.draft_line SET debit = 1234.5 WHERE draft_id = %L AND line_no = 1', d));
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code, 'SYNC-ECR-01', 'refused');
  RETURN NEXT is(r.message, 'Debit and credit differ by 234,50', 'gives the difference');
END $$;

CREATE FUNCTION test."C7-4 another accountant touches no row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  s text := 'WITH u AS (UPDATE core.%s SET label = ''x'' WHERE %s = %L RETURNING 1) SELECT count(*) FROM u';
BEGIN
  RETURN NEXT is(t.must('youssef', format(s, 'draft_entry', 'id', d)), '0', 'the draft');
  RETURN NEXT is(t.must('youssef', format(s, 'draft_line', 'draft_id', d)), '0', 'its lines');
  RETURN NEXT is(t.must('aya', format(s, 'draft_entry', 'id', d)), '1', 'the maker does');
END $$;

CREATE FUNCTION test."C7-5 submit lists every blocker of every check"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  r t.result;
BEGIN
  CREATE FUNCTION t.check_a(draft_id uuid, mode text) RETURNS TABLE (severity text, message text) LANGUAGE sql AS
    $f$VALUES ('block', 'a1'), ('warn', 'a2'), ('block', 'a3')$f$;
  CREATE FUNCTION t.check_b(draft_id uuid, mode text) RETURNS TABLE (severity text, message text) LANGUAGE sql AS
    $f$VALUES ('block', 'b1 ' || mode)$f$;
  GRANT USAGE ON SCHEMA t TO sync_engine;
  INSERT INTO core.plugin (code, db_role, meta_key) VALUES ('stub', 'stub', 'stub');
  INSERT INTO core.draft_check (code, plugin, fn) VALUES ('a', 'stub', 't.check_a(uuid, text)'), ('b', 'stub', 't.check_b(uuid, text)');
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET piece_ref = NULL WHERE id = %L', d));
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code, 'SYNC-ECR-05', 'the first blocker names the refusal');
  RETURN NEXT results_eq(
    format('SELECT x ->> ''source'', x ->> ''severity'', x ->> ''message'' FROM jsonb_array_elements(%L::jsonb) x', r.detail),
    $q$VALUES ('core', 'block', 'Add the piece reference'), ('a', 'block', 'Blocked by: a1'), ('a', 'warn', 'a2'),
              ('a', 'block', 'Blocked by: a3'), ('b', 'block', 'Blocked by: b1 submit')$q$, 'the detail holds them all');
END $$;

CREATE FUNCTION test."C7-6 a duplicate piece is a warning"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  mk text := 'SELECT core.draft_from_template(''PUR_EXP'', %L)';
  i  jsonb := jsonb_build_array(t.item(100));
  d1 uuid := t.must('aya', format(mk, t.purchase(i, '{"piece_ref": "F-12"}')));
  d2 uuid := t.must('aya', format(mk, t.purchase(i, '{"piece_ref": " f-12 "}')));
  d3 uuid := t.must('aya', format(mk, t.purchase(i, jsonb_build_object('piece_ref', 'F-12', 'party_id', t.party('Hassan')))));
  w  jsonb;
  e  bigint;
BEGIN
  w := t.must('aya', format('SELECT core.draft_submit(%L)', d1));
  RETURN NEXT is(w -> 0 ->> 'message', 'Possible duplicate: piece F-12 for this party is already in a draft', 'in a live draft');
  e := t.must('ilyas', t.approve(d1));
  w := t.must('aya', format('SELECT core.draft_submit(%L)', d2));
  RETURN NEXT is(w -> 0 ->> 'message', (SELECT 'Possible duplicate: piece f-12 for this party is already in ' || ref FROM core.entry WHERE id = e), 'in an entry');
  RETURN NEXT is((SELECT status::text FROM core.draft_entry WHERE id = d2), 'submitted', 'submitted all the same');
  RETURN NEXT is(t.must('aya', format('SELECT core.draft_submit(%L)', d3)), '[]', 'another party: no warning');
END $$;

CREATE FUNCTION test."C7-7 a draft has at most 500 lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  s text := 'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit) SELECT %L, n, ''6131'', 1 FROM generate_series(3, %s) n';
BEGIN
  RETURN NEXT is((t.run('aya', format(s, d, 501))).code, 'SYNC-ECR-14', '501');
  RETURN NEXT is((t.run('aya', format(s, d, 500))).code, NULL, '500');
END $$;

CREATE FUNCTION test."C7-8 a draft in a closed month saves, not submits"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  r t.result;
BEGIN
  PERFORM t.close_upto('2025-02-28');
  d := t.draft('2025-01-10');
  r := t.run('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code, 'SYNC-ECR-06', 'refused');
  RETURN NEXT is(r.message, 'Month 01/2025 is closed; date it in 03/2025', 'names the first open month');
END $$;

CREATE FUNCTION test."C7-9 a draft after today is not submitted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  tomorrow uuid := t.draft('2025-06-30');
  today    uuid := t.draft('2025-06-29');
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', tomorrow))).code, 'SYNC-ECR-08', 'tomorrow');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', today))).code, NULL, 'today');
END $$;

CREATE FUNCTION test."C7-11 the submit audit row holds the draft and lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.submitted('2025-06-10', 'aya', 321);
  a jsonb := (SELECT after -> 'draft' FROM core.audit_log WHERE action = 'draft_submit' AND object_id = d::text);
BEGIN
  RETURN NEXT is(a ->> 'label', 'Rent', 'draft');
  RETURN NEXT results_eq(
    format('SELECT x ->> ''account_no'', (x ->> ''debit'')::numeric, (x ->> ''credit'')::numeric FROM jsonb_array_elements(%L::jsonb) x', a -> 'lines'),
    $q$VALUES ('6131', 321.00, 0.00), ('5141', 0.00, 321.00)$q$, 'lines');
END $$;

CREATE FUNCTION test."C7-12 amounts with more than 2 decimals are refused, not rounded"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
BEGIN
  RETURN NEXT is((t.run('aya', format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 3, ''6131'', 2.705, 0)', d))).code,
                 'SYNC-ECR-18', 'a debit of 2.705');
  RETURN NEXT is((t.run('aya', format('UPDATE core.draft_line SET credit = 1000.001 WHERE draft_id = %L AND line_no = 2', d))).code,
                 'SYNC-ECR-18', 'a credit of 1000.001');
  PERFORM t.must('aya', format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 3, ''6131'', 2.7, 0)', d));
  RETURN NEXT is((SELECT debit::text FROM core.draft_line WHERE draft_id = d AND line_no = 3), '2.70', '2.7 is kept as 2,70');
END $$;

CREATE FUNCTION test."C7-13 a draft's status time moves only with its status"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d  uuid := t.draft('2025-06-10');
  s0 timestamptz := (SELECT status_at FROM core.draft_entry WHERE id = d);
  s1 timestamptz;
BEGIN
  RETURN NEXT is(s0, (SELECT created_at FROM core.draft_entry WHERE id = d), 'made: its creation');
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET label = ''Office rent'' WHERE id = %L', d));
  PERFORM t.must('aya', format('UPDATE core.draft_line SET debit = 900 WHERE draft_id = %L AND line_no = 1', d));
  RETURN NEXT is((SELECT status_at FROM core.draft_entry WHERE id = d), s0, 'edits keep it');
  RETURN NEXT is((t.run('aya', format('UPDATE core.draft_entry SET status_at = now() WHERE id = %L', d))).code, '42501',
                 'the accountant cannot write it');
  UPDATE core.draft_entry SET status_at = '2000-01-01' WHERE id = d;
  RETURN NEXT is((SELECT status_at FROM core.draft_entry WHERE id = d), s0, 'nor can a function: the trigger keeps it');
  PERFORM t.must('aya', format('UPDATE core.draft_line SET debit = 1000 WHERE draft_id = %L AND line_no = 1', d));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  s1 := (SELECT status_at FROM core.draft_entry WHERE id = d);
  RETURN NEXT ok(s1 > s0, 'submitted: it moves');
  PERFORM t.must('aya', format('SELECT core.draft_withdraw(%L)', d));
  RETURN NEXT ok((SELECT status_at FROM core.draft_entry WHERE id = d) > s1, 'withdrawn: it moves again, though no content changed');
END $$;

CREATE FUNCTION t.cell(account text, debit text, credit text, tax text DEFAULT NULL, party uuid DEFAULT NULL) RETURNS jsonb
  LANGUAGE sql IMMUTABLE
  RETURN jsonb_build_object('account_no', account, 'debit', debit, 'credit', credit, 'tax_code', tax, 'party_id', party, 'label', NULL);

-- A draft as the editor sends it: a purchase of 120,00 from Atlas; `more` adds or replaces keys.
CREATE FUNCTION t.sheet(more jsonb DEFAULT '{}') RETURNS jsonb
  LANGUAGE sql STABLE
  RETURN jsonb_build_object('journal', 'ACH', 'date', '2025-06-10', 'label', 'Printing', 'piece_ref', 'F-9', 'document_id', NULL, 'lines', jsonb_build_array(
    t.cell('6131', '100', NULL, 'T20'), t.cell('34552', '20.00', NULL, 'T20'), t.cell('4411', NULL, '120', NULL, t.party('Atlas')))) || more;

CREATE FUNCTION t.save(sheet jsonb, id uuid DEFAULT NULL, version int DEFAULT NULL, who text DEFAULT 'aya', fn text DEFAULT 'save') RETURNS t.result
  LANGUAGE sql
  RETURN t.run(who, format('SELECT core.draft_%s(%L, %L, %L)', fn, sheet, id, version));

CREATE FUNCTION test."C7-14 a draft is saved whole: made, changed, its lines in a new order; unchanged, it keeps its version"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a  jsonb;
  d  uuid;
  n  bigint;
  v  int;
  s  jsonb;
  r  t.result;
  x  record;
  st text;
  j  jsonb;
BEGIN
  n := (SELECT count(*) FROM core.audit_log);
  a := (t.save(t.sheet())).value::jsonb;
  d := a ->> 'id';
  RETURN NEXT is(a - 'id', '{"version": 2, "debit": "120.00", "credit": "120.00", "balanced": true, "difference": "0.00", "problems": []}'::jsonb, 'made, ready to submit');
  RETURN NEXT is((SELECT concat_ws(' ', e.journal_code, e.entry_date, e.label, e.piece_ref, e.status, e.created_by = t.uid('aya'), e.meta) FROM core.draft_entry e WHERE e.id = d),
                 'ACH 2025-06-10 Printing F-9 draft t {}', 'its header, its maker');
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', l.line_no, l.account_no, p.name, l.tax_code, l.debit, l.credit), ', ' ORDER BY l.line_no)
                    FROM core.draft_line l LEFT JOIN core.party p ON p.id = l.party_id WHERE l.draft_id = d),
                 '1 6131 T20 100.00 0.00, 2 34552 T20 20.00 0.00, 3 4411 Atlas 0.00 120.00', 'its lines');
  j := core.draft_json(d);
  RETURN NEXT is((SELECT count(*) FROM core.audit_log) - n, 1::bigint, 'one audit row');
  RETURN NEXT is((SELECT jsonb_build_array(action, object_id, before, after) FROM core.audit_log ORDER BY id DESC LIMIT 1), jsonb_build_array('draft_create', d, NULL, j), 'of the draft as it was made');

  n := (SELECT count(*) FROM core.audit_log);
  a := (t.save(t.sheet(), d, 2)).value::jsonb;
  RETURN NEXT is(concat_ws(' ', a ->> 'version', (SELECT count(*) FROM core.audit_log) - n), '2 0', 'saved again as it is: the same version, no audit row');

  -- the lines the other way round, one gone, one new: in one call
  s := t.sheet(jsonb_build_object('label', 'Cards', 'lines', jsonb_build_array(t.cell('4411', NULL, '50', NULL, t.party('Atlas')), t.cell('6131', '70', NULL))));
  a := (t.save(s, d, 2)).value::jsonb;
  v := (a ->> 'version')::int;
  RETURN NEXT ok(v > 2, 'a change gives a new version');
  RETURN NEXT is(concat_ws(' ', a ->> 'debit', a ->> 'credit', a ->> 'balanced', a ->> 'difference', t.wrong(a)), '70.00 50.00 false 20.00 SYNC-ECR-01 block', 'C7.9: unbalanced, saved all the same');
  RETURN NEXT is((SELECT string_agg(l.line_no || ' ' || l.account_no, ', ' ORDER BY l.line_no) FROM core.draft_line l WHERE l.draft_id = d), '1 4411, 2 6131', 'in the order given');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log) - n, 1::bigint, 'one audit row');
  RETURN NEXT is((SELECT jsonb_build_array(action, object_id, before, after) FROM core.audit_log ORDER BY id DESC LIMIT 1), jsonb_build_array('draft_edit', d, j, core.draft_json(d)),
                 'of the whole draft, before and after');

  -- C7.3: at the version opened, by its maker, while it is a draft or sent back
  RETURN NEXT is((t.save(t.sheet(), d, 2)).code, 'SYNC-ECR-09', 'an older version');
  RETURN NEXT is((t.save(t.sheet(), d)).code, 'SYNC-ECR-09', 'no version');
  RETURN NEXT is((t.save(t.sheet(), d, v, 'youssef')).code, 'SYNC-PERM-01', 'another accountant');
  RETURN NEXT is((t.save(t.sheet(), d, v, 'ilyas')).code, '42501', 'a finance manager');
  RETURN NEXT is((t.save(t.sheet(), gen_random_uuid(), 1)).code, 'P0002', 'no such draft');
  RETURN NEXT is((SELECT label FROM core.draft_entry WHERE id = d), 'Cards', 'none of them wrote');
  a := (t.save(t.sheet(), d, v)).value::jsonb;
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is((t.save(t.sheet('{"label": "Late"}'), d, (a ->> 'version')::int)).code, 'SYNC-ECR-10', 'once submitted');
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Wrong amount, see the paper'')', d, a ->> 'version'));
  RETURN NEXT is((t.save(t.sheet('{"label": "Mended"}'), d, (a ->> 'version')::int)).code, NULL, 'sent back, it is mended');
  RETURN NEXT is((SELECT concat_ws(' ', e.status, e.label) FROM core.draft_entry e WHERE e.id = d), 'rejected Mended', 'and waits for its submit');

  -- what is not a draft, or not a line
  st := core.draft_json(d)::text;
  n := (SELECT count(*) FROM core.draft_entry);
  FOR x IN SELECT * FROM (VALUES
      ('a line without an account', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '5', NULL), t.cell(NULL, '5', NULL))), 'SYNC-ECR-19'),
      ('a line without an amount', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', NULL, '0'))), 'SYNC-ECR-19'),
      ('a line with both amounts', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '5', '5'))), 'SYNC-ECR-19'),
      ('an amount below 0', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '-5', NULL))), 'SYNC-ECR-19'),
      ('an amount that is no number', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', 'NaN', NULL))), 'SYNC-ECR-19'),
      ('an amount too large', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', NULL, '1000000000000'))), 'SYNC-ECR-19'),
      ('three decimals', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '2.705', NULL))), 'SYNC-ECR-18'),
      ('an account not in the chart', jsonb_build_object('lines', jsonb_build_array(t.cell('9999', '5', NULL))), 'SYNC-ECR-03'),
      ('501 lines', jsonb_build_object('lines', (SELECT jsonb_agg(t.cell('6131', '5', NULL)) FROM generate_series(1, 501))), 'SYNC-ECR-14'),
      ('no such party', jsonb_build_object('lines', jsonb_build_array(t.cell('4411', '5', NULL, NULL, gen_random_uuid()))), 'P0002'),
      ('no such TVA code', jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '5', NULL, 'T99'))), 'P0002'),
      ('no such journal', '{"journal": "ZZ"}', 'P0002'), ('the opening journal (C5.12)', '{"journal": "AN"}', 'SYNC-PERM-01'),
      ('no such document', jsonb_build_object('document_id', gen_random_uuid()), 'P0002'),
      ('no date', '{"date": null}', '22023'), ('no day of the calendar', '{"date": "infinity"}', '22023'),
      ('a key it does not know', '{"piece": "F-1"}', '22023'), ('a line key it does not know', '{"lines": [{"account": "6131"}]}', '22023'),
      ('lines that are no list', '{"lines": {}}', '22023')) v(what, more, code) LOOP
    r := t.save(t.sheet(x.more));
    RETURN NEXT is(r.code, x.code, x.what);
    RETURN NEXT is((t.save(t.sheet(x.more), d, (SELECT e.version FROM core.draft_entry e WHERE e.id = d))).code, x.code, x.what || ', on a draft that exists');
  END LOOP;
  RETURN NEXT is(core.draft_json(d)::text || (SELECT count(*) FROM core.draft_entry), st || n, 'and nothing was written');
END
$$;

CREATE FUNCTION test."C7-15 a check answers what the save would, lists the lines not finished, and writes nothing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d      uuid := (t.save(t.sheet())).value::jsonb ->> 'id';
  before text := core.draft_json(d)::text;
  counts text;
  last   bigint := (SELECT last_value FROM core.audit_log_id_seq);
  s      jsonb := t.sheet('{"piece_ref": " ", "date": "2025-06-11"}');
  a      jsonb;
  b      jsonb;
  x      record;
BEGIN
  -- (their sessions, opened by the helper, are not the check's)
  PERFORM t.run('youssef', 'SELECT 1'), t.run('ilyas', 'SELECT 1');
  counts := t.counts();
  a := (t.save(s, NULL, NULL, 'aya', 'check')).value::jsonb;
  RETURN NEXT is(a - 'problems', '{"debit": "120.00", "credit": "120.00", "balanced": true, "difference": "0.00"}'::jsonb, 'a new one: its sums, no id');
  RETURN NEXT is(t.wrong(a), 'SYNC-ECR-05 block', 'and what is wrong');
  a := (t.save(s, d, 2, 'aya', 'check')).value::jsonb;
  RETURN NEXT is(t.wrong(a), 'SYNC-ECR-05 block', 'a change to one that exists');
  RETURN NEXT is(core.draft_json(d)::text, before, 'the draft is as it was, its version too');
  a := (t.save(s || jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '100', NULL), t.cell('6125', NULL, NULL), t.cell('9999', '5', NULL), t.cell('5141', NULL, '80'))),
               d, 2, 'aya', 'check')).value::jsonb;
  RETURN NEXT is(t.wrong(a), '2 SYNC-ECR-19 block, 3 SYNC-ECR-03 block, SYNC-ECR-01 block, SYNC-ECR-05 block', 'the lines not finished, by their number, then the draft''s');
  RETURN NEXT is(concat_ws(' ', a ->> 'debit', a ->> 'credit', a ->> 'difference', a -> 'problems' -> 0 ->> 'message'),
                 '100.00 80.00 20.00 Line 2 needs an account and one amount, debit or credit', 'the sums are of the finished lines');
  a := (t.save(t.sheet('{"lines": []}'), NULL, NULL, 'aya', 'check')).value::jsonb;
  RETURN NEXT is(concat_ws(' ', a ->> 'debit', t.wrong(a)), '0.00 SYNC-ECR-02 block', 'an empty one');
  -- it refuses who and what the save refuses
  RETURN NEXT is((t.save(s, d, 1, 'aya', 'check')).code, 'SYNC-ECR-09', 'an older version');
  RETURN NEXT is((t.save(s, d, 2, 'youssef', 'check')).code, 'SYNC-PERM-01', 'another accountant');
  RETURN NEXT is((t.save(s, NULL, NULL, 'ilyas', 'check')).code, '42501', 'a finance manager');
  RETURN NEXT is(concat_ws(' ', core.draft_json(d)::text, t.counts(), (SELECT last_value FROM core.audit_log_id_seq), coalesce(current_setting('sync.audited', true), '')),
                 concat_ws(' ', before, counts, last, ''), 'no row anywhere, no audit number taken, the audit still on');
  -- the same answer as the save, from the same draft
  UPDATE core.account SET active = false WHERE number = '6125';
  FOR x IN SELECT * FROM (VALUES ('a new draft', NULL::uuid, t.sheet()), ('a change', d, s),
      ('one out of balance, with an account closed since', d, t.sheet(jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '100.5', NULL, 'T20'), t.cell('6125', NULL, '7'), t.cell('4411', NULL, '3')))))) v(what, id, sheet) LOOP
    a := (t.save(x.sheet, x.id, (SELECT e.version FROM core.draft_entry e WHERE e.id = x.id), 'aya', 'check')).value::jsonb;
    b := (t.save(x.sheet, x.id, (SELECT e.version FROM core.draft_entry e WHERE e.id = x.id))).value::jsonb;
    RETURN NEXT is(a, b - 'id' - 'version', x.what || ': the check''s whole answer is the save''s');
  END LOOP;
END
$$;

CREATE FUNCTION test."C7-16 a draft opens with its lines, its problems and whose it is; the form lists what a line may take"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := (t.save(t.sheet('{"piece_ref": null}'))).value::jsonb ->> 'id';
  o jsonb;
  f jsonb;
  s jsonb;
  codes text[] := ARRAY(SELECT c.code FROM core.tva_code c ORDER BY 1);
  names text[] := ARRAY(SELECT p.name FROM core.party p WHERE p.active ORDER BY 1);
BEGIN
  o := t.must('aya', format('SELECT core.draft_open(%L)', d))::jsonb;
  RETURN NEXT is(o - 'lines' - 'problems' - 'id' - 'maker', '{"version": 2, "status": "draft", "mine": true, "journal": "ACH", "date": "2025-06-10", "label": "Printing",
    "piece_ref": null, "document_id": null, "document": null, "reason": null, "reverses": null, "plugin": null, "debit": "120.00", "credit": "120.00",
    "balanced": true, "difference": "0.00"}'::jsonb, 'its header');
  RETURN NEXT is(o -> 'lines' -> 2, jsonb_build_object('account_no', '4411', 'account', (SELECT label FROM core.account WHERE number = '4411'), 'party_id', t.party('Atlas'),
    'party', 'Atlas', 'label', NULL, 'tax_code', NULL, 'debit', '0.00', 'credit', '120.00'), 'a line, as the save takes it back');
  RETURN NEXT is(t.wrong(o), 'SYNC-ECR-05 block', 'what is wrong');
  -- what it gives, sent back as it is, changes nothing
  s := jsonb_build_object('journal', o ->> 'journal', 'date', o ->> 'date', 'label', o ->> 'label', 'piece_ref', o ->> 'piece_ref', 'document_id', o ->> 'document_id',
    'lines', (SELECT jsonb_agg(l - 'account' - 'party' ORDER BY n) FROM jsonb_array_elements(o -> 'lines') WITH ORDINALITY x(l, n)));
  RETURN NEXT is((t.save(s, d, 2)).value::jsonb ->> 'version', '2', 'opened and saved: unchanged');
  RETURN NEXT is(t.must('omar', format('SELECT core.draft_open(%L)', d))::jsonb ->> 'mine', 'false', 'the auditor opens it, not as theirs');
  RETURN NEXT is((t.run('admin', format('SELECT core.draft_open(%L)', d))).code, '42501', 'the sysadmin does not');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_open(%L)', gen_random_uuid()))).code, 'P0002', 'no such draft');

  f := t.must('aya', 'SELECT core.draft_form()')::jsonb;
  RETURN NEXT is(ARRAY(SELECT a ->> 'number' FROM jsonb_array_elements(f -> 'accounts') a), ARRAY(SELECT a.number FROM core.account a WHERE core.is_postable(a.number) ORDER BY a.number), 'C3.8: the accounts that take lines');
  RETURN NEXT ok((SELECT bool_or(a ->> 'number' = '4411' AND (a ->> 'needs_party')::boolean) FROM jsonb_array_elements(f -> 'accounts') a), 'and which need a party');
  RETURN NEXT is(ARRAY(SELECT j ->> 'code' FROM jsonb_array_elements(f -> 'journals') j), ARRAY['ACH', 'VTE', 'BQ', 'CAI', 'OD'], 'the journals, not the opening one');
  PERFORM t.must('ilyas', 'SELECT core.journal_update(''CAI'', active => false)');
  UPDATE core.party SET active = false WHERE name = 'Atlas';
  UPDATE core.tva_code SET active = false WHERE code = 'T7';
  RETURN NEXT is(f -> 'today', to_jsonb(core.today()), 'the day of the books');
  RETURN NEXT is(ARRAY(SELECT p ->> 'name' FROM jsonb_array_elements(f -> 'parties') p ORDER BY 1), names, 'every party');
  RETURN NEXT is((SELECT p ->> 'ice' FROM jsonb_array_elements(f -> 'parties') p WHERE p ->> 'name' = 'Atlas'), '000000000000097', 'with its ICE');
  RETURN NEXT is(ARRAY(SELECT c ->> 'code' FROM jsonb_array_elements(f -> 'tax_codes') c ORDER BY 1), codes, 'every TVA code');
  f := t.must('aya', 'SELECT core.draft_form()')::jsonb;
  RETURN NEXT is(ARRAY(SELECT p ->> 'name' FROM jsonb_array_elements(f -> 'parties') p ORDER BY 1), array_remove(names, 'Atlas'), 'but the inactive one');
  RETURN NEXT is(ARRAY(SELECT c ->> 'code' FROM jsonb_array_elements(f -> 'tax_codes') c ORDER BY 1), array_remove(codes, 'T7'), 'nor the inactive code');
  RETURN NEXT is(ARRAY(SELECT j ->> 'code' FROM jsonb_array_elements(f -> 'journals') j), ARRAY['ACH', 'VTE', 'BQ', 'OD'], 'nor the inactive journal');
  RETURN NEXT is((t.run('omar', 'SELECT core.draft_form()')).code, '42501', 'only for the accountant');
END
$$;

CREATE FUNCTION test."C7-18 a draft given back as it opened changes nothing, whatever it holds"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.must('aya', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-06-10', '  Rent ', ' P 1 ') RETURNING id$q$);
  j text;
  n bigint;
  r t.result;
BEGIN
  n := (SELECT count(*) FROM core.audit_log);
  j := core.draft_json(d)::text;
  RETURN NEXT is((t.reopen(d)).value::jsonb ->> 'version', '1', 'with no line');
  RETURN NEXT is(core.draft_json(d)::text || ((SELECT count(*) FROM core.audit_log) - n), j || 0, 'as it was, no audit row');

  PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, label, debit, credit) VALUES
    (%1$L, 20, '5141', '', 0, 70), (%1$L, 10, '6131', ' June  ', 70, 0), (%1$L, 500, '6125', NULL, 0.5, 0)$q$, d));
  n := (SELECT count(*) FROM core.audit_log);
  j := core.draft_json(d)::text || (SELECT string_agg(l.line_no || l.ctid::text, ',' ORDER BY l.line_no) FROM core.draft_line l WHERE l.draft_id = d);
  r := t.reopen(d);
  RETURN NEXT is(core.draft_json(d)::text || (SELECT string_agg(l.line_no || l.ctid::text, ',' ORDER BY l.line_no) FROM core.draft_line l WHERE l.draft_id = d), j,
                 'with its spaces, its lines 10, 20 and 500, not written again');
  RETURN NEXT is(concat_ws(' ', r.code, (SELECT count(*) FROM core.audit_log) - n), '0', 'no audit row');
  -- text typed anew loses the spaces around it; one line changed numbers them all again
  PERFORM t.reopen(d, '{"label": " Rent of June ", "piece_ref": "  "}', '{"debit": "71"}');
  RETURN NEXT is((SELECT concat_ws('|', e.label, e.piece_ref, (SELECT string_agg(concat_ws(' ', l.line_no, l.debit + l.credit), ', ' ORDER BY l.line_no) FROM core.draft_line l WHERE l.draft_id = d))
                    FROM core.draft_entry e WHERE e.id = d), 'Rent of June|1 71.00, 2 70.00, 3 0.50', 'a new label, no piece, the lines from 1');
END
$$;

CREATE FUNCTION test."C7-19 what is not a draft, or not an amount, is refused in the words of the rule"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := (t.save(t.sheet())).value::jsonb ->> 'id';
  j text := core.draft_json(d)::text;
  x record;
  r t.result;
BEGIN
  FOR x IN SELECT v.amount FROM (VALUES ('"abc"'), ('"1e3"'), ('"1_000"'), ('"0x10"'), ('"Infinity"'), ('"+5"'), ('".5"'), ('"5."'), ('"1,5"'), ('"5 5"'), ('-1'), ('"٥"'),
                                        ('"' || repeat('9', 200) || '"')) v(amount) LOOP
    r := t.save(t.sheet(jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '5', NULL), t.cell('5141', NULL, NULL) || jsonb_build_object('credit', x.amount::jsonb)))), d, 2);
    RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-ECR-19 Line 2 needs an account and one amount, debit or credit', left(x.amount, 12) || ' is no amount: its line is named');
    r := t.save(t.sheet(jsonb_build_object('lines', jsonb_build_array(t.cell('6131', '5', NULL), t.cell('5141', NULL, NULL) || jsonb_build_object('credit', x.amount::jsonb)))), d, 2, 'aya', 'check');
    RETURN NEXT is(t.wrong(r.value::jsonb), '2 SYNC-ECR-19 block, SYNC-ECR-02 block, SYNC-ECR-01 block', 'and listed by the check');
  END LOOP;
  FOR x IN SELECT v.* FROM (VALUES
      ('no lines given', t.sheet() - 'lines', '22023'), ('lines null', t.sheet('{"lines": null}'), '22023'), ('a line that is no object', t.sheet('{"lines": [5]}'), '22023'),
      ('no draft', NULL::jsonb, '22023'), ('a list for a draft', '[]', '22023'), ('a label that is no text', t.sheet('{"label": {"a": 1}}'), '22023'),
      ('a journal that is no text', t.sheet('{"journal": 5}'), '22023'), ('an account that is no text', t.sheet('{"lines": [{"account_no": 6131, "debit": 5}]}'), '22023'),
      ('an amount that is true', t.sheet('{"lines": [{"account_no": "6131", "debit": true}]}'), '22023'), ('an amount in a list', t.sheet('{"lines": [{"account_no": "6131", "debit": [5]}]}'), '22023'),
      ('a day written another way', t.sheet('{"date": "10/06/2025"}'), '22023'), ('a day without its zeros', t.sheet('{"date": "2025-6-1"}'), '22023'), ('no day', t.sheet() - 'date', '22023'),
      ('a day no month has', t.sheet('{"date": "2025-02-30"}'), '22023'), ('a word for a day', t.sheet('{"date": "today"}'), '22023'),
      ('no journal', t.sheet() - 'journal', 'P0002'), ('a document that is no id', t.sheet('{"document_id": "F-9"}'), 'P0002')) v(what, sheet, code) LOOP
    FOR r IN SELECT q.* FROM (VALUES ('save'), ('check')) f(fn), t.save(x.sheet, d, 2, 'aya', f.fn) q LOOP
      RETURN NEXT is(r.code || CASE WHEN r.message ~ 'invalid input|out of range|cannot|jsonb' THEN ' ' || r.message ELSE '' END, x.code, x.what);
    END LOOP;
  END LOOP;
  FOR r IN SELECT q.* FROM (VALUES ('save'), ('check')) f(fn), t.save(t.sheet('{"lines": [{"account_no": "4411", "credit": 5, "party_id": "Atlas"}]}'), d, 2, 'aya', f.fn) q LOOP
    RETURN NEXT is(coalesce(r.message, r.value::jsonb -> 'problems' -> 0 ->> 'message'), 'No such customer or supplier', 'a party that is no id');
  END LOOP;
  RETURN NEXT is(core.draft_json(d)::text, j, 'and nothing was written');
  -- what is right, in the forms a caller may send
  r := t.save(t.sheet('{"document_id": "", "lines": [{"account_no": " 6131 ", "debit": 5.5, "credit": 0}, {"account_no": "5141", "debit": "", "credit": " 5.50 ", "party_id": ""}]}'), d, 2);
  RETURN NEXT is(r.value::jsonb ->> 'debit', '5.50', 'a number, a text with spaces, an empty amount');
  r := t.save(t.sheet('{"lines": []}'), d, (r.value::jsonb ->> 'version')::int);
  RETURN NEXT is(t.wrong(r.value::jsonb), 'SYNC-ECR-02 block', 'an empty list takes the lines away: said, not guessed');
END
$$;

CREATE FUNCTION test."C7-21 the form lists the templates a draft may start from, each with what it asks and what it books"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  f jsonb := t.must('aya', 'SELECT core.draft_form()')::jsonb;
BEGIN
  RETURN NEXT is(ARRAY(SELECT x ->> 'code' FROM jsonb_array_elements(f -> 'templates') WITH ORDINALITY y(x, n) ORDER BY n),
                 ARRAY['PUR_EXP', 'PUR_ASSET', 'PUR_CASH', 'PUR_CREDIT', 'BANK_FEE', 'SUPP_PAY', 'SUPP_PAY_CASH', 'CUST_PAY', 'CUST_PAY_CASH', 'CUST_ADVANCE'],
                 'in their order, without those another screen fills in');
  RETURN NEXT is(ARRAY(SELECT concat_ws(' ', x ->> 'code', x ->> 'journal', x ->> 'kind', x ->> 'items', coalesce(x ->> 'party', '-'), x ->> 'tva',
                                        (SELECT string_agg((a ->> 'param') || ':' || (a ->> 'prefix'), ',') FROM jsonb_array_elements(x -> 'accounts') a), x -> 'debit', x -> 'credit')
                         FROM jsonb_array_elements(f -> 'templates') x WHERE x ->> 'code' IN ('PUR_CASH', 'BANK_FEE', 'CUST_PAY', 'CUST_ADVANCE') ORDER BY 1),
                 ARRAY['BANK_FEE BQ bank true - true ["6147", "34552"] ["5141"]', 'CUST_ADVANCE BQ bank false customer true ["5141"] ["4421"]',
                       'CUST_PAY BQ bank false customer false ["5141"] ["3421"]', 'PUR_CASH CAI cash true supplier true expense:6 ["6…", "34552"] ["5161"]'],
                 'items or one amount, whose party, its TVA code, its accounts, the T it books');
  PERFORM t.must('ilyas', $q$SELECT core.template_retire('PUR_CASH')$q$);
  PERFORM t.must('ilyas', t.publish('RENT', jsonb_build_array(t.line('D', '6131', 'amount'), t.line('C', '{owner:44}', 'amount', true)), 'OD'));
  f := t.must('aya', 'SELECT core.draft_form()')::jsonb;
  RETURN NEXT is(jsonb_path_query_array(f, '$.templates[*].code') @> '["PUR_CASH"]', false, 'a retired one is not offered');
  RETURN NEXT is((SELECT concat_ws(' ', x ->> 'party', x -> 'accounts', x -> 'credit') FROM jsonb_array_elements(f -> 'templates') WITH ORDINALITY y(x, n) ORDER BY n DESC LIMIT 1),
                 'any [{"param": "owner", "prefix": "44"}] ["44…"]', 'one added since comes last, its party of either kind');
END
$$;

CREATE FUNCTION test."C7-22 the editor submits or discards only the version it saw"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  v int;
  a text;
  s text;
BEGIN
  FOREACH a IN ARRAY ARRAY['submit', 'discard'] LOOP
    d := t.draft('2025-06-10');
    v := (SELECT version FROM core.draft_entry WHERE id = d);
    s := format('SELECT core.draft_finish(%L, %s, %L)', d, v, a);
    RETURN NEXT is((t.run('youssef', s)).code, 'SYNC-PERM-01', a || ': only the maker');
    PERFORM t.must('aya', format('UPDATE core.draft_entry SET label = ''Changed after open'' WHERE id = %L', d));
    RETURN NEXT is((t.run('aya', s)).code, 'SYNC-ECR-09', a || ': stale');
    RETURN NEXT is((t.run('aya', format('SELECT core.draft_finish(%L, NULL, %L)', d, a))).code, 'SYNC-ECR-09', a || ': no version');
    RETURN NEXT is((SELECT status::text FROM core.draft_entry WHERE id = d), 'draft', 'still editable');
    RETURN NEXT is((t.run('aya', format('SELECT core.draft_finish(%L, %s, %L)', d, v + 1, a))).code, NULL, a || ': accepted');
    RETURN NEXT is((SELECT status::text FROM core.draft_entry WHERE id = d),
                   CASE WHEN a = 'submit' THEN 'submitted' ELSE 'discarded' END, a || ': current');
    RETURN NEXT is((t.run('aya', s)).code, 'SYNC-ECR-10', a || ': no longer editable');
  END LOOP;
END $$;
