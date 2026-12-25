-- Month and year close (features/close.md). Two at the same moment: f08_race_*.sql.

INSERT INTO core.party (kind, name, is_professional, ice) VALUES
  ('customer', 'Souk', true, '000000000000388'), ('customer', 'Medina', true, '000000000000194'),
  ('customer', 'Zitoun', false, NULL), ('customer', 'Kasbah', false, NULL);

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

CREATE FUNCTION t.y(label text) RETURNS int
  LANGUAGE sql STABLE
  RETURN (SELECT id FROM core.fiscal_year WHERE fiscal_year.label = y.label);

CREATE FUNCTION t.year_close(label text DEFAULT '2025') RETURNS t.result
  LANGUAGE sql
  RETURN t.run('ilyas', format('SELECT close.year_close(%s)', t.y(label)));

-- Today moves to `day`, and every month of the open year that ended before it is closed.
CREATE FUNCTION t.ready(day date DEFAULT '2026-01-10') RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.today(day);
  PERFORM t.close_upto((date_trunc('month', day) - interval '1 day')::date);
END
$$;

-- The latest AN draft of the year of that label.
CREATE FUNCTION t.an(label text DEFAULT '2026') RETURNS uuid
  LANGUAGE sql STABLE
  RETURN (SELECT d.id FROM core.draft_entry d JOIN core.fiscal_year y ON y.starts_on = d.entry_date
           WHERE d.journal_code = 'AN' AND y.label = an.label ORDER BY d.created_at DESC LIMIT 1);

-- The lines of a draft as text: `1111 C 75.00 | 3421 Medina D 25.00`.
CREATE FUNCTION t.lines(d uuid) RETURNS text
  LANGUAGE sql STABLE
  RETURN (SELECT string_agg(concat_ws(' ', l.account_no, p.name, CASE WHEN l.debit > 0 THEN 'D ' || l.debit ELSE 'C ' || l.credit END), ' | ' ORDER BY l.line_no)
            FROM core.draft_line l LEFT JOIN core.party p ON p.id = l.party_id WHERE l.draft_id = d);

-- The rows of a tracker that are not ok, as text: `bank_matched /bank 12/2025: …`, read as Omar (auditor).
CREATE FUNCTION t.track(fn text, id int) RETURNS text
  LANGUAGE sql
  RETURN t.must('omar', format($q$SELECT string_agg(concat_ws(' ', code, link, message), ' | ') FROM close.%s(%s) WHERE NOT ok$q$, fn, id));

CREATE FUNCTION t.rib(first22 text) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN first22 || lpad((97 - (first22::numeric * 100) % 97)::text, 2, '0');

-- ---------------------------------------------------------------- tests

CREATE FUNCTION test."F8-1 each blocker is listed with its link, and refuses the close"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e  bigint;
  s  bigint;
  g  bigint;
  r  t.result;
BEGIN
  PERFORM t.today('2026-01-10');
  PERFORM t.must('ilyas', format('SELECT bank.account_set(%L, %L, %L, %L, %L)', '5141', 'BQ', 'BMCE', t.rib('0117800000123456789012'), true));
  PERFORM t.must('ilyas', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object(
    'account_no', '5141', 'name', 'BMCE CSV', 'delimiter', ';', 'encoding', 'windows-1252', 'date_format', 'dd/mm/yyyy',
    'decimal_sep', ',', 'header_rows', 1, 'col_date', 1, 'col_label', 2, 'col_ref', 3, 'col_debit', 4, 'col_credit', 5)));
  e := t.hand('2025-12-10', '[["5141", 900, 0], ["7111", 0, 900]]', 'BQ');
  s := (t.must('aya', format('SELECT bank.statement_import(%L, %s, %L, sha256(%L), %L, %L, %s, %s, %L)', '5141',
          (SELECT min(id) FROM bank.import_profile), 'releve.csv', 'x'::bytea, '2025-01-01', '2025-12-31', 0, 900,
          '[{"op_date": "2025-12-10", "amount": 900, "label": "VIREMENT"}]'))::json ->> 'statement_id')::bigint;
  PERFORM t.must('aya', format('SELECT bank.match(%L::bigint[], %L::bigint[], NULL)',
    ARRAY[(SELECT id FROM bank.statement_line WHERE statement_id = s)], ARRAY[(SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = '5141')]));
  PERFORM t.ready();
  g := (SELECT group_id FROM bank.match_member WHERE statement_line_id = (SELECT id FROM bank.statement_line WHERE statement_id = s));
  PERFORM t.must('aya', format('SELECT bank.unmatch(%s, %L)', g, 'Wrong bank entry'));

  RETURN NEXT is(t.track('year_track', t.y('2025')), 'bank_matched /bank 12/2025: 1 bank line(s) of BMCE (5141) up to 31/12/2025 not matched',
                 'the year tracker lists the blocker of a closed month, with its link');
  RETURN NEXT is(t.track('month_track', t.month('2025-12-01')), 'bank_matched /bank 1 bank line(s) of BMCE (5141) up to 31/12/2025 not matched',
                 'so does the month tracker');
  r := t.year_close();
  RETURN NEXT is(r.code, 'SYNC-CLO-01', 'the database refuses the close');
  RETURN NEXT ok(r.message LIKE 'Year can''t close: 12/2025: 1 bank line(s)%', 'naming the blocker: ' || r.message);
  RETURN NEXT is((SELECT status FROM core.fiscal_year WHERE id = t.y('2025')), 'open', 'the year stays open');
  PERFORM t.must('aya', format('SELECT bank.match(%L::bigint[], %L::bigint[], NULL)',
    ARRAY[(SELECT id FROM bank.statement_line WHERE statement_id = s)], ARRAY[(SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = '5141')]));
  RETURN NEXT is(t.track('year_track', t.y('2025')), NULL, 'matched again: no blocker');
  -- a year item not ticked
  UPDATE close.checklist_item SET active = true WHERE code = 'stock_counted';
  RETURN NEXT is(t.track('year_track', t.y('2025')), 'stock_counted /close Checklist: Stock counted is not ticked', 'a year item, with its link');
  r := t.year_close();
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-CLO-01 Year can''t close: Checklist: Stock counted is not ticked', 'refuses the close');
  PERFORM t.must('aya', format('SELECT close.tick_set(%L, %s, true)', 'stock_counted', t.y('2025')));
  RETURN NEXT is((t.year_close()).code, NULL, 'ticked: the year closes');
  PERFORM t.must('ilyas', $q$SELECT close.item_set('safe_counted', 'Safe counted', 'month', true)$q$);
  PERFORM t.must('ilyas', $q$SELECT close.item_set('annual_review', 'Annual review', 'year', true)$q$);
  RETURN NEXT is(t.track('month_track', t.month('2025-12-01')) || ' / ' || t.track('year_track', t.y('2025')), NULL,
                 'items added after the close don''t fail the closed month and year');
  RETURN NEXT ok(t.track('year_track', t.y('2026')) LIKE '%annual_review%', 'they apply to the open year');
END $$;

CREATE FUNCTION test."F8-2 tick, untick, tick: three rows, the latest wins"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p    int := t.month('2025-06-01');
  tick text := 'SELECT close.tick_set(%L, %s, %L, %L)';
BEGIN
  RETURN NEXT results_eq('SELECT code, scope FROM close.checklist_item ORDER BY scope, code',
    $q$VALUES ('cash_counted', 'month'), ('payroll_booked', 'month'), ('corporate_tax_booked', 'year'), ('depreciation_booked', 'year'),
              ('stock_counted', 'year')$q$, 'the five seeded items');
  UPDATE close.checklist_item SET active = true WHERE code = 'cash_counted';
  PERFORM t.must('aya', format(tick, 'cash_counted', p, true, 'Counted 500'));
  PERFORM t.must('ilyas', format(tick, 'cash_counted', p, false, NULL));
  RETURN NEXT ok(NOT close.latest('cash_counted', p), 'the untick wins over the first tick');
  PERFORM t.must('aya', format(tick, 'cash_counted', p, true, 'Recounted'));
  RETURN NEXT is((SELECT count(*) FROM close.tick WHERE item_code = 'cash_counted' AND period_id = p), 3::bigint, 'three rows');
  RETURN NEXT ok(close.latest('cash_counted', p), 'the latest is true');
  RETURN NEXT results_eq(
    format($q$SELECT user_email, category, after ->> 'state', after ->> 'note', (after ->> 'target_id')::int FROM core.audit_log
               WHERE action = 'checklist_tick' ORDER BY id$q$),
    format($q$VALUES ('aya@sync.test', 'period', 'true', 'Counted 500', %1$s), ('ilyas@sync.test', 'period', 'false', NULL, %1$s),
                     ('aya@sync.test', 'period', 'true', 'Recounted', %1$s)$q$, p),
    'one audit row each, with actor, target, state and note');
  RETURN NEXT is((t.run('omar', format(tick, 'cash_counted', p, true, NULL))).code, '42501', 'an auditor cannot tick');
  RETURN NEXT is((t.run('aya', $q$SELECT close.item_set('cash_counted', 'Cash counted', 'month', false)$q$)).code, '42501',
                 'an accountant cannot change an item');
  RETURN NEXT is((t.run('ilyas', $q$SELECT close.item_set('cash_counted', 'Cash counted and signed', 'month', true)$q$)).code, NULL,
                 'a manager can');
  RETURN NEXT is((t.run('ilyas', $q$SELECT close.item_set('cash_counted', 'Cash counted', 'year', true)$q$)).code, 'SYNC-CLO-03',
                 'a ticked item keeps its scope');
  RETURN NEXT is((SELECT category || ' ' || action || ' ' || object_id FROM core.audit_log ORDER BY id DESC LIMIT 1),
                 'refusal item_set cash_counted', 'the refusal is recorded');
  RETURN NEXT is((SELECT before ->> 'label' || ' → ' || (after ->> 'label') FROM core.audit_log WHERE action = 'checklist_item_set'),
                 'Cash counted → Cash counted and signed', 'audited before and after');
END $$;

CREATE FUNCTION test."F8-3 an open month or a missing TVA return refuses the annual close"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
  v json;
BEGIN
  PERFORM t.today('2026-01-10');
  PERFORM t.close_upto('2025-11-30');
  r := t.year_close();
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-CLO-01 Year can''t close: months still open: 12/2025', 'an open month');
  PERFORM t.close_upto('2025-12-31');
  PERFORM t.draft('2025-12-15');
  r := t.year_close();
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-CLO-01 Year can''t close: drafts still dated in the year: Rent (15/12/2025)',
                 'a draft saved in a closed month');

  -- A first year of two months, both closed before the first return.
  PERFORM t.no_year();
  PERFORM t.must('ilyas', $q$SELECT core.fiscal_year_open('2023', '2023-01-01', '2023-02-28')$q$);
  PERFORM t.today('2023-01-20');
  PERFORM t.hand('2023-01-15', '[["3111", 100, 0], ["1111", 0, 100]]');
  PERFORM t.today('2023-03-05');
  PERFORM t.close_upto('2023-02-28');
  RETURN NEXT is((t.must('aya', $q$SELECT tva.prepare('2023-01-01', '2023-01-31')$q$))::json ->> 'draft_id', NULL, 'January: a nil return');
  r := t.year_close('2023');
  RETURN NEXT is(r.code, 'SYNC-CLO-01', 'February is now due and missing');
  RETURN NEXT ok(r.message LIKE '%02/2023: TVA return for 02/2023 is not validated%', 'named: ' || r.message);
  PERFORM t.must('aya', $q$SELECT tva.prepare('2023-02-01', '2023-02-28')$q$);
  r := t.year_close('2023');
  RETURN NEXT is(r.code, NULL, 'February nil: the year closes');
  v := r.value::json;
  RETURN NEXT is((SELECT format('%s %s %s', label, starts_on, ends_on) FROM core.fiscal_year WHERE id = (v ->> 'next_year_id')::int),
                 '2023/24 2023-03-01 2024-02-29', 'the next year, ending on the last day of February');
  RETURN NEXT is(t.lines((v ->> 'an_draft_id')::uuid), '1111 C 100.00 | 3111 D 100.00', 'its opening entries');
END $$;

CREATE FUNCTION test."F8-4 opening entries equal the closing balances, the result on its own line"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-03-10', '[["5161", 70, 0], ["6111", 30, 0], ["1181", 0, 100]]');
  PERFORM t.hand('2025-03-11', '[["3421", 50, 0, "Souk"], ["3421", 25, 0, "Medina"], ["1111", 0, 75]]');
  PERFORM t.ready();
  RETURN NEXT is((t.year_close()).code, NULL, 'the year closes');
  RETURN NEXT is(t.lines(t.an()), '1111 C 75.00 | 1181 C 100.00 | 3421 Medina D 25.00 | 3421 Souk D 50.00 | 5161 D 70.00 | 1181 D 30.00',
                 'per account, per party on 3421, and the result on a line of its own');
  RETURN NEXT is((SELECT sum(debit) || '/' || sum(credit) FROM core.draft_line WHERE draft_id = t.an()), '175.00/175.00', 'totals');
  RETURN NEXT is((SELECT status FROM core.draft_entry WHERE id = t.an()), 'submitted'::core.draft_status, 'submitted');
  PERFORM t.must('ilyas', t.approve(t.an()));
  RETURN NEXT is(t.must('omar', format($q$SELECT concat_ws(' ', ok, link, message) FROM close.year_track(%s) WHERE kind = 'reminder'$q$, t.y('2026'))),
                 't /journal/new Allocate the result of 70,00 on 1181 after the shareholders'' meeting', 'a reminder while 1181 has a balance');
  PERFORM t.hand('2026-01-08', '[["1181", 70, 0], ["1161", 0, 70]]');
  RETURN NEXT is(t.must('omar', format($q$SELECT count(*) FROM close.year_track(%s) WHERE kind = 'reminder'$q$, t.y('2026'))), '0', 'gone once allocated');
  -- 2026 has no result: its opening entries carry no 1181 line.
  PERFORM t.ready('2027-01-10');
  RETURN NEXT is((t.year_close('2026')).code, NULL, 'the next year closes too');
  RETURN NEXT is(t.lines(t.an('2027')), '1111 C 75.00 | 1161 C 70.00 | 3421 Medina D 25.00 | 3421 Souk D 50.00 | 5161 D 70.00',
                 'a zero result gives no result line');
END $$;

CREATE FUNCTION test."F8-5 a refused annual close changes nothing and leaves one refusal row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before text;
  n      bigint;
  r      t.result;
BEGIN
  PERFORM t.hand('2025-05-10', '[["3421", 120, 0, "Souk"], ["7111", 0, 120]]');
  PERFORM t.ready();
  -- today is in no year: C4.8 reads no balance, so the party can be deactivated
  PERFORM t.must('aya', format('UPDATE core.party SET active = false WHERE id = %L', t.party('Souk')));
  before := (SELECT format('%s %s %s %s', (SELECT count(*) FROM core.fiscal_year), (SELECT count(*) FROM core.period),
                           (SELECT count(*) FROM core.draft_entry), (SELECT count(*) FROM core.draft_line)));
  n := (SELECT max(id) FROM core.audit_log);
  r := t.year_close();
  RETURN NEXT is(r.code, 'SYNC-CLO-01', 'refused after the opening entries were built');
  RETURN NEXT is(r.message, 'Year can''t close: opening entries: Souk is inactive; reactivate it first (SYNC-ECR-17)', 'naming why');
  RETURN NEXT is((SELECT format('%s %s %s %s', (SELECT count(*) FROM core.fiscal_year), (SELECT count(*) FROM core.period),
                                (SELECT count(*) FROM core.draft_entry), (SELECT count(*) FROM core.draft_line))),
                 before, 'years, periods, drafts and lines unchanged');
  RETURN NEXT is((SELECT status FROM core.fiscal_year WHERE label = '2025'), 'open', 'the year stays open');
  RETURN NEXT results_eq(format('SELECT category, action FROM core.audit_log WHERE id > %s ORDER BY id', n),
                         $q$VALUES ('refusal', 'year_close')$q$, 'one refusal row, no other');
  RETURN NEXT is((SELECT object_type || ' ' || object_id || ' ' || user_email FROM core.audit_log ORDER BY id DESC LIMIT 1),
                 'fiscal_year ' || t.y('2025') || ' ilyas@sync.test', 'on the year, by its actor');
END $$;

CREATE FUNCTION test."F8-6 posted opening entries equal the closing bilan accounts"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint;
BEGIN
  PERFORM t.purchased();
  PERFORM t.hand('2025-03-10', '[["5161", 70, 0], ["6111", 30, 0], ["1181", 0, 100]]');
  PERFORM t.hand('2025-04-10', '[["3421", 500, 0, "Souk"], ["7111", 0, 500]]');
  PERFORM t.hand('2025-04-20', '[["5141", 300, 0], ["3421", 0, 300, "Souk"]]', 'BQ');
  PERFORM t.ready();
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  e := t.must('ilyas', t.approve(t.an()))::bigint;
  RETURN NEXT bag_eq(
    format('SELECT account_no, party_id, debit - credit FROM core.entry_line WHERE entry_id = %s', e),
    format($q$SELECT l.account_no, CASE WHEN a.needs_party THEN l.party_id END, sum(l.debit - l.credit)
                FROM core.entry_line l JOIN core.entry x ON x.id = l.entry_id JOIN core.account a ON a.number = l.account_no
               WHERE x.fiscal_year_id = %1$s AND a.class BETWEEN 1 AND 5
               GROUP BY 1, 2 HAVING sum(l.debit - l.credit) <> 0
              UNION ALL
              SELECT '1181', NULL::uuid, sum(l.debit - l.credit)
                FROM core.entry_line l JOIN core.entry x ON x.id = l.entry_id JOIN core.account a ON a.number = l.account_no
               WHERE x.fiscal_year_id = %1$s AND a.class IN (6, 7)$q$, t.y('2025')),
    'the final balances of classes 1 to 5, and the result on 1181');
  RETURN NEXT is((SELECT sum(debit) = sum(credit) FROM core.entry_line WHERE entry_id = e), true, 'debit = credit');
END $$;

CREATE FUNCTION test."F8-7 the aged balance is the same before and after the annual close"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q      text := $q$SELECT string_agg(concat_ws(' ', party_name, not_due, d1_30, d31_60, d61_90, d91_120, over_120, unapplied, total), ' | ')
                      FROM inv.aged_balance('2026-01-01', 'suppliers')$q$;
  before text;
BEGIN
  PERFORM t.purchased();
  PERFORM t.ready();
  before := t.must('aya', q);
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  PERFORM t.must('ilyas', t.approve(t.an()));
  RETURN NEXT is(t.must('aya', q), before, 'the same at 01/01/2026 after the AN is validated');
  RETURN NEXT is(before, 'Atlas 0 0 0 0 0 120.00 0 120.00', 'the invoice counted once');
END $$;

CREATE FUNCTION test."F8-8 the first month waits for its opening entries"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  jan int;
BEGIN
  PERFORM t.posted('2025-06-10');
  PERFORM t.ready('2026-02-10');
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  jan := t.month('2026-01-15');
  RETURN NEXT is((t.run('ilyas', t.close('2026-01-15'))).code, 'SYNC-PER-01', 'refused while the AN draft is live');
  RETURN NEXT is(t.track('month_track', jan),
                 'drafts /journal/drafts 1 draft(s) still dated in this month | an_posted /journal/drafts Opening entries are not posted yet (SYNC-CLO-02)',
                 'the tracker shows the an_posted row with its code');
  -- a missing AN draft (as no path leaves it): the plugin's own refusal
  UPDATE core.draft_entry SET status = 'discarded', discarded_at = now(), discarded_by = t.uid('ilyas') WHERE id = t.an();
  RETURN NEXT is((t.run('ilyas', t.close('2026-01-15'))).message, 'Blocked by: Opening entries are not posted yet (SYNC-CLO-02)',
                 'no AN draft and none posted: SYNC-PER-05 with SYNC-CLO-02');
  UPDATE core.draft_entry SET status = 'submitted', discarded_at = NULL, discarded_by = NULL WHERE id = t.an();
  PERFORM t.must('ilyas', t.approve(t.an()));
  RETURN NEXT is(t.must('omar', format($q$SELECT string_agg(concat_ws(' ', kind, code, ok, link), ' | ') FROM close.month_track(%s)$q$, jan)),
                 'core month_ended t /close | core drafts t /journal/drafts | core earlier_months t /close | check an_posted t /journal/drafts | check bank_matched t /bank | check tva_filed t /tva',
                 'posted: every row of the open month passes, with its link');
  RETURN NEXT is(t.must('omar', format($q$SELECT string_agg(concat_ws(' ', kind, code, ok, link), ' | ') FROM close.month_track(%s)$q$, t.month('2025-12-01'))),
                 'core month_ended t /close | core drafts t /journal/drafts | core earlier_months t /close | check an_posted t /journal/drafts | check bank_matched t /bank | check tva_filed t /tva',
                 'and of a closed one');
  RETURN NEXT is((t.run('ilyas', t.close('2026-01-15'))).code, NULL, 'the month closes');
END $$;

CREATE FUNCTION test."F8-9 a loss puts the 1181 line on the debit side"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.posted('2025-06-10', 50);
  PERFORM t.ready();
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  RETURN NEXT is(t.lines(t.an()), '5141 C 50.00 | 1181 D 50.00', 'D 1181');
END $$;

CREATE FUNCTION test."F8-10 a party is carried per account, and left out where it nets to 0"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.hand('2025-04-01', '[["3421", 120, 0, "Souk"], ["4421", 0, 120, "Souk"]]');
  PERFORM t.hand('2025-04-02', '[["3421", 70, 0, "Medina"], ["3421", 0, 70, "Zitoun"]]');
  PERFORM t.hand('2025-04-03', '[["3421", 40, 0, "Kasbah"], ["7111", 0, 40]]');
  PERFORM t.hand('2025-04-04', '[["5141", 40, 0], ["3421", 0, 40, "Kasbah"]]', 'BQ');
  PERFORM t.ready();
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  RETURN NEXT is(t.lines(t.an()),
                 '3421 Medina D 70.00 | 3421 Souk D 120.00 | 3421 Zitoun C 70.00 | 4421 Souk C 120.00 | 5141 D 40.00 | 1181 C 40.00',
                 'Souk on both accounts, Medina and Zitoun both, Kasbah not at all');
END $$;

CREATE FUNCTION test."F8-12 a rejected AN draft is rebuilt, once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  old   uuid;
  lines text;
  rb    text := format('SELECT close.an_rebuild(%s)', t.y('2025'));
BEGIN
  PERFORM t.hand('2025-05-10', '[["3421", 120, 0, "Souk"], ["7111", 0, 120]]');
  PERFORM t.ready();
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  old := t.an();
  lines := t.lines(old);
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Verify carry forward'')', old, (SELECT version FROM core.draft_entry WHERE id = old)));
  -- a rebuild that fails leaves the draft rejected
  PERFORM t.must('aya', format('UPDATE core.party SET active = false WHERE id = %L', t.party('Souk')));
  RETURN NEXT is((t.run('ilyas', rb)).code, 'SYNC-ECR-17', 'a failed rebuild is refused');
  RETURN NEXT is((SELECT status FROM core.draft_entry WHERE id = old), 'rejected'::core.draft_status, 'and leaves the draft rejected');
  PERFORM t.must('aya', format('UPDATE core.party SET active = true WHERE id = %L', t.party('Souk')));
  RETURN NEXT is((t.run('ilyas', rb)).code, NULL, 'rebuilt');
  RETURN NEXT is((SELECT string_agg(status::text || ' ' || created_by::text, ', ' ORDER BY created_at) FROM core.draft_entry WHERE journal_code = 'AN'),
                 'discarded ' || (SELECT id FROM core.app_user WHERE role = 'system') || ', submitted ' || (SELECT id FROM core.app_user WHERE role = 'system'),
                 'the original kept as discarded, one submitted replacement by system');
  RETURN NEXT is(t.lines(t.an()), lines, 'with the same lines');
  RETURN NEXT is((t.run('ilyas', rb)).code, 'SYNC-ECR-10', 'no second rebuild while it is submitted');
  PERFORM t.must('ilyas', t.approve(t.an()));
  RETURN NEXT is((t.run('ilyas', rb)).code, 'SYNC-ECR-10', 'nor once it is posted');
  RETURN NEXT is((t.run('ilyas', format('SELECT close.an_rebuild(%s)', t.y('2026')))).code, 'SYNC-ECR-10', 'nor for a year with no annual close');
  RETURN NEXT is((t.run('ilyas', 'SELECT close.an_rebuild(99999)')).code, 'P0002', 'a year that doesn''t exist: not found');
END $$;

CREATE FUNCTION test."F8-13 a year ending 14/03 rolls into thirteen periods"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d    uuid;
  last int;
  v    json;
BEGIN
  PERFORM t.no_year();
  PERFORM t.must('ilyas', $q$SELECT core.fiscal_year_open('2024/25', '2024-03-15', '2025-03-14')$q$);
  PERFORM t.today('2024-06-30');
  PERFORM t.hand('2024-06-10', '[["3111", 800, 0], ["1111", 0, 800]]');
  PERFORM t.today('2025-03-20');
  d := t.draft('2025-03-15', 'aya', 50, 'Stock', '3111');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', d))).code, 'SYNC-ECR-07', 'dated in the next year: waits for it');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', t.draft('2025-03-25', 'aya', 50, 'Stock', '3111')))).code, 'SYNC-ECR-08',
                 'a date after today: in the future first');
  PERFORM t.close_upto('2025-03-14');
  last := t.month('2025-03-14');
  v := t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2024/25')))::json;
  RETURN NEXT is((SELECT format('%s %s %s %s', label, starts_on, ends_on, (SELECT count(*) FROM core.period p WHERE p.fiscal_year_id = y.id))
                    FROM core.fiscal_year y WHERE id = (v ->> 'next_year_id')::int),
                 '2025/26 2025-03-15 2026-03-14 13', 'the next year and its thirteen periods');
  RETURN NEXT is((SELECT entry_date FROM core.draft_entry WHERE id = (v ->> 'an_draft_id')::uuid), '2025-03-15'::date, 'its AN on its first day');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', d))).code, NULL, 'the same draft now submits');
  RETURN NEXT is((t.run('ilyas', format('SELECT core.period_reopen(%s, %L)', last, 'Correct payroll'))).code, 'SYNC-PER-03',
                 'the closed year''s last month cannot reopen');
END $$;

CREATE FUNCTION test."F8-14 a year with nothing to carry closes without an AN draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  v json;
BEGIN
  UPDATE core.fiscal_year SET label = '2026' WHERE label = '2025';
  PERFORM t.reversed(t.posted('2025-06-10'));
  PERFORM t.ready();
  v := t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2026')))::json;
  RETURN NEXT is((SELECT label FROM core.fiscal_year WHERE id = (v ->> 'next_year_id')::int), '2026-2', 'a taken label gets a suffix');
  RETURN NEXT is(v ->> 'an_draft_id', NULL, 'no AN draft');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry WHERE journal_code = 'AN'), 0::bigint, 'none at all');
  RETURN NEXT is((SELECT an_lines FROM close.rollover WHERE closed_year_id = t.y('2026')), 0, 'recorded as empty');
  PERFORM t.ready('2026-02-05');
  RETURN NEXT is((SELECT status FROM core.period WHERE id = t.month('2026-01-15')), 'closed', 'the first month then closes');
END $$;

CREATE FUNCTION test."F8-15 a parent's balance goes to its sub-account; a class 8 balance or an inactive party refuses"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result;
BEGIN
  PERFORM t.hand('2025-03-10', '[["3111", 800, 0], ["1111", 0, 800]]');
  PERFORM t.hand('2025-03-10', '[["5161", 40, 0], ["1181", 0, 40]]');
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('31111', 'Marchandises A'), ('31112', 'Marchandises B'),
                                                                               ('31113', 'Marchandises C'), ('11811', 'Résultats en instance')$q$);
  PERFORM t.must('aya', $q$UPDATE core.account SET active = false WHERE number = '31111'$q$);
  -- a class 8 account, added as the migrations would (the app adds only sub-accounts)
  INSERT INTO core.account (number, label) VALUES ('8811', 'Résultat test');
  PERFORM t.hand('2025-03-11', '[["8811", 10, 0], ["7111", 0, 10]]');
  PERFORM t.hand('2025-03-12', '[["3421", 60, 0, "Souk"], ["7111", 0, 60]]');
  PERFORM t.ready();
  r := t.year_close();
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-CLO-01 Year can''t close: Bilan doesn''t balance: account 8811 has a balance of 10,00',
                 'a class 8 balance refuses');
  PERFORM t.must('ilyas', format('SELECT core.period_reopen(%s, %L)', t.month('2025-12-01'), 'Clear account 8811'));
  PERFORM t.hand('2025-12-31', '[["7111", 10, 0], ["8811", 0, 10]]');
  PERFORM t.must('ilyas', t.close('2025-12-01'));
  PERFORM t.must('aya', format('UPDATE core.party SET active = false WHERE id = %L', t.party('Souk')));
  RETURN NEXT is((t.year_close()).code, 'SYNC-CLO-01', 'a carried party made inactive refuses');
  PERFORM t.must('aya', format('UPDATE core.party SET active = true WHERE id = %L', t.party('Souk')));
  PERFORM t.must('aya', $q$UPDATE core.account SET active = false WHERE number IN ('31112', '31113')$q$);
  r := t.year_close();
  RETURN NEXT is(r.code || ' ' || r.message,
                 'SYNC-CLO-01 Year can''t close: opening entries: Account 3111 can''t take entries (inactive or has sub-accounts) (SYNC-ECR-03)',
                 'no postable sub-account left: refused');
  PERFORM t.must('aya', $q$UPDATE core.account SET active = true WHERE number IN ('31112', '31113')$q$);
  RETURN NEXT is((t.year_close()).code, NULL, 'then the year closes');
  RETURN NEXT is(t.lines(t.an()), '1111 C 800.00 | 11811 C 40.00 | 31112 D 800.00 | 3421 Souk D 60.00 | 5161 D 40.00 | 11811 C 60.00',
                 '3111 onto 31112, its lowest postable sub-account; 1181 and the result onto 11811, apart');
END $$;

CREATE FUNCTION test."F8-22 groups carried onto one account add up; an empty rebuild is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  old uuid;
BEGIN
  PERFORM t.hand('2025-03-10', '[["3111", 800, 0], ["1111", 0, 800]]');
  PERFORM t.must('aya', $q$INSERT INTO core.account (number, label) VALUES ('31111', 'Marchandises A'), ('31112', 'Marchandises B')$q$);
  PERFORM t.hand('2025-03-11', '[["1111", 800, 0], ["31112", 0, 800]]');
  PERFORM t.ready();
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  old := t.an();
  RETURN NEXT is(t.lines(old), '31111 D 800.00 | 31112 C 800.00', '3111 carried onto 31111');
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Verify carry forward'')', old, (SELECT version FROM core.draft_entry WHERE id = old)));
  PERFORM t.must('aya', $q$UPDATE core.account SET active = false WHERE number = '31111'$q$);
  RETURN NEXT is((t.run('ilyas', format('SELECT close.an_rebuild(%s)', t.y('2025')))).code, 'SYNC-ECR-02',
                 'onto 31112 it adds up to 0: the rebuild is refused');
  RETURN NEXT is((SELECT status FROM core.draft_entry WHERE id = old), 'rejected'::core.draft_status, 'the draft stays rejected');
  PERFORM t.must('aya', $q$UPDATE core.account SET active = true WHERE number = '31111'$q$);
  RETURN NEXT is((t.run('ilyas', format('SELECT close.an_rebuild(%s)', t.y('2025')))).code, NULL, 'reactivated: rebuilt');
END $$;

-- ---------------------------------------------------------------- the screen

CREATE FUNCTION t.screen(period int DEFAULT NULL, year int DEFAULT NULL, who text DEFAULT 'omar') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, format('SELECT close.screen(%L, %L)', period, year))::jsonb;

-- One check of the screen: `ok a b note`.
CREATE FUNCTION t.said(s jsonb, code text) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN (SELECT concat_ws(' ', x ->> 'ok', x ->> 'a', x ->> 'b', x ->> 'note') FROM jsonb_array_elements(s -> 'checks') x WHERE x ->> 'code' = said.code);

CREATE FUNCTION test."F8-23 a month on the screen, with what each check compares"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  d uuid;
  r uuid;
  k bigint;
BEGIN
  PERFORM t.ready('2025-05-10');
  PERFORM t.today('2025-06-29');
  PERFORM t.must('ilyas', format('SELECT close.item_set(%L, %L, %L, true)', x.code, x.label, x.scope)) FROM close.checklist_item x;
  s := t.screen();
  RETURN NEXT is(s ->> 'period_id' || ' ' || (s ->> 'next'), t.month('2025-05-10') || ' 2025-06-01', 'the oldest open month');
  -- the bank: a statement from May on, 30,00 ahead of the books, and a cheque on its way
  PERFORM t.must('ilyas', format('SELECT bank.account_set(''5141'', ''BQ'', ''BMCE'', %L)', t.rib('0117800000123456789012')));
  k := t.must('ilyas', $q$SELECT bank.profile_set(NULL, '{"account_no": "5141", "name": "x", "delimiter": ";", "encoding": "utf-8", "date_format": "dd/mm/yyyy", "decimal_sep": ",", "header_rows": 1, "col_date": 1, "col_label": 2, "col_amount": 3}')$q$)::bigint;
  PERFORM t.hand('2025-05-20', '[["6131", 20, 0], ["5141", 0, 20]]', 'BQ');
  PERFORM t.must('aya', format($q$SELECT bank.statement_import('5141', %s, 'm.csv', sha256('x'), '2025-05-01', '2025-05-31', 0, 30, '[{"op_date": "2025-05-12", "label": "VIR", "amount": 30}]')$q$, k));
  PERFORM t.hand('2025-05-10', '[["3421", 100, 0, "Souk"], ["7111", 0, 100]]');
  d := t.must('aya', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-05-15', 'x', 'X') RETURNING id$q$);
  PERFORM t.must('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%L, 1, '6131', 50, 0), (%L, 2, '5141', 0, 50)$q$, d, d));
  s := t.screen();
  RETURN NEXT is(t.said(s, 'drafts') || ' | ' || t.said(s, 'bank_matched'), 'false 170.00 120.00 | false 30.00 0.00', 'written and stamped; the statement and the books with the cheque on its way');
  RETURN NEXT is((SELECT string_agg(x ->> 'code', ' ' ORDER BY o) FROM jsonb_array_elements(s -> 'checks') WITH ORDINALITY y(x, o)), 'drafts bank_matched tva_filed cash_counted payroll_booked', 'what May passes like every month is left out');
  RETURN NEXT is((SELECT string_agg(x ->> 'code', ' ' ORDER BY o) FROM jsonb_array_elements(t.screen(t.month('2025-06-10')) -> 'checks') WITH ORDINALITY y(x, o)),
    'drafts month_ended earlier_months bank_matched tva_filed cash_counted payroll_booked', 'June has not ended, and May comes first');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', d));
  RETURN NEXT is(t.said(t.screen(), 'drafts'), 'true 120.00 120.00', 'the draft gone: the same on both sides');
  RETURN NEXT is((t.run('omar', 'SELECT close.screen(99999)')).code || ' ' || (t.run('omar', 'SELECT close.screen(NULL, 99999)')).code || ' ' || (t.run('admin', 'SELECT close.screen()')).code, 'P0002 P0002 42501', 'no such period or year; the administrator has none');
END $$;

CREATE FUNCTION test."F8-24 who ticked an item last; a year and its opening entries"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  s jsonb;
  m int := t.month('2025-05-10');
BEGIN
  PERFORM t.hand('2025-05-10', '[["3421", 120, 0, "Souk"], ["7111", 0, 120]]');
  PERFORM t.ready('2025-05-20');
  PERFORM t.today('2025-06-29');
  PERFORM t.must('ilyas', format('SELECT close.item_set(%L, %L, %L, true)', x.code, x.label, x.scope)) FROM close.checklist_item x;
  PERFORM t.must('aya', format('SELECT close.tick_set(''cash_counted'', %s, true)', m));
  PERFORM t.must('ilyas', format('SELECT close.tick_set(''cash_counted'', %s, false)', m));
  s := t.screen(m);
  RETURN NEXT is((SELECT concat_ws(' ', x ->> 'ok', x #>> '{tick,state}', x #>> '{tick,by}') FROM jsonb_array_elements(s -> 'checks') x WHERE x ->> 'code' = 'cash_counted'), 'false false Ilyas', 'unticked by Ilyas');
  PERFORM t.must('aya', format('SELECT close.tick_set(''cash_counted'', %s, true)', m));
  s := t.screen(m);
  RETURN NEXT is((SELECT concat_ws(' ', x ->> 'ok', x #>> '{tick,by}') FROM jsonb_array_elements(s -> 'checks') x WHERE x ->> 'code' = 'cash_counted'), 'true Aya', 'ticked by Aya');
  s := t.screen(NULL, t.y('2025'));
  RETURN NEXT is(coalesce(s ->> 'period_id', 'none') || ' ' || (SELECT count(*) FROM jsonb_array_elements(s -> 'checks') x WHERE x ->> 'kind' = 'item'), 'none 3', 'the year, its three items');
  RETURN NEXT is(s ->> 'opening', NULL, 'no opening entries yet');
  PERFORM t.must('ilyas', format('SELECT close.item_set(%L, %L, %L, false)', x.code, x.label, x.scope)) FROM close.checklist_item x;
  PERFORM t.ready();
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  s := t.screen(NULL, t.y('2025'));
  RETURN NEXT is(concat_ws(' ', s #>> '{year,status}', s #>> '{opening,year}', s #>> '{opening,status}', s #>> '{opening,date}'), 'closed 2026 submitted 2026-01-01', 'closed, its opening entries wait');
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Look again'')', t.an(), (SELECT version FROM core.draft_entry WHERE id = t.an())));
  s := t.screen(NULL, t.y('2025'));
  RETURN NEXT is((s #>> '{opening,status}') || ' ' || (s #>> '{opening,reason}'), 'rejected Look again', 'sent back, with the reason');
  RETURN NEXT is(t.screen() ->> 'period_id', t.month('2026-01-10')::text, 'and January is the oldest open month');
END $$;

CREATE FUNCTION test."F8-27 the opening entries once posted are the entry they became"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  s jsonb;
BEGIN
  PERFORM t.hand('2025-05-10', '[["3421", 120, 0, "Souk"], ["7111", 0, 120]]');
  PERFORM t.ready();
  PERFORM t.must('ilyas', format('SELECT close.year_close(%s)', t.y('2025')));
  d := t.an();
  s := t.must('aya', format('SELECT close.screen(%s)', t.month('2025-12-01')))::jsonb -> 'opening';
  RETURN NEXT is(concat_ws(' ', s ->> 'draft_id' = d::text, s ->> 'status', coalesce(s ->> 'entry_id', 'none')), 't submitted none', 'they wait: the draft');
  PERFORM t.must('ilyas', format('SELECT core.draft_approve(%L, %s)', d, (SELECT version FROM core.draft_entry WHERE id = d)));
  s := t.must('aya', format('SELECT close.screen(%s)', t.month('2025-12-01')))::jsonb -> 'opening';
  RETURN NEXT is(concat_ws(' ', s ->> 'status', s ->> 'entry_id'), 'posted ' || (SELECT id FROM core.entry WHERE draft_id = d), 'posted: the entry');
END $$;

CREATE FUNCTION test."F8-32 the checklist over the months: what held, what was ticked, what waits"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  c jsonb;
  m constant text := '{months,%s,checks,%s}';
BEGIN
  PERFORM t.today('2025-01-20');
  PERFORM t.must('ilyas', $q$SELECT close.item_set('safe_counted', 'Safe counted', 'month', true)$q$);
  c := t.must('ilyas', 'SELECT close.checklist()')::jsonb;
  RETURN NEXT is(concat_ws(' ', c #>> '{year,label}', jsonb_array_length(c -> 'months'), c #>> '{months,0,over}', c #> '{months,0,checks}'), '2025 12 false null', 'a month not over yet has nothing');
  PERFORM t.today('2025-02-10');
  c := t.must('ilyas', 'SELECT close.checklist()')::jsonb;
  RETURN NEXT is(concat_ws(' ', c #>> '{months,0,over}', c #>> format(m, 0, 'drafts')::text[], c #>> format(m, 0, 'safe_counted')::text[]), 'true true false', 'over: each check, and the ticks it waits for');
  RETURN NEXT ok(NOT (c #> '{months,0,checks}') ?| ARRAY['month_ended', 'earlier_months'], 'what the drawing says by itself is left out');
  PERFORM t.must('aya', format('SELECT close.tick_set(%L, %s, true)', x.code, t.month('2025-01-01'))) FROM close.checklist_item x WHERE x.scope = 'month' AND x.active;
  PERFORM t.must('ilyas', format('SELECT core.period_close(%s)', t.month('2025-01-01')));
  PERFORM t.must('ilyas', $q$SELECT close.item_set('rent_paid', 'Rent paid', 'month', true)$q$);
  c := t.must('ilyas', 'SELECT close.checklist()')::jsonb;
  RETURN NEXT is(concat_ws(' ', c #>> '{months,0,status}', c #>> format(m, 0, 'safe_counted')::text[], coalesce(c #>> format(m, 0, 'rent_paid')::text[], 'not asked')), 'closed true not asked', 'closed: the ticks it was given, and no item added since');
  RETURN NEXT is(c -> 'given', '[]'::jsonb, 'nothing ticked for the year');
  PERFORM t.must('ilyas', $q$SELECT close.item_set('annual_review', 'Annual review', 'year', true)$q$);
  PERFORM t.must('aya', format('SELECT close.tick_set(%L, %s, true)', 'annual_review', t.y('2025')));
  RETURN NEXT is(t.must('ilyas', 'SELECT close.checklist()')::jsonb -> 'given', '["annual_review"]'::jsonb, 'then its tick');
  RETURN NEXT is(concat_ws(' ', (t.run('aya', 'SELECT close.checklist()')).code, (t.run('omar', 'SELECT close.checklist()')).code), '42501 42501', 'the Finance manager''s alone');
END $$;

CREATE FUNCTION test."F8-33 a company with no year yet has an empty checklist"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.no_year();
  RETURN NEXT is(t.must('ilyas', 'SELECT close.checklist()')::jsonb, '{"year": null, "months": [], "given": []}'::jsonb, 'nothing to draw');
END $$;

CREATE FUNCTION test."F8-34 what a closed year ends on is what the next one starts on"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  o jsonb;
  s constant text := $q$SELECT string_agg(concat_ws(' ', x ->> 'code', x ->> 'amount'), ', ') FROM jsonb_array_elements($1) x$q$;
  a text;
  b text;
BEGIN
  RETURN NEXT is(t.must('omar', format('SELECT close.opening(%s)', t.y('2025'))), NULL, 'nothing before the year closes');
  d := t.an();
  o := t.must('omar', format('SELECT close.opening(%s)', t.y('2025')))::jsonb;
  EXECUTE s INTO a USING o #> '{closed,have}';
  EXECUTE s INTO b USING o #> '{opens,have}';
  RETURN NEXT is(b, a, 'the same on the debit side');
  EXECUTE s INTO a USING o #> '{closed,owe}';
  EXECUTE s INTO b USING o #> '{opens,owe}';
  RETURN NEXT is(b, a, 'and on the credit side');
  RETURN NEXT is(o #>> '{opens,total}', (SELECT round(sum(l.debit), 2)::text FROM core.draft_line l WHERE l.draft_id = d), 'its total is the draft''s');
  RETURN NEXT is(o #>> '{closed,total}', o #>> '{opens,total}', 'on both sides');
  RETURN NEXT is((o ->> 'version')::int, (SELECT version FROM core.draft_entry WHERE id = d), 'with the version its stamp is given on');
  RETURN NEXT is((SELECT string_agg(close.block_of(x), ' ') FROM unnest(ARRAY['2834', '34552', '4456', '1191', '1181', '51411']) x), '28 345 4455 1191 result 5141', 'the accounts drawn as one');
  RETURN NEXT is((t.run('admin', format('SELECT close.opening(%s)', t.y('2025')))).code, '42501', 'the administrator reads none');
END $$;
