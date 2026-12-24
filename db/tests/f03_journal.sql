-- Journal (features/journal.md): the month the screen shows, core.journal_month().

CREATE FUNCTION t.today(d date) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.company SET demo_today = d;
END;

-- A purchase from Atlas, posted on `on_date`: 6131 120,00 to 4411 (Atlas).
CREATE FUNCTION t.bought(on_date date) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (''ACH'', %L, ''Purchase'', ''A-1'') RETURNING id', on_date));
BEGIN
  PERFORM t.must('aya', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, party_id) VALUES (%1$L, 1, ''6131'', 120, 0, NULL), (%1$L, 2, ''4411'', 0, 120, %2$L)',
    d, t.party('Atlas')));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d));
END
$$;

CREATE FUNCTION t.month(who text DEFAULT 'ilyas') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, 'SELECT core.journal_month()')::jsonb;

-- The rows of the month as text: `day journal kind number-or-piece debit`, in their order.
CREATE FUNCTION t.rows(m jsonb) RETURNS text[]
  LANGUAGE sql
  RETURN (SELECT array_agg(format('%s %s %s %s %s', right(r ->> 'date', 2), r ->> 'journal', r ->> 'kind',
                                  coalesce(r ->> 'number', r ->> 'piece_ref', '-'), r ->> 'debit') ORDER BY n)
            FROM jsonb_array_elements(m -> 'rows') WITH ORDINALITY x(r, n));

CREATE FUNCTION test."F3-8 the month holds its entries and open drafts, in date and journal order"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  m jsonb;
  d uuid;
BEGIN
  PERFORM t.today('2025-06-29');
  PERFORM t.posted('2025-05-31', 50);                                  -- May: not in June
  PERFORM t.posted('2025-06-10', 300);
  d := t.submitted('2025-06-10', 'aya', 40);
  UPDATE core.draft_entry SET journal_code = 'ACH' WHERE id = d;       -- purchases come before general on a day
  PERFORM t.draft('2025-06-12', 'aya', 20);                            -- a draft not yet submitted shows too
  PERFORM t.draft('2025-06-10', 'aya', 5);                             -- an OD draft beside the OD entry: after it
  d := t.submitted('2025-06-11', 'aya', 70);
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(id, version, ''Wrong account used'') FROM core.draft_entry WHERE id = %L', d));
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', t.draft('2025-06-12', 'aya', 7)));
  PERFORM t.today('2025-07-02');
  PERFORM t.posted('2025-07-01', 60);                                  -- July: not in June
  PERFORM t.today('2025-06-29');
  m := t.month();
  RETURN NEXT is(m ->> 'as_of', '2025-06-29', 'the books'' day');
  RETURN NEXT is(ARRAY[m ->> 'from', m ->> 'to'], ARRAY['2025-06-01', '2025-06-30'], 'its month');
  RETURN NEXT is(t.rows(m), ARRAY['10 ACH draft P-1 40.00', '10 OD entry ' || (SELECT ref FROM core.entry WHERE entry_date = '2025-06-10') || ' 300.00',
                                  '10 OD draft P-1 5.00', '11 OD draft P-1 70.00', '12 OD draft P-1 20.00'],
                 'entries and the drafts not posted nor discarded (a rejected one too), by day, then journal, an entry before a draft');
  RETURN NEXT is((SELECT r ->> 'status' FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'date' = '2025-06-11'), 'rejected', 'its status');
  RETURN NEXT is(ARRAY[(m ->> 'count')::int, (m ->> 'drafts')::int], ARRAY[5, 4], 'counts');
  RETURN NEXT is(ARRAY[m ->> 'debit', m ->> 'credit', m ->> 'balanced'], ARRAY['435.00', '435.00', 'true'],
                 'debit and credit of the month, entries and drafts together');
  RETURN NEXT is((SELECT array_agg(j ->> 'code' || ' ' || (j ->> 'count')) FROM jsonb_array_elements(m -> 'journals') j),
                 ARRAY['ACH 1', 'VTE 0', 'BQ 0', 'CAI 0', 'OD 4'], 'the journals in their order, with their counts; not the opening one');
  RETURN NEXT is(t.month('aya'), m, 'the accountant reads the same month, to the byte');
  RETURN NEXT is(t.month('omar'), m, 'and the auditor');
  -- C7.9: a draft saved with one side only
  DELETE FROM core.draft_line WHERE draft_id = (SELECT id FROM core.draft_entry WHERE entry_date = '2025-06-12' AND status = 'draft') AND line_no = 1;
  m := t.month();
  RETURN NEXT is(ARRAY[m ->> 'debit', m ->> 'credit', m ->> 'balanced'], ARRAY['415.00', '435.00', 'false'], 'the month no longer balances');
  RETURN NEXT is((SELECT ARRAY[r ->> 'debit', r ->> 'credit', r ->> 'balanced', r ->> 'amount', r ->> 'difference']
                    FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'date' = '2025-06-12'),
                 ARRAY['0.00', '20.00', 'false', '20.00', '-20.00'], 'the draft: its sides, its larger side and its difference');
END
$$;

CREATE FUNCTION test."F3-9 a row shows its party, its lines, who made it and who validates it"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  m jsonb;
  r jsonb;
  d uuid;
  e bigint;
BEGIN
  PERFORM t.today('2025-06-29');
  e := t.bought('2025-06-03');
  d := t.draft('2025-06-20', 'aya', 90);
  PERFORM t.draft('2025-06-21', 'aya', 15);
  UPDATE core.draft_entry SET meta = '{"inv": {"invoice_id": "00000000-0000-0000-0000-000000000001"}}' WHERE entry_date = '2025-06-21';
  m := t.month();
  r := m #> '{rows,0}';
  RETURN NEXT is(r ->> 'party', 'Atlas', 'the party of its first line that has one');
  RETURN NEXT is(r ->> 'number', (SELECT ref FROM core.entry WHERE id = e), 'an entry shows its number');
  RETURN NEXT is(ARRAY[r ->> 'maker', r ->> 'checker'], ARRAY['Aya', 'Ilyas'], 'an entry: its maker and its checker');
  RETURN NEXT ok(r ->> 'validated_at' IS NOT NULL AND r -> 'checkers' = 'null', 'when it was validated; nobody left to validate it');
  RETURN NEXT is((SELECT string_agg(format('%s %s %s', l ->> 'account_no', l ->> 'debit', l ->> 'credit'), ' | ')
                    FROM jsonb_array_elements(r -> 'lines') l), '6131 120.00 0.00 | 4411 0.00 120.00', 'its lines, in their order');
  RETURN NEXT ok((SELECT bool_and(l ->> 'account' IS NOT NULL) FROM jsonb_array_elements(r -> 'lines') l), 'each with its account''s label');
  r := m #> '{rows,1}';
  RETURN NEXT is(ARRAY[r ->> 'kind', r ->> 'status', r ->> 'number', r ->> 'party', r ->> 'receipt'],
                 ARRAY['draft', 'draft', NULL, NULL, 'false'], 'a draft by hand: no number yet, no party, no receipt');
  RETURN NEXT is(r ->> 'draft_id', d::text, 'its id');
  RETURN NEXT is((r ->> 'version')::int, (SELECT version FROM core.draft_entry WHERE id = d), 'and the version it shows');
  RETURN NEXT is(r -> 'checkers', (SELECT jsonb_agg(u.full_name ORDER BY u.full_name) FROM core.app_user u
                                    WHERE u.role = 'finance_manager' AND u.active), 'who may validate it: the finance managers');
  r := m #> '{rows,2}';
  RETURN NEXT is(r ->> 'receipt', 'true', 'a draft from a plugin has its receipt there');
  RETURN NEXT is(ARRAY[r ->> 'invoice_id', m #>> '{rows,1,invoice_id}'], ARRAY['00000000-0000-0000-0000-000000000001', NULL], 'and names its invoice, if it is of one');
  UPDATE core.draft_entry SET document_id = t.must('aya', t.upload($q$'%PDF-1.4 journal'::bytea$q$, 'nour.pdf'))::uuid WHERE id = d;
  r := t.month() #> '{rows,1}';
  RETURN NEXT is(ARRAY[r ->> 'receipt', r ->> 'document'], ARRAY['true', 'nour.pdf'], 'a draft with a document: its receipt, and its file''s name');
  -- R.6: neither an inactive manager nor the maker, were the maker one
  UPDATE core.app_user SET active = false WHERE email = 'hicham@sync.test';
  UPDATE core.app_user SET role = 'finance_manager' WHERE email = 'aya@sync.test';
  RETURN NEXT is(t.month('ilyas') #> '{rows,1,checkers}', '["Ilyas"]'::jsonb, 'only the active finance managers who did not make it');
END
$$;

CREATE FUNCTION test."F3-10 the sysadmin reads no month; a reversed entry shows its reversal"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
  m jsonb;
BEGIN
  PERFORM t.today('2025-06-29');
  RETURN NEXT is((t.run('admin', 'SELECT core.journal_month()')).code, '42501', 'the sysadmin cannot call it');
  -- in a session of its own: no plan another role cached earlier in this session is reused
  DISCARD PLANS;
  RETURN NEXT is((t.run('omar', 'SELECT core.journal_month()')).code, NULL, 'the auditor reads it');
  RETURN NEXT is((t.run('omar', 'SELECT core.journal_lines()')).code, NULL, 'and the list');
  e := t.posted('2025-06-05', 80);
  PERFORM t.reversed(e);
  m := t.month();
  RETURN NEXT is((SELECT r ->> 'reversed_by' FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'number' = (SELECT ref FROM core.entry WHERE id = e)),
                 (SELECT ref FROM core.entry WHERE reverses_entry_id = e), 'the original names its reversal');
  RETURN NEXT is((SELECT r ->> 'reverses' FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'number' = (SELECT ref FROM core.entry WHERE reverses_entry_id = e)),
                 (SELECT ref FROM core.entry WHERE id = e), 'the reversal names the original');
  -- C8.22: refs repeat each fiscal year, so a reversal is tied to its entry by id
  RETURN NEXT is((SELECT r ->> 'reverses_id' FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'number' = (SELECT ref FROM core.entry WHERE reverses_entry_id = e)),
                 e::text, 'the reversal gives the id of the entry it reverses');
  e := t.posted('2025-06-07', 30);
  PERFORM t.must('aya', format('SELECT core.entry_reverse(%s)', e));
  m := t.month();
  RETURN NEXT is((SELECT array_agg(r ->> 'reverses_id') FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'kind' = 'draft'),
                 ARRAY[e::text], 'and so does a reversal still a draft');
  RETURN NEXT is((SELECT count(*)::int FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'kind' = 'entry' AND r ->> 'reverses_id' IS NOT NULL), 1,
                 'an entry that reverses nothing gives none');
END
$$;

CREATE FUNCTION test."F3-11 a draft sent back shows its reason; an entry gives its id"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  e bigint;
  row_of jsonb;
BEGIN
  PERFORM t.today('2025-06-29');
  e := t.posted('2025-06-05', 80);
  d := t.submitted('2025-06-11', 'aya', 70);
  RETURN NEXT is((SELECT r ->> 'reason' FROM jsonb_array_elements(t.month() -> 'rows') r WHERE r ->> 'draft_id' = d::text), NULL,
                 'a submitted draft has no reason');
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, version, ''  Wrong account used  '') FROM core.draft_entry WHERE id = %1$L', d));
  row_of := (SELECT r FROM jsonb_array_elements(t.month('aya') -> 'rows') r WHERE r ->> 'draft_id' = d::text);
  RETURN NEXT is(ARRAY[row_of ->> 'status', row_of ->> 'reason'], ARRAY['rejected', 'Wrong account used'],
                 'sent back: its reason, as the database kept it, read by its maker');
  -- C7.1: edited, then submitted again
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET label = ''Rent, fixed'' WHERE id = %L', d));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  row_of := (SELECT r FROM jsonb_array_elements(t.month() -> 'rows') r WHERE r ->> 'draft_id' = d::text);
  RETURN NEXT is(ARRAY[row_of ->> 'draft_id', row_of ->> 'status', row_of ->> 'label', coalesce(row_of ->> 'reason', 'none')],
                 ARRAY[d::text, 'submitted', 'Rent, fixed', 'none'], 'submitted again: still in the month, and the reason no longer shows');
  row_of := (SELECT r FROM jsonb_array_elements(t.month() -> 'rows') r WHERE r ->> 'kind' = 'entry');
  RETURN NEXT is(ARRAY[row_of ->> 'entry_id', row_of ->> 'reason'], ARRAY[e::text, NULL], 'an entry: its id, and no reason');
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_reverse(%s)', row_of ->> 'entry_id'))).code, NULL, 'which core.entry_reverse takes');
END
$$;

CREATE FUNCTION t.lines(who text, args text DEFAULT '') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, format('SELECT core.journal_lines(%s)', args))::jsonb;

CREATE FUNCTION test."F3-1 filter by account prefix 61 returns only lines on accounts starting with 61"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  m jsonb;
BEGIN
  PERFORM t.today('2025-06-29');
  PERFORM t.posted('2025-06-05', 80, '6131');
  PERFORM t.posted('2025-06-06', 40, '6125');
  PERFORM t.posted('2025-06-07', 25, '7111');
  PERFORM t.draft('2025-06-08', 'aya', 60);                           -- a draft is not in the list (F3.20)
  m := t.lines('aya', 'account => ''61''');
  RETURN NEXT is((SELECT array_agg(l ->> 'account_no' ORDER BY n) FROM jsonb_array_elements(m -> 'lines') WITH ORDINALITY x(l, n)),
                 ARRAY['6125', '6131'], 'only lines on 61… accounts, newest first');
  RETURN NEXT is((SELECT count(*)::int FROM jsonb_array_elements(t.lines('aya', 'account => ''6131''') -> 'lines')), 1,
                 'a whole number is its own prefix');
  RETURN NEXT is(t.lines('aya', 'account => ''61%''') -> 'lines', '[]'::jsonb, 'a pattern character is only a character');
END
$$;

CREATE FUNCTION test."F3-7 first page of a filter over 50 000 lines in under 1 second"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  start timestamptz;
  m jsonb;
BEGIN
  PERFORM t.today('2025-06-29');
  -- 12 500 entries of 4 lines, written with the triggers off: only the reading is timed (as C13-2)
  SET LOCAL session_replication_role = replica;
  INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
  SELECT y.id, 'OD', n, date '2025-01-01' + n % 180, 'Rent ' || n, 'P-' || n, gen_random_uuid(), t.uid('aya'), t.uid('ilyas'), now()
    FROM core.fiscal_year y, generate_series(1, 12500) n WHERE date '2025-01-01' BETWEEN y.starts_on AND y.ends_on;
  INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit)
  SELECT e.id, v.n, v.a, v.d, v.c FROM core.entry e,
         (VALUES (1, '6131', 100, 0), (2, '6125', 50, 0), (3, '34552', 30, 0), (4, '5141', 0, 180)) v(n, a, d, c);
  SET LOCAL session_replication_role = origin;
  ANALYZE core.entry, core.entry_line;
  RETURN NEXT is((SELECT count(*) FROM core.entry_line), 50000::bigint, '50 000 lines');
  start := clock_timestamp();
  m := t.lines('aya', 'account => ''6125'', amount_from => 50, search => ''rent''');
  RETURN NEXT cmp_ok(clock_timestamp() - start, '<', interval '1 second', 'the first page of a filter, under a second');
  RETURN NEXT is(jsonb_array_length(m -> 'lines'), 50, 'a page of 50');
  start := clock_timestamp();
  m := t.lines('aya', format('account => ''6125'', amount_from => 50, search => ''rent'', after => %L', m ->> 'next'));
  RETURN NEXT cmp_ok(clock_timestamp() - start, '<', interval '1 second', 'and its next page too');
  RETURN NEXT is(ARRAY(SELECT l ->> 'key' FROM jsonb_array_elements(m -> 'lines') l),
                 ARRAY(SELECT 'l' || l.id FROM core.entry_line l JOIN core.entry x ON x.id = l.entry_id WHERE l.account_no = '6125'
                        ORDER BY x.entry_date DESC, x.id DESC LIMIT 50 OFFSET 50), 'the 50 lines after them');
  start := clock_timestamp();
  m := t.lines('aya', 'search => ''nothing like this''');
  RETURN NEXT cmp_ok(clock_timestamp() - start, '<', interval '1 second', 'a filter nothing matches reads every line, under a second');
END
$$;

CREATE FUNCTION test."F3-13 the list pages by keyset, newest first, every line once; each filter; one entry for the panel"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p1 jsonb;
  p2 jsonb;
  e bigint;
  keys text[];
  bad text;
BEGIN
  PERFORM t.today('2025-06-29');
  FOR i IN 1..30 LOOP PERFORM t.posted('2025-06-01'::date + (i % 20), 10 * i); END LOOP;    -- 60 lines
  p1 := t.lines('omar');
  RETURN NEXT is(jsonb_array_length(p1 -> 'lines'), 50, 'a page holds 50 lines');
  RETURN NEXT ok(p1 ->> 'next' IS NOT NULL, 'and says where the next starts');
  PERFORM t.posted('2025-06-25', 7);                                                          -- a newer entry meanwhile
  p2 := t.lines('omar', format('after => %L', p1 ->> 'next'));
  RETURN NEXT is(jsonb_array_length(p2 -> 'lines'), 10, 'the next page: the 10 left, not the new one');
  RETURN NEXT is(p2 -> 'next', 'null'::jsonb, 'and no page after it');
  keys := ARRAY(SELECT l ->> 'key' FROM jsonb_array_elements((p1 -> 'lines') || (p2 -> 'lines')) l);
  RETURN NEXT is((SELECT count(DISTINCT k)::int FROM unnest(keys) k), 60, 'every line once, none twice');
  RETURN NEXT is(keys, ARRAY(SELECT 'l' || l.id FROM core.entry_line l JOIN core.entry x ON x.id = l.entry_id
                              WHERE x.id <> (SELECT max(id) FROM core.entry) ORDER BY x.entry_date DESC, x.id DESC, l.line_no),
                 'newest first: by date, then the later entry, its lines in order');
  e := (SELECT min(id) FROM core.entry);
  PERFORM t.reversed(e);
  RETURN NEXT is((SELECT array_agg(DISTINCT l ->> 'entry_id') FROM jsonb_array_elements(t.lines('omar', 'status => ''reversed''') -> 'lines') l),
                 ARRAY[e::text], 'status reversed: the entry that has a reversal');
  RETURN NEXT ok(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(t.lines('omar', 'status => ''validated''') -> 'lines') l WHERE l ->> 'entry_id' = e::text),
                 'status validated: not it');
  RETURN NEXT is((t.run('omar', 'SELECT core.journal_lines(status => ''posted'')')).code, '22023', 'an unknown status is refused');
  RETURN NEXT is((t.run('omar', 'SELECT core.journal_lines(after => ''1; DROP'')')).code, '22023', 'so is a malformed page key');
  FOREACH bad IN ARRAY ARRAY['amount_from => 2.700', 'amount_to => 2.700', 'amount_from => -5', 'amount_to => -5',
      'amount_from => ''NaN''', 'amount_to => ''NaN''', 'amount_from => ''infinity''', 'amount_to => ''infinity''',
      'date_from => ''-infinity''', 'date_to => ''infinity'''] LOOP
    RETURN NEXT is((t.run('omar', format('SELECT core.journal_lines(%s)', bad))).code, '22023', 'refused, as the screen does (G2, G3.1): ' || bad);
  END LOOP;
  RETURN NEXT is((t.run('admin', 'SELECT core.journal_lines()')).code, '42501', 'the sysadmin cannot read the list');
  -- F3.22: one entry, as a row of the month
  RETURN NEXT is(t.must('omar', format('SELECT core.journal_entry(%s)', e))::jsonb,
                 (SELECT r FROM jsonb_array_elements(t.month('omar') -> 'rows') r WHERE r ->> 'key' = 'e' || e)
                   || '{"reversal_waiting": false}', 'one entry: the panel''s row, as the month gives it');
  e := (SELECT max(id) FROM core.entry WHERE reverses_entry_id IS NULL AND id NOT IN (SELECT reverses_entry_id FROM core.entry WHERE reverses_entry_id IS NOT NULL));
  PERFORM t.must('aya', format('SELECT core.entry_reverse(%s)', e));
  RETURN NEXT is(t.must('aya', format('SELECT core.journal_entry(%s)', e))::jsonb ->> 'reversal_waiting', 'true', 'its reversal waiting, as a draft');
  RETURN NEXT is((t.run('admin', format('SELECT core.journal_entry(%s)', e))).code, '42501', 'the sysadmin cannot read it');
END
$$;

-- The lines a filter gives, as `entry label:line number`, in the list's order.
CREATE FUNCTION t.found(args text) RETURNS text
  LANGUAGE sql
  RETURN (SELECT coalesce(string_agg(format('%s:%s', x.label, l.line_no), ' ' ORDER BY n), '')
            FROM jsonb_array_elements(t.lines('omar', args) -> 'lines') WITH ORDINALITY j(v, n)
            JOIN core.entry_line l ON 'l' || l.id = v ->> 'key' JOIN core.entry x ON x.id = l.entry_id);

CREATE FUNCTION test."F3-15 each filter gives the lines that match and no other; a page may end inside an entry"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r record;
  p jsonb;
  k text;
  keys text[] := '{}';
BEGIN
  PERFORM t.today('2025-06-29');
  -- three entries that differ in every filter, written with the triggers off: only the reading is tested (as F3-7)
  SET LOCAL session_replication_role = replica;
  INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
  SELECT y.id, v.j, v.n, v.d, v.l, v.p, gen_random_uuid(), t.uid('aya'), t.uid('ilyas'), now()
    FROM core.fiscal_year y, (VALUES ('ACH', 71, date '2025-06-10', 'One', 'PX-1'), ('OD', 72, date '2025-06-11', 'Two', 'PX-2'),
                                     ('OD', 73, date '2025-06-12', 'Three', 'PY-3')) v(j, n, d, l, p)
   WHERE v.d BETWEEN y.starts_on AND y.ends_on;
  -- C9.6: Three reverses Two: Two is reversed, and Three itself is validated
  UPDATE core.entry SET reverses_entry_id = (SELECT x.id FROM core.entry x WHERE x.label = 'Two') WHERE label = 'Three';
  INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit, party_id, label)
  SELECT e.id, v.n, v.a, v.d, v.c, CASE WHEN v.party THEN t.party('Atlas') END, v.l
    FROM core.entry e JOIN (VALUES
      ('One', 1, '6131', 10, 0, false, NULL), ('One', 2, '4411', 0, 10, true, NULL),
      ('Two', 1, '6125', 20, 0, false, 'Water bill'), ('Two', 2, '5141', 0, 20, false, NULL),
      ('Three', 1, '6131', 30, 0, false, NULL), ('Three', 2, '5141', 0, 30, false, NULL)) v(e, n, a, d, c, party, l) ON v.e = e.label;
  SET LOCAL session_replication_role = origin;
  FOR r IN SELECT * FROM (VALUES
      ('', 'Three:1 Three:2 Two:1 Two:2 One:1 One:2'),
      ('journal => ''ACH''', 'One:1 One:2'),
      ('date_from => ''2025-06-11''', 'Three:1 Three:2 Two:1 Two:2'),
      ('date_to => ''2025-06-11''', 'Two:1 Two:2 One:1 One:2'),
      ('account => ''61''', 'Three:1 Two:1 One:1'),
      ('party => ''aTL''', 'One:2'),
      ('amount_from => 20', 'Three:1 Three:2 Two:1 Two:2'),
      ('amount_to => 20', 'Two:1 Two:2 One:1 One:2'),
      ('status => ''validated''', 'Three:1 Three:2 One:1 One:2'),
      ('status => ''reversed''', 'Two:1 Two:2'),
      ('search => ''tHREE''', 'Three:1 Three:2'),
      ('search => ''water''', 'Two:1'),
      ('search => ''px-''', 'Two:1 Two:2 One:1 One:2'),
      ('search => ''ach-0071''', 'One:1 One:2')) v(args, want) LOOP
    RETURN NEXT is(t.found(r.args), r.want, coalesce(nullif(r.args, ''), 'no filter'));
  END LOOP;
  -- F3.3: 20 entries of 3 lines after these: line 50 is the second of its entry, and the next page starts at its third
  SET LOCAL session_replication_role = replica;
  INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
  SELECT y.id, 'OD', 100 + n, '2025-06-20', 'Long ' || n, 'L-' || n, gen_random_uuid(), t.uid('aya'), t.uid('ilyas'), now()
    FROM core.fiscal_year y, generate_series(1, 20) n WHERE date '2025-06-20' BETWEEN y.starts_on AND y.ends_on;
  INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit)
  SELECT e.id, v.n, v.a, v.d, v.c FROM core.entry e, (VALUES (1, '6131', 100, 0), (2, '34552', 20, 0), (3, '5141', 0, 120)) v(n, a, d, c)
   WHERE e.label LIKE 'Long %';
  SET LOCAL session_replication_role = origin;
  LOOP
    p := t.lines('omar', format('after => %L', k));
    keys := keys || ARRAY(SELECT l ->> 'key' FROM jsonb_array_elements(p -> 'lines') l);
    k := p ->> 'next';
    EXIT WHEN k IS NULL;
    RETURN NEXT matches(k, '\.2$', 'the page ends inside an entry');
  END LOOP;
  RETURN NEXT is(keys, ARRAY(SELECT 'l' || l.id FROM core.entry_line l JOIN core.entry x ON x.id = l.entry_id
                              ORDER BY x.entry_date DESC, x.id DESC, l.line_no), 'every line once, in order, across it');
END
$$;

-- An account over the month of `on_date`, as the panel's T.
CREATE FUNCTION t.account(account_no text, on_date date, who text DEFAULT 'omar') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, format('SELECT core.account_month(%L, %L)', account_no, on_date))::jsonb;

-- Its figures as text: opening side, debit, credit, closing side.
CREATE FUNCTION t.balance(a jsonb) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN concat_ws(' ', a ->> 'opening', coalesce(a ->> 'opening_side', '-'), a ->> 'debit', a ->> 'credit', a ->> 'closing', coalesce(a ->> 'closing_side', '-'));

CREATE TYPE t.trial AS (account_no text, opening numeric, debit numeric, credit numeric, closing numeric);

CREATE FUNCTION test."F3-2 the T-account closing balance equals the trial balance for that account and range"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
  a jsonb;
  r t.trial;
  seen int := 0;
  who text;
BEGIN
  PERFORM t.today('2025-06-29');
  PERFORM t.posted('2025-05-10', 300);                                 -- 6131 300 / 5141: June opens on it
  e := t.posted('2025-06-05', 80);
  PERFORM t.posted('2025-06-05', 20, '6125');
  PERFORM t.purchased();                                               -- 6131 100, 34552 20 / 4411, on 10/06
  PERFORM t.bought('2025-06-03');                                      -- 6131 120 / 4411
  PERFORM t.draft('2025-06-08', 'aya', 999);                           -- a draft does not count (C7.15)
  PERFORM t.reversed(e);                                               -- 80 back, on 29/06
  -- every account of the trial balance of June, and June's own range
  FOR r IN SELECT x.* FROM json_populate_recordset(NULL::t.trial,
             t.must('omar', 'SELECT json_agg(b) FROM core.trial_balance(''2025-06-01'', ''2025-06-30'') b WHERE b.account_no IS NOT NULL')::json) x LOOP
    seen := seen + 1;
    RETURN NEXT is(t.balance(t.account(r.account_no, '2025-06-15')),
                   concat_ws(' ', abs(r.opening), CASE sign(r.opening) WHEN 1 THEN 'debit' WHEN -1 THEN 'credit' ELSE '-' END, r.debit, r.credit,
                             abs(r.closing), CASE sign(r.closing) WHEN 1 THEN 'debit' WHEN -1 THEN 'credit' ELSE '-' END),
                   r.account_no || ' as in the trial balance');
  END LOOP;
  RETURN NEXT is(seen, 5, 'five accounts');
  a := t.account('6131', '2025-06-15');
  RETURN NEXT is(t.balance(a), '300.00 debit 300.00 80.00 520.00 debit', 'opening, debits, credits, closing, each balance with its side');
  RETURN NEXT is(t.balance(t.account('4411', '2025-06-01')), '0.00 - 0.00 240.00 240.00 credit', 'a balance on the credit side; an opening of 0 has none');
  RETURN NEXT is((SELECT array_agg(concat_ws(' ', right(l ->> 'date', 2), l ->> 'side', l ->> 'amount') ORDER BY n)
                    FROM jsonb_array_elements(a -> 'lines') WITH ORDINALITY x(l, n)),
                 ARRAY['03 debit 120.00', '05 debit 80.00', '10 debit 100.00', '29 credit 80.00'], 'its movements, oldest first, without the draft');
  RETURN NEXT is((SELECT array_agg(concat_ws(' ', l ->> 'key', l ->> 'entry_id', l ->> 'entry_key', l ->> 'ref', l ->> 'label') ORDER BY n)
                    FROM jsonb_array_elements(a -> 'lines') WITH ORDINALITY x(l, n)),
                 ARRAY(SELECT concat_ws(' ', 'l' || l.id, x.id, 'e' || x.id, x.ref, x.label) FROM core.entry x JOIN core.entry_line l ON l.entry_id = x.id
                        WHERE l.account_no = '6131' AND x.entry_date >= '2025-06-01' ORDER BY x.entry_date, x.id, l.line_no), 'each names its entry');
  -- C3.11: an account with sub-accounts holds theirs
  RETURN NEXT is(t.balance(t.account('3455', '2025-06-15')), '0.00 - 20.00 0.00 20.00 debit', 'an account with sub-accounts, which the trial balance has no row for');
  RETURN NEXT is(t.account('3455', '2025-06-15') -> 'lines', t.account('34552', '2025-06-15') -> 'lines', 'and their movements');
  RETURN NEXT is(t.balance(t.account('6131', '2024-02-10')) || ' ' || (t.account('6131', '2024-02-10') ->> 'to'), '0.00 - 0.00 0.00 0.00 - 2024-02-29',
                 'a month of no fiscal year: nothing, not a refusal');
  RETURN NEXT is((t.run('omar', 'SELECT core.account_month(''9999'', ''2025-06-15'')')).code, 'P0002', 'no such account');
  RETURN NEXT is((t.run('admin', 'SELECT core.account_month(''6131'', ''2025-06-15'')')).code, '42501', 'the sysadmin cannot read it');
  FOREACH who IN ARRAY ARRAY['aya', 'ilyas', 'omar'] LOOP
    DISCARD PLANS;
    RETURN NEXT is(t.account('6131', '2025-06-15', who), a, who || ' reads the same');
  END LOOP;
END
$$;

CREATE FUNCTION test."F3-17 the T of a period that starts inside a month; of a year of 50 000 lines, 50 movements, in under 1 second"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  start timestamptz;
  a jsonb;
BEGIN
  PERFORM t.today('2025-06-29');
  -- as C13-2: 12 500 entries of 4 lines, sealed, written with the triggers off: only the reading is timed
  SET LOCAL session_replication_role = replica;
  INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
  SELECT y.id, 'OD', n, date '2025-01-01' + n % 180, 'x', 'x', gen_random_uuid(), t.uid('aya'), t.uid('ilyas'), now()
    FROM core.fiscal_year y, generate_series(1, 12500) n WHERE date '2025-01-01' BETWEEN y.starts_on AND y.ends_on;
  INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit)
  SELECT e.id, v.n, v.a, v.d, v.c FROM core.entry e,
         (VALUES (1, '6131', 100, 0), (2, '6125', 50, 0), (3, '34552', 30, 0), (4, '5141', 0, 180)) v(n, a, d, c);
  INSERT INTO core.entry_seal (entry_id, prev_hash, hash) SELECT id, sha256(convert_to(id::text, 'UTF8')), sha256('x') FROM core.entry ORDER BY id;
  -- a year that starts on 20/11/2024: its first period is not the calendar month
  INSERT INTO core.fiscal_year (label, starts_on, ends_on, status, closed_at) VALUES ('2024s', '2024-11-20', '2024-12-31', 'closed', now());
  INSERT INTO core.period (fiscal_year_id, starts_on, ends_on, status, closed_at) SELECT id, '2024-11-20', '2024-11-30', 'closed', now() FROM core.fiscal_year WHERE label = '2024s';
  SET LOCAL session_replication_role = origin;
  ANALYZE core.entry, core.entry_line, core.entry_seal;
  start := clock_timestamp();
  a := t.account('5141', '2025-05-15');
  RETURN NEXT cmp_ok(clock_timestamp() - start, '<', interval '1 second', 'under a second');
  RETURN NEXT is(jsonb_array_length(a -> 'lines'), 50, 'the first 50 movements');
  RETURN NEXT is((a ->> 'count')::bigint, (SELECT count(*) FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
                                             WHERE l.account_no = '5141' AND e.entry_date BETWEEN '2025-05-01' AND '2025-05-31'), 'of how many');
  RETURN NEXT is((a ->> 'credit')::numeric, 180.00 * (a ->> 'count')::bigint, 'its totals count them all');
  RETURN NEXT is((SELECT array_agg(l ->> 'key' ORDER BY n) FROM jsonb_array_elements(a -> 'lines') WITH ORDINALITY x(l, n)),
                 ARRAY(SELECT 'l' || l.id FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
                        WHERE l.account_no = '5141' AND e.entry_date >= '2025-05-01' ORDER BY e.entry_date, e.id LIMIT 50), 'oldest first');
  a := t.account('5141', '2024-11-25');
  RETURN NEXT is(concat_ws(' ', a ->> 'from', a ->> 'to', a ->> 'closing'), '2024-11-20 2024-11-30 0.00', 'the period, not the calendar month');
END
$$;

CREATE FUNCTION test."F3-19 the T of a year's first month holds its opening entry; of a period that ends inside a month, ends there"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  a jsonb;
BEGIN
  PERFORM t.today('2025-06-29');
  PERFORM t.posted('2025-06-05', 80);
  d := t.opening_draft();                                              -- 2026 opens on 5141, 80 credit
  PERFORM t.must('ilyas', t.approve(d));
  a := t.account('5141', '2026-01-15');
  RETURN NEXT is(t.balance(a), '0.00 - 0.00 80.00 80.00 credit', 'the opening entry is a movement of the first month');
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', x.journal_code, l ->> 'ref', l ->> 'date', l ->> 'side', l ->> 'amount'), ', ')
                    FROM jsonb_array_elements(a -> 'lines') l LEFT JOIN core.entry x ON 'e' || x.id = l ->> 'entry_key'),
                 'AN AN-0001 2026-01-01 credit 80.00', 'and shows as one');
  RETURN NEXT is(t.balance(t.account('5141', '2026-02-15')), '80.00 credit 0.00 0.00 80.00 credit', 'the next month opens on it');
  -- a year that ends on 23/12/2024, one entry on its last day, written with the triggers off: only the reading is tested
  SET LOCAL session_replication_role = replica;
  INSERT INTO core.fiscal_year (label, starts_on, ends_on, status, closed_at) VALUES ('2024s', '2024-11-20', '2024-12-23', 'closed', now());
  INSERT INTO core.period (fiscal_year_id, starts_on, ends_on, status, closed_at)
  SELECT y.id, p.s, p.e, 'closed', now() FROM core.fiscal_year y, (VALUES (date '2024-11-20', date '2024-11-30'), ('2024-12-01', '2024-12-23')) p(s, e) WHERE y.label = '2024s';
  INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, created_by, validated_by, validated_at)
  SELECT y.id, 'OD', v.n, v.d, 'Last', 'L', gen_random_uuid(), t.uid('aya'), t.uid('ilyas'), now()
    FROM core.fiscal_year y, (VALUES (1, date '2024-11-25'), (2, '2024-12-23')) v(n, d) WHERE y.label = '2024s';
  INSERT INTO core.entry_line (entry_id, line_no, account_no, debit, credit)
  SELECT e.id, v.n, v.a, v.d * e.number, v.c * e.number FROM core.entry e, (VALUES (1, '6131', 7, 0), (2, '5141', 0, 7)) v(n, a, d, c) WHERE e.label = 'Last';
  INSERT INTO core.entry_seal (entry_id, prev_hash, hash) SELECT id, sha256(convert_to(id::text, 'UTF8')), sha256('x') FROM core.entry WHERE label = 'Last';
  SET LOCAL session_replication_role = origin;
  a := t.account('6131', '2024-12-10');
  RETURN NEXT is(concat_ws(' ', a ->> 'from', a ->> 'to', t.balance(a), a -> 'lines' -> 0 ->> 'date', a ->> 'count'),
                 '2024-12-01 2024-12-23 7.00 debit 14.00 0.00 21.00 debit 2024-12-23 1', 'C5.18: its last period ends on the year''s last day, included');
  a := t.account('6131', '2024-12-24');
  RETURN NEXT is(concat_ws(' ', a ->> 'from', a ->> 'to', t.balance(a), a ->> 'count'), '2024-12-01 2024-12-31 0.00 - 0.00 0.00 0.00 - 0',
                 'the day after it is in no year');
END
$$;

CREATE FUNCTION test."F3-20 the month lists apart the live drafts of other months, counted nowhere; a draft names its maker"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  m   jsonb;
  bare jsonb;
  d   uuid;
  may uuid;
  gone uuid;
BEGIN
  PERFORM t.today('2025-06-29');
  PERFORM t.posted('2025-06-05', 80);
  d := t.draft('2025-06-20', 'youssef', 5);
  bare := t.month();
  RETURN NEXT is(bare -> 'others', '[]'::jsonb, 'none: an empty list');
  PERFORM t.posted('2025-05-31', 50);                                  -- an entry of May is in no list
  PERFORM t.draft('2025-07-01', 'aya', 30);
  PERFORM t.draft('2025-05-02', 'youssef', 20);
  PERFORM t.draft('2024-12-31', 'aya', 9);
  may := t.submitted('2025-05-31', 'aya', 40);
  gone := t.draft('2025-07-03', 'aya', 7);
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', gone));
  m := t.month();
  RETURN NEXT is((SELECT array_agg(concat_ws(' ', r ->> 'date', r ->> 'status', r ->> 'debit') ORDER BY n) FROM jsonb_array_elements(m -> 'others') WITH ORDINALITY x(r, n)),
                 ARRAY['2024-12-31 draft 9.00', '2025-05-02 draft 20.00', '2025-05-31 submitted 40.00', '2025-07-01 draft 30.00'],
                 'every live draft dated outside the month, by date; no entry, none discarded');
  RETURN NEXT is(m - 'others', bare - 'others', 'the month itself is as without them: rows, counts, sums, tabs');
  RETURN NEXT is((SELECT array_agg(DISTINCT k) FROM jsonb_object_keys(m #> '{others,0}') k), (SELECT array_agg(DISTINCT k) FROM jsonb_object_keys(m #> '{rows,0}') k), 'each as a row of the month');
  RETURN NEXT is((SELECT jsonb_array_length(r -> 'lines') || ' ' || (r ->> 'draft_id') FROM jsonb_array_elements(m -> 'others') r WHERE r ->> 'date' = '2025-05-31'), '2 ' || may, 'with its lines and its id');
  RETURN NEXT is((SELECT r ->> 'maker_id' FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'draft_id' = d::text), t.uid('youssef')::text, 'a draft names its maker by id');
  RETURN NEXT is((SELECT r -> 'maker_id' FROM jsonb_array_elements(m -> 'rows') r WHERE r ->> 'kind' = 'entry'), 'null'::jsonb, 'an entry does not');
  RETURN NEXT is(ARRAY[t.month('aya'), t.month('omar')], ARRAY[m, m], 'the same to every reader');
  PERFORM t.must('ilyas', t.approve(may));
  RETURN NEXT is(jsonb_array_length(t.month() -> 'others'), 3, 'once validated, it is no longer there');
END
$$;

CREATE FUNCTION test."F3-29 any month as the books' own, and the months to choose from"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  m jsonb;
  d uuid;
BEGIN
  PERFORM t.today('2025-06-29');
  PERFORM t.posted('2025-05-31', 50);
  PERFORM t.posted('2025-06-05', 80);
  d := t.draft('2025-05-12', 'aya', 20);
  m := t.must('omar', 'SELECT core.journal_month(''2025-05-20'')')::jsonb;
  RETURN NEXT is(ARRAY[m ->> 'as_of', m ->> 'from', m ->> 'to'], ARRAY['2025-06-29', '2025-05-01', '2025-05-31'], 'May, on the books'' day');
  RETURN NEXT is(ARRAY[m ->> 'count', m ->> 'drafts', m ->> 'debit'], ARRAY['2', '1', '70.00'], 'its rows and sums');
  RETURN NEXT is(jsonb_array_length(m -> 'others'), 0, 'its draft is of the month');
  RETURN NEXT is(t.must('omar', 'SELECT core.journal_month(''2025-06-01'')')::jsonb, t.month(), 'June asked for is June by itself');
  RETURN NEXT is((t.run('omar', 'SELECT core.journal_month(''infinity'')')).code, '22023', 'a date that is no day is refused');
  m := t.must('omar', 'SELECT core.months()')::jsonb;
  RETURN NEXT is(ARRAY[m ->> 0, m ->> 1], ARRAY['2025-06-01', '2025-05-01'], 'the months, the latest first, none after the books'' day');
  RETURN NEXT is(jsonb_array_length(m)::bigint, (SELECT count(*) FROM core.period WHERE starts_on <= '2025-06-29'), 'back to the first');
  RETURN NEXT is((t.run('admin', 'SELECT core.months()')).code, '42501', 'not for the sysadmin');
END
$$;

CREATE FUNCTION test."F3-30 an entry's seal for every reader, its history for the auditor"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
  r jsonb;
BEGIN
  PERFORM t.today('2025-06-29');
  e := t.posted('2025-06-05', 80);
  SET CONSTRAINTS ALL IMMEDIATE;
  r := t.must('aya', format('SELECT core.entry_story(%s)', e))::jsonb;
  RETURN NEXT is(r #>> '{seal,hash}', (SELECT encode(s.hash, 'hex') FROM core.entry_seal s WHERE s.entry_id = e), 'its seal');
  RETURN NEXT is(ARRAY[r ->> 'maker', r ->> 'checker'], ARRAY['Aya', 'Ilyas'], 'who made and who validated it');
  RETURN NEXT is((SELECT jsonb_agg(x ->> 'action') FROM jsonb_array_elements(t.must('omar', format('SELECT core.entry_audit(%s)', e))::jsonb) x)::text ~ 'draft_submit.*entry_validate',
                 true, 'its draft''s rows, then its own');
  RETURN NEXT is((t.run('aya', format('SELECT core.entry_audit(%s)', e))).code, '42501', 'the accountant reads no audit row');
  RETURN NEXT is((t.run('ilyas', format('SELECT core.entry_audit(%s)', e))).code, '42501', 'nor the finance manager');
  RETURN NEXT is((t.run('admin', format('SELECT core.entry_story(%s)', e))).code, '42501', 'the sysadmin reads no entry');
END
$$;
