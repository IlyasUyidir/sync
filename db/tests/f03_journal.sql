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
