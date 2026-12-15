CREATE FUNCTION test."C7-1 an edit adds one to the version"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  v int := (SELECT version FROM core.draft_entry WHERE id = d);
BEGIN
  PERFORM t.must('salma', format('UPDATE core.draft_line SET debit = 900 WHERE draft_id = %L AND line_no = 1', d));
  RETURN NEXT is((SELECT version FROM core.draft_entry WHERE id = d), v + 1, 'a line changed');
  PERFORM t.must('salma', format('DELETE FROM core.draft_line WHERE draft_id = %L AND line_no = 2', d));
  RETURN NEXT is((SELECT version FROM core.draft_entry WHERE id = d), v + 2, 'a line deleted');
  PERFORM t.must('salma', format('UPDATE core.draft_entry SET label = ''Office rent'' WHERE id = %L', d));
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
  FOREACH who IN ARRAY ARRAY['salma', 'youssef', 'kenza', 'omar', 'ilyas'] LOOP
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
  PERFORM t.must('salma', format('UPDATE core.draft_line SET debit = 1234.5 WHERE draft_id = %L AND line_no = 1', d));
  r := t.run('salma', format('SELECT core.draft_submit(%L)', d));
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
  RETURN NEXT is(t.must('salma', format(s, 'draft_entry', 'id', d)), '1', 'the maker does');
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
  PERFORM t.must('salma', format('UPDATE core.draft_entry SET piece_ref = NULL WHERE id = %L', d));
  r := t.run('salma', format('SELECT core.draft_submit(%L)', d));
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
  d1 uuid := t.must('salma', format(mk, t.purchase(i, '{"piece_ref": "F-12"}')));
  d2 uuid := t.must('salma', format(mk, t.purchase(i, '{"piece_ref": " f-12 "}')));
  d3 uuid := t.must('salma', format(mk, t.purchase(i, jsonb_build_object('piece_ref', 'F-12', 'party_id', t.party('Hassan')))));
  w  jsonb;
  e  bigint;
BEGIN
  w := t.must('salma', format('SELECT core.draft_submit(%L)', d1));
  RETURN NEXT is(w -> 0 ->> 'message', 'Possible duplicate: piece F-12 for this party is already in a draft', 'in a live draft');
  e := t.must('kenza', t.approve(d1));
  w := t.must('salma', format('SELECT core.draft_submit(%L)', d2));
  RETURN NEXT is(w -> 0 ->> 'message', (SELECT 'Possible duplicate: piece f-12 for this party is already in ' || ref FROM core.entry WHERE id = e), 'in an entry');
  RETURN NEXT is((SELECT status::text FROM core.draft_entry WHERE id = d2), 'submitted', 'submitted all the same');
  RETURN NEXT is(t.must('salma', format('SELECT core.draft_submit(%L)', d3)), '[]', 'another party: no warning');
END $$;

CREATE FUNCTION test."C7-7 a draft has at most 500 lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  s text := 'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit) SELECT %L, n, ''6131'', 1 FROM generate_series(3, %s) n';
BEGIN
  RETURN NEXT is((t.run('salma', format(s, d, 501))).code, 'SYNC-ECR-14', '501');
  RETURN NEXT is((t.run('salma', format(s, d, 500))).code, NULL, '500');
END $$;

CREATE FUNCTION test."C7-8 a draft in a closed month saves, not submits"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  r t.result;
BEGIN
  PERFORM t.close_upto('2025-02-28');
  d := t.draft('2025-01-10');
  r := t.run('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN NEXT is(r.code, 'SYNC-ECR-06', 'refused');
  RETURN NEXT is(r.message, 'Month 01/2025 is closed; date it in 03/2025', 'names the first open month');
END $$;

CREATE FUNCTION test."C7-9 a draft after today is not submitted"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  tomorrow uuid := t.draft('2025-06-30');
  today    uuid := t.draft('2025-06-29');
BEGIN
  RETURN NEXT is((t.run('salma', format('SELECT core.draft_submit(%L)', tomorrow))).code, 'SYNC-ECR-08', 'tomorrow');
  RETURN NEXT is((t.run('salma', format('SELECT core.draft_submit(%L)', today))).code, NULL, 'today');
END $$;

CREATE FUNCTION test."C7-11 the submit audit row holds the draft and lines"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.submitted('2025-06-10', 'salma', 321);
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
  RETURN NEXT is((t.run('salma', format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 3, ''6131'', 2.705, 0)', d))).code,
                 'SYNC-ECR-18', 'a debit of 2.705');
  RETURN NEXT is((t.run('salma', format('UPDATE core.draft_line SET credit = 1000.001 WHERE draft_id = %L AND line_no = 2', d))).code,
                 'SYNC-ECR-18', 'a credit of 1000.001');
  PERFORM t.must('salma', format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 3, ''6131'', 2.7, 0)', d));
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
  PERFORM t.must('salma', format('UPDATE core.draft_entry SET label = ''Office rent'' WHERE id = %L', d));
  PERFORM t.must('salma', format('UPDATE core.draft_line SET debit = 900 WHERE draft_id = %L AND line_no = 1', d));
  RETURN NEXT is((SELECT status_at FROM core.draft_entry WHERE id = d), s0, 'edits keep it');
  RETURN NEXT is((t.run('salma', format('UPDATE core.draft_entry SET status_at = now() WHERE id = %L', d))).code, '42501',
                 'the accountant cannot write it');
  UPDATE core.draft_entry SET status_at = '2000-01-01' WHERE id = d;
  RETURN NEXT is((SELECT status_at FROM core.draft_entry WHERE id = d), s0, 'nor can a function: the trigger keeps it');
  PERFORM t.must('salma', format('UPDATE core.draft_line SET debit = 1000 WHERE draft_id = %L AND line_no = 1', d));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  s1 := (SELECT status_at FROM core.draft_entry WHERE id = d);
  RETURN NEXT ok(s1 > s0, 'submitted: it moves');
  PERFORM t.must('salma', format('SELECT core.draft_withdraw(%L)', d));
  RETURN NEXT ok((SELECT status_at FROM core.draft_entry WHERE id = d) > s1, 'withdrawn: it moves again, though no content changed');
END $$;
