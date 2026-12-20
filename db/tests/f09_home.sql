-- Home (features/home.md).

INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('customer', 'Souk', true, '000000000000388');

-- ---------------------------------------------------------------- helpers of this file

CREATE FUNCTION t.today(d date) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.company SET demo_today = d;
END;

-- An entry written by hand, posted: lines [[account, debit, credit, party name, tax code]].
CREATE FUNCTION t.hand(on_date date, lines jsonb, journal text DEFAULT 'OD') RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''By hand'', ''H-1'') RETURNING id', journal, on_date));
BEGIN
  PERFORM t.must('aya', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, party_id, tax_code) SELECT %L, n, l ->> 0, (l ->> 1)::numeric, (l ->> 2)::numeric, (l ->> 3)::uuid, l ->> 4 FROM jsonb_array_elements(%L) WITH ORDINALITY x(l, n)',
    d, (SELECT jsonb_agg(CASE WHEN l ->> 3 IS NULL THEN l ELSE jsonb_set(l, '{3}', to_jsonb(t.party(l ->> 3))) END ORDER BY n)
          FROM jsonb_array_elements(lines) WITH ORDINALITY x(l, n))));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d))::bigint;
END
$$;

-- A party whose items fall due `days` after their entry date.
CREATE FUNCTION t.terms(kind text, days int) RETURNS text
  LANGUAGE plpgsql
AS $$
DECLARE
  n text := upper(left(kind, 1)) || days;
BEGIN
  INSERT INTO core.party (kind, name, is_professional, payment_terms_days)
  SELECT kind, n, false, days WHERE NOT EXISTS (SELECT 1 FROM core.party p WHERE p.name = n);
  RETURN n;
END
$$;

-- An open sale (on 3421) or purchase (on 4411) of `amount`, dated `on_date`, falling due on `due`.
CREATE FUNCTION t.open_sale(amount numeric, on_date date, due date) RETURNS bigint
  LANGUAGE sql
  RETURN t.hand(on_date, jsonb_build_array(jsonb_build_array('3421', amount, 0, t.terms('customer', due - on_date)),
                                           jsonb_build_array('7111', 0, amount)));

CREATE FUNCTION t.open_purchase(amount numeric, on_date date, due date) RETURNS bigint
  LANGUAGE sql
  RETURN t.hand(on_date, jsonb_build_array(jsonb_build_array('6131', amount, 0),
                                           jsonb_build_array('4411', 0, amount, t.terms('supplier', due - on_date))));

-- May's return validated with 300,00 of TVA due (deadline 30/06), from a cash sale in May; the bank ends at `cash`.
CREATE FUNCTION t.may_return(cash numeric DEFAULT 0) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  r uuid;
BEGIN
  PERFORM t.hand('2025-05-15', '[["5141", 1800, 0], ["7111", 0, 1500, null, "T20"], ["4455", 0, 300, null, "T20"]]', 'BQ');
  PERFORM t.hand('2025-05-16', jsonb_build_array(jsonb_build_array('6131', 1800 - cash, 0), jsonb_build_array('5141', 0, 1800 - cash)));
  r := (t.must('aya', $q$SELECT tva.prepare('2025-05-01', '2025-05-31')$q$)::json ->> 'return_id')::uuid;
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', (SELECT draft_id FROM tva.return WHERE id = r)));
  PERFORM t.must('ilyas', t.approve((SELECT draft_id FROM tva.return WHERE id = r)));
  RETURN r;
END
$$;

-- Names a draft, so a list can be read (the label is not what the to-do sorts by).
CREATE FUNCTION t.label(d uuid, name text) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.draft_entry SET label = name WHERE id = d;
END;

CREATE FUNCTION t.kpis(who text DEFAULT 'aya') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, 'SELECT home.kpis()')::jsonb;

-- The projection as text, amounts exact: `inflow/outflow/overdue in/overdue out/ending/negative | …`.
CREATE FUNCTION t.projection() RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', $q$SELECT string_agg(concat_ws('/', inflow, outflow, overdue_inflow, overdue_outflow, ending_cash,
                                                        CASE negative WHEN true THEN 'yes' WHEN false THEN 'no' ELSE 'null' END), ' | ' ORDER BY week)
                              FROM home.cash_projection()$q$);

-- Cash, receivables and payables of home.kpis(), the projection's opening cash, and the aged-balance totals at today:
-- `cash/receivables/payables opening aged customers/aged suppliers`.
CREATE FUNCTION t.balances() RETURNS text
  LANGUAGE sql
  RETURN (SELECT concat_ws('/', k ->> 'cash', k ->> 'receivables', k ->> 'payables')
                 || ' ' || t.must('aya', 'SELECT ending_cash - inflow + outflow FROM home.cash_projection() WHERE week = 1')
                 || ' ' || t.must('aya', 'SELECT sum(total) FROM inv.aged_balance(core.today(), ''customers'', NULL)')
                 || '/' || t.must('aya', 'SELECT sum(total) FROM inv.aged_balance(core.today(), ''suppliers'', NULL)')
            FROM t.kpis() k);

-- An invoice posted as Aya and Ilyas (20 % TVA): `price` excluding tax, dated 10/06, falling due on `due`.
CREATE FUNCTION t.invoice(kind text, price numeric, due date, post boolean DEFAULT true) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', kind, 'party_id', t.party(CASE kind WHEN 'sale' THEN 'Souk' ELSE 'Atlas' END),
    'invoice_date', '2025-06-10', 'due_date', due,
    'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', price, 'tva_code', 'T20',
                                                  'account_no', CASE kind WHEN 'sale' THEN '7111' ELSE '6111' END)))
    || CASE kind WHEN 'purchase' THEN jsonb_build_object('supplier_number', 'A-' || price) ELSE '{}' END))::uuid;
  d uuid := (SELECT draft_id FROM inv.invoice WHERE id = i);
BEGIN
  IF post THEN
    PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
    PERFORM t.must('ilyas', t.approve(d));
  END IF;
  RETURN i;
END
$$;

-- A payment of `amount` against one invoice of `party`, on 20/06, posted.
CREATE FUNCTION t.paid(party text, i uuid, amount numeric) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('aya', format('SELECT inv.payment_draft(%L, %L, %L, %L, NULL, NULL, %L, NULL, NULL)', t.party(party),
                     jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', amount)), 'transfer', 'VIR-' || amount, '2025-06-20'))::uuid;
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', t.approve(d));
END
$$;

-- A figure of core.trial_balance over a range, read as Aya: `kind` revenue (credit − debit of 71), closing of 51.
CREATE FUNCTION t.tb(date_from date, date_to date, what text) RETURNS numeric
  LANGUAGE sql
  RETURN t.must('aya', format($q$SELECT coalesce(sum(%s), 0) FROM core.trial_balance(%L, %L) WHERE account_no IS NOT NULL$q$,
    CASE what WHEN 'revenue' THEN 'credit - debit) FILTER (WHERE account_no LIKE ''71%'''
              WHEN 'expenses' THEN 'debit - credit) FILTER (WHERE account_no LIKE ''6%'''
              WHEN 'result' THEN 'credit - debit) FILTER (WHERE account_no LIKE ''7%'') - sum(debit - credit) FILTER (WHERE account_no LIKE ''6%'''
              WHEN 'cash' THEN 'closing) FILTER (WHERE account_no LIKE ''51%''' END, date_from, date_to))::numeric;

-- The last audit row of an action moves `ago` into the past (the audit chain is not checked here).
CREATE FUNCTION t.backdate(action text, ago interval) RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  SET LOCAL session_replication_role = replica;
  UPDATE core.audit_log l SET at = now() - ago
   WHERE l.id = (SELECT max(x.id) FROM core.audit_log x WHERE x.action = backdate.action OR (backdate.action = 'refusal' AND x.category = 'refusal'));
  SET LOCAL session_replication_role = origin;
END
$$;

CREATE FUNCTION t.admin() RETURNS jsonb
  LANGUAGE sql
  RETURN t.must('admin', 'SELECT home.admin_summary()')::jsonb;

CREATE FUNCTION t.auditor() RETURNS jsonb
  LANGUAGE sql
  RETURN t.must('omar', 'SELECT home.auditor_summary()')::jsonb;

-- The to-do of a user as text, in its order: `rejected R1 | draft D2 | …` (drafts by label, periods by month).
CREATE FUNCTION t.todo(who text, lists text DEFAULT '%') RETURNS text
  LANGUAGE sql
  RETURN coalesce(t.must(who, format($q$SELECT string_agg(list || ' ' || coalesce(label, to_char(starts_on, 'MM')), ' | ') FROM home.todo() WHERE list LIKE %L$q$, lists)), '');

-- ---------------------------------------------------------------- tests

CREATE FUNCTION test."F9-1 key figures are the trial balance's"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k jsonb;
BEGIN
  PERFORM t.today('2025-06-15');
  PERFORM t.hand('2025-05-10', '[["3421", 900, 0, "Souk"], ["7111", 0, 900]]');
  PERFORM t.hand('2025-05-12', '[["6131", 600, 0], ["5141", 0, 600]]');
  PERFORM t.hand('2025-05-20', '[["7111", 100, 0], ["5141", 0, 100]]');
  PERFORM t.hand('2025-06-05', '[["5141", 100, 0], ["7111", 0, 100]]');
  PERFORM t.hand('2025-06-08', '[["5141", 200, 0], ["7381", 0, 200]]');
  PERFORM t.hand('2025-06-10', '[["5141", 300, 0], ["4421", 0, 300, "Souk"]]');
  PERFORM t.hand('2025-06-11', '[["2340", 500, 0], ["4411", 0, 500, "Atlas"]]');
  PERFORM t.hand('2025-06-12', '[["2340", 200, 0], ["4481", 0, 200, "Atlas"]]');
  k := t.kpis();
  RETURN NEXT is(k -> 'month', '{"from": "2025-06-01", "to": "2025-06-15", "revenue": 100, "expenses": 0, "result": 300}'::jsonb, 'month to date');
  RETURN NEXT is(k -> 'year', '{"from": "2025-01-01", "to": "2025-06-15", "revenue": 900, "expenses": 600, "result": 500}'::jsonb, 'year to date');
  RETURN NEXT is(ARRAY[(k #>> '{month,revenue}')::numeric, (k #>> '{month,expenses}')::numeric, (k #>> '{month,result}')::numeric],
                 ARRAY[t.tb('2025-06-01', '2025-06-15', 'revenue'), t.tb('2025-06-01', '2025-06-15', 'expenses'), t.tb('2025-06-01', '2025-06-15', 'result')],
                 'the month equals the trial balance');
  RETURN NEXT is(ARRAY[(k #>> '{year,revenue}')::numeric, (k #>> '{year,expenses}')::numeric, (k #>> '{year,result}')::numeric],
                 ARRAY[t.tb('2025-01-01', '2025-06-15', 'revenue'), t.tb('2025-01-01', '2025-06-15', 'expenses'), t.tb('2025-01-01', '2025-06-15', 'result')],
                 'the year equals the trial balance');
  RETURN NEXT is((k ->> 'cash')::numeric, -100.00, 'cash: an overdraft is negative');
  RETURN NEXT is((k ->> 'cash')::numeric, t.tb('2025-01-01', '2025-06-15', 'cash'), 'cash is the class 51 closing');
  RETURN NEXT is((k ->> 'receivables')::numeric, 600.00, 'receivables: 900,00 less the advance');
  RETURN NEXT is((k ->> 'receivables')::numeric,
                 t.must('aya', $q$SELECT sum(total) FROM inv.aged_balance('2025-06-15', 'customers', NULL)$q$)::numeric, 'the customers'' aged balance');
  RETURN NEXT is((k ->> 'payables')::numeric, 700.00, 'payables: 4411 and 4481');
  RETURN NEXT is((k ->> 'payables')::numeric,
                 t.must('aya', $q$SELECT sum(total) FROM inv.aged_balance('2025-06-15', 'suppliers', NULL)$q$)::numeric, 'the suppliers'' aged balance');
  RETURN NEXT is(k -> 'previous_month', '{"from": "2025-05-01", "to": "2025-05-15", "revenue": 900, "expenses": 600, "result": 300}'::jsonb,
                 'the same days of May, each the total of its own range');
END $$;

CREATE FUNCTION test."F9-2 the projection goes by week from today"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.may_return(100);
  PERFORM t.today('2025-06-24');
  PERFORM t.open_sale(400, '2025-06-23', '2025-06-23');
  PERFORM t.open_sale(50, '2025-06-24', '2025-06-24');
  PERFORM t.open_sale(100, '2025-06-24', '2025-07-01');
  PERFORM t.open_sale(50, '2025-06-24', '2025-07-08');
  PERFORM t.open_sale(100, '2025-06-24', '2025-07-21');
  PERFORM t.open_sale(900, '2025-06-24', '2025-07-22');
  PERFORM t.open_purchase(250, '2025-06-23', '2025-06-23');
  PERFORM t.open_purchase(180, '2025-06-24', '2025-07-07');
  PERFORM t.open_purchase(20, '2025-06-24', '2025-07-15');
  RETURN NEXT is((t.kpis() ->> 'cash')::numeric, 100.00, 'the cash it starts from');
  RETURN NEXT is(t.projection(), '450.00/550.00/400.00/250.00/0.00/no | 100.00/180.00/0.00/0.00/-80.00/yes | 50.00/0.00/0.00/0.00/-30.00/yes | 100.00/20.00/0.00/0.00/50.00/no',
                 'four weeks');
  RETURN NEXT is(t.must('aya', $q$SELECT string_agg(first_day || ' ' || last_day, ', ' ORDER BY week) FROM home.cash_projection()$q$),
                 '2025-06-24 2025-06-30, 2025-07-01 2025-07-07, 2025-07-08 2025-07-14, 2025-07-15 2025-07-21', 'from today, 7 days each');
  -- a customer's payment not yet matched brings the week's inflow down and the cash up by as much
  PERFORM t.hand('2025-06-24', '[["5141", 30, 0], ["3421", 0, 30, "C0"]]');
  RETURN NEXT is(t.projection(), '420.00/550.00/400.00/250.00/0.00/no | 100.00/180.00/0.00/0.00/-80.00/yes | 50.00/0.00/0.00/0.00/-30.00/yes | 100.00/20.00/0.00/0.00/50.00/no',
                 'a credit line on 3421 subtracts');
END $$;

CREATE FUNCTION test."F9-3 the sysadmin's home reads no book"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before jsonb;
  who    text;
BEGIN
  RETURN NEXT is((t.run('admin', 'SELECT home.admin_summary()')).code, NULL, 'the sysadmin');
  FOREACH who IN ARRAY ARRAY['aya', 'ilyas', 'omar'] LOOP
    RETURN NEXT is((t.run(who, 'SELECT home.admin_summary()')).code, '42501', who);
  END LOOP;
  PERFORM t.hand('2025-06-10', '[["5141", 100, 0], ["7111", 0, 100]]');
  before := t.admin();
  PERFORM t.hand('2025-06-11', '[["5141", 9900, 0], ["7111", 0, 9900]]');
  RETURN NEXT is(t.admin(), before, 'the same with 100,00 or 10 000,00 of sales');
  RETURN NEXT is_empty($q$
    SELECT DISTINCT m[1] FROM pg_proc p, regexp_matches(p.prosrc, '\m((core|ops|inv|tva|bank|rep|close|inbox|cmd|home)\.[a-z_]+)', 'g') m
     WHERE p.oid = 'home.admin_summary()'::regprocedure
       AND m[1] NOT IN ('core.whoami', 'core.v_security_log', 'core.v_chain_status', 'ops.v_job_last', 'core.user_directory', 'core.session_list')$q$,
    'it names nothing else');
END $$;

CREATE FUNCTION test."F9-4 the TVA card is the next deadline"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid := t.may_return();
BEGIN
  PERFORM t.today('2025-06-22');
  RETURN NEXT is(t.kpis() -> 'tva', t.must('aya', 'SELECT row_to_json(d) FROM (SELECT period_from, period_to, deadline, days_left, alert FROM tva.v_next_deadline) d')::jsonb,
                 'the row of tva.v_next_deadline');
  RETURN NEXT is(t.kpis() #>> '{tva,alert}', 'false', '8 days before: not orange');
  PERFORM t.today('2025-06-23');
  RETURN NEXT is(t.kpis() #>> '{tva,days_left}', '7', '7 days left');
  RETURN NEXT is(t.kpis() #>> '{tva,alert}', 'true', '7 days before: orange');
  PERFORM t.today('2025-06-28');
  PERFORM t.must('aya', format('SELECT tva.record_filing(%L, %L, %L)', r, '2025-06-27', 'S-1'));
  PERFORM t.today('2025-07-03');
  RETURN NEXT is(t.kpis() -> 'tva', '{"period_from": "2025-05-01", "period_to": "2025-05-31", "deadline": "2025-06-30", "days_left": -3, "alert": true}'::jsonb,
                 'filed, 300,00 unpaid after the deadline: orange');
END $$;

CREATE FUNCTION test."F9-5 a comparison outside the fiscal years is null"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k jsonb;
BEGIN
  -- a year that starts on 31/03: on that day the month to date is one day, and February has no 31st
  PERFORM t.no_year();
  INSERT INTO core.fiscal_year (label, starts_on, ends_on, status, closed_at, closed_by)
  VALUES ('2025/26', '2025-01-01', '2026-03-30', 'closed', now(), t.uid('ilyas'));
  INSERT INTO core.fiscal_year (label, starts_on, ends_on) VALUES ('2026/27', '2026-03-31', '2027-03-30');
  PERFORM t.today('2026-03-31');
  k := t.kpis();
  RETURN NEXT is(ARRAY[k #>> '{month,from}', k #>> '{month,to}'], ARRAY['2026-03-31', '2026-03-31'], 'the month to date is the 31st');
  RETURN NEXT is(ARRAY[k #>> '{previous_month,from}', k #>> '{previous_month,to}'], ARRAY['2026-02-28', '2026-02-28'],
                 'both days clipped to the end of February');
  -- back to the file's year 2025
  PERFORM t.no_year();
  PERFORM t.must('ilyas', $q$SELECT core.fiscal_year_open('2025', '2025-01-01', '2025-12-31')$q$);
  PERFORM t.today('2025-03-15');
  PERFORM t.hand('2025-02-10', '[["5141", 450, 0], ["7111", 0, 450]]');
  k := t.kpis();
  RETURN NEXT is(k #>> '{previous_month,revenue}', '450.00', 'last month''s 450,00 shows');
  RETURN NEXT is(k -> 'month_last_year', 'null'::jsonb, 'the same month last year: null');
  RETURN NEXT is(k -> 'previous_year', 'null'::jsonb, 'no previous year: null');
  PERFORM t.opening_draft();
  PERFORM t.today('2026-03-15');
  k := t.kpis();
  RETURN NEXT is(k -> 'month_last_year', '{"from": "2025-03-01", "to": "2025-03-15", "revenue": 0, "expenses": 0, "result": 0}'::jsonb,
                 'in a later year, a month with no revenue shows 0');
  RETURN NEXT is(k #>> '{previous_year,revenue}', '450.00', 'the previous year to the same day');
  RETURN NEXT is(k #>> '{previous_year,to}', '2025-03-15', 'one year before today');
END $$;

CREATE FUNCTION test."F9-6 figures follow the demo date, event windows the real clock"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k jsonb;
BEGIN
  -- a fixed demo date, so the test does not depend on the day it runs (the real clock is always later)
  PERFORM t.today('2025-06-20');
  k := t.kpis();
  RETURN NEXT is(k ->> 'as_of', '2025-06-20', 'as of the demo date');
  RETURN NEXT is(k #>> '{month,to}', '2025-06-20', 'the month ends on it');
  RETURN NEXT is(k #>> '{year,to}', '2025-06-20', 'so does the year');
  RETURN NEXT is(t.must('aya', 'SELECT first_day FROM home.cash_projection() WHERE week = 1'), '2025-06-20', 'the projection starts on it');
  PERFORM t.password('aya', 'right password');
  PERFORM t.run('anon', t.login('aya', 'wrong password'));
  PERFORM t.backdate('login_failure', interval '2 hours');
  RETURN NEXT is(t.admin() ->> 'failed_sign_ins', '1', 'a failed sign-in of 2 real hours ago');
END $$;

CREATE FUNCTION test."F9-7 each to-do lists its own"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  i int;
BEGIN
  -- Youssef: 4 rejected; Aya: 1 rejected, 2 draft, 3 submitted (made in that order, so newest last)
  FOR i IN 1..4 LOOP
    d := t.submitted('2025-06-10', 'youssef');
    PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Wrong account'')', d, (SELECT version FROM core.draft_entry WHERE id = d)));
  END LOOP;
  d := t.submitted('2025-06-10');
  PERFORM t.label(d, 'R1');
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Wrong account'')', d, (SELECT version FROM core.draft_entry WHERE id = d)));
  PERFORM t.label(t.draft('2025-06-11'), 'D1');
  PERFORM t.label(t.draft('2025-06-12'), 'D2');
  FOR i IN 1..3 LOOP
    PERFORM t.label(t.submitted('2025-06-13'), 'S' || i);
  END LOOP;
  RETURN NEXT is(t.todo('aya'), 'rejected R1 | draft D2 | draft D1 | submitted S3 | submitted S2 | submitted S1', 'Aya: hers, newest first');
  RETURN NEXT is((SELECT count(*) FROM regexp_matches(t.todo('youssef'), 'rejected', 'g')), 4::bigint, 'Youssef: his 4');

  -- Hicham made one while he was an accountant: as finance manager he does not see it
  PERFORM t.must('admin', format('SELECT core.user_set_role(%L, ''accountant'', ''cover'')', t.uid('hicham')));
  PERFORM t.label(t.submitted('2025-06-14', 'hicham'), 'H1');
  PERFORM t.must('admin', format('SELECT core.user_set_role(%L, ''finance_manager'', ''back'')', t.uid('hicham')));
  RETURN NEXT is(t.todo('hicham', 'to_validate'), 'to_validate S1 | to_validate S2 | to_validate S3', 'Hicham: the others'', oldest first');
  RETURN NEXT is(t.todo('ilyas', 'to_validate'), 'to_validate S1 | to_validate S2 | to_validate S3 | to_validate H1', 'Ilyas: Hicham''s too');

  -- periods: only the first open month can close, and not with a live draft or a blocker in it; never the current month
  RETURN NEXT is(t.todo('ilyas', 'to_close'), 'to_close 01', 'January only, while it is open');
  PERFORM t.close_upto('2025-04-01');
  RETURN NEXT is(t.todo('ilyas', 'to_close'), 'to_close 05', 'then May, the ended month with no blocker');
  d := t.draft('2025-05-20');
  RETURN NEXT is(t.todo('ilyas', 'to_close'), '', 'not with a live draft in it');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', d));
  UPDATE close.checklist_item SET active = true WHERE code = (SELECT min(code) FROM close.checklist_item WHERE scope = 'month');
  RETURN NEXT ok(cardinality(t.must('ilyas', format('SELECT core.period_blockers(%s)', t.month('2025-05-01')))::text[]) > 0, 'May has a blocker');
  RETURN NEXT is(t.todo('ilyas', 'to_close'), '', 'not with a blocker');
END $$;

CREATE FUNCTION test."F9-8 the auditor's week"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
  k jsonb;
  i int;
BEGIN
  FOR i IN 1..11 LOOP
    PERFORM t.run('ilyas', t.close('2025-06-01'));
    IF i <= 9 THEN
      PERFORM t.backdate('refusal', interval '8 days');
    END IF;
  END LOOP;
  PERFORM t.must('aya', format('SELECT core.entry_reverse(%s)', t.posted('2025-06-11')));
  PERFORM t.reversed(e);
  PERFORM t.close_upto('2025-01-01');
  PERFORM t.must('ilyas', format('SELECT core.period_reopen(%s, ''Late invoice'')', t.month('2025-01-01')));
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', t.draft('2025-06-12')));
  k := t.auditor();
  RETURN NEXT is(k -> 'counts', '{"refusal": 2, "period_reopen": 1, "reversal": 1, "draft_discard": 1}'::jsonb,
                 '2 refusals of the last day, not the 9 of 8 days ago; a validated reversal, not a requested one');
  RETURN NEXT is((SELECT string_agg(x ->> 'kind', ' ') FROM jsonb_array_elements(k -> 'rows') x),
                 'draft_discard period_reopen reversal refusal refusal', 'the rows, newest first');
  RETURN NEXT is(k -> 'integrity', 'null'::jsonb, 'no integrity run: none');
  INSERT INTO ops.job_run (job, started_at, finished_at, status, detail) VALUES ('integrity', now(), now(), 'failed', '{}');
  RETURN NEXT is(t.auditor() #>> '{integrity,ok}', 'false', 'a failed last run: broken');
  RETURN NEXT is((t.run('admin', 'SELECT home.auditor_summary()')).code, '42501', 'not the sysadmin');
END $$;

CREATE FUNCTION test."F9-9 the sysadmin's day"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k jsonb;
BEGIN
  PERFORM t.password('aya', 'right password');
  PERFORM t.run('anon', t.login('aya', 'wrong password'));
  PERFORM t.backdate('login_failure', interval '24 hours 1 minute');
  PERFORM t.run('anon', t.login('aya', 'wrong password', '10.0.0.2'));
  PERFORM t.backdate('login_failure', interval '23 hours 59 minutes');
  -- sessions: Admin's own, active; one of Aya's, expired
  UPDATE core.session SET revoked_at = now(), revoked_reason = 'admin' WHERE revoked_at IS NULL;
  INSERT INTO core.session (user_id, refresh_hash, expires_at, must_change_password)
  VALUES (t.uid('admin'), sha256('a'), now() + interval '8 hours', false),
         (t.uid('aya'), sha256('b'), now() - interval '1 minute', false);
  INSERT INTO ops.job_run (job, started_at, finished_at, status, detail) VALUES
    ('backup', '2025-06-27 01:00+00', '2025-06-27 01:05+00', 'ok', '{}'),
    ('backup', '2025-06-28 01:00+00', '2025-06-28 01:05+00', 'failed', '{}'),
    ('integrity', '2025-06-28 02:00+00', '2025-06-28 02:01+00', 'ok', '{"heads": {"ledger": [4, "ab"]}}');
  k := t.admin();
  RETURN NEXT is(k ->> 'failed_sign_ins', '1', '23 h 59 min ago, not 24 h 1 min ago');
  RETURN NEXT is(k ->> 'active_sessions', '1', 'two sessions, one expired');
  RETURN NEXT is((k -> 'backup' ->> 'status', (k -> 'backup' ->> 'finished_at')::timestamptz, (k -> 'backup' ->> 'last_ok_at')::timestamptz)::text,
                 ('failed', '2025-06-28 01:05+00'::timestamptz, '2025-06-27 01:05+00'::timestamptz)::text,
                 'a failed backup after a successful one');
  RETURN NEXT is(k -> 'restore_test', 'null'::jsonb, 'never run: none');
  RETURN NEXT is((SELECT array_agg(x ORDER BY x) FROM jsonb_object_keys(k -> 'integrity') x), ARRAY['checked_at', 'ok'], 'integrity: only ok and time');
  -- the failure that locks and an attempt during the lock are failed sign-ins too, as the security log counts them (C2.9)
  FOR i IN 1..5 LOOP
    PERFORM t.run('anon', t.login('ilyas', 'wrong password', '10.0.0.3'));
  END LOOP;
  PERFORM t.run('anon', t.login('ilyas', 'wrong password', '10.0.0.3'));
  k := t.admin();
  RETURN NEXT is(k ->> 'failed_sign_ins' || ' ' || (k ->> 'locks'), '7 1', 'four failures, the one that locks, one during the lock: six more, and one lock');
END $$;

CREATE FUNCTION test."F9-10 each function runs for its callers, with their rights"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT set_eq($q$
    SELECT p.proname || ' ' || string_agg(r.rolname, ',' ORDER BY r.rolname)
      FROM pg_proc p, aclexplode(p.proacl) a JOIN pg_roles r ON r.oid = a.grantee
     WHERE p.pronamespace = 'home'::regnamespace AND r.rolname IN ('accountant', 'finance_manager', 'auditor', 'sysadmin', 'anon')
     GROUP BY p.oid, p.proname$q$,
    ARRAY['kpis accountant,finance_manager', 'cash_projection accountant,finance_manager', 'todo accountant,finance_manager',
          'board accountant,finance_manager', 'auditor_summary auditor', 'admin_summary sysadmin'], 'the callers of F9.8');
  RETURN NEXT is_empty($q$SELECT oid::regprocedure FROM pg_proc WHERE pronamespace = 'home'::regnamespace AND (prosecdef OR provolatile <> 's')$q$,
                       'SECURITY INVOKER and STABLE');
  RETURN NEXT is((SELECT count(*) FROM pg_proc WHERE pronamespace = 'home'::regnamespace), 6::bigint, 'six functions');
  RETURN NEXT is_empty($q$SELECT p.oid::regprocedure FROM pg_proc p WHERE p.pronamespace = 'home'::regnamespace
                           AND has_function_privilege('public', p.oid, 'EXECUTE')$q$, 'no grant to PUBLIC');
  RETURN NEXT set_eq($q$
    SELECT p.proname || ' ' || r.rolname
      FROM pg_proc p CROSS JOIN pg_roles r
     WHERE p.pronamespace = 'home'::regnamespace AND r.rolname IN ('accountant', 'finance_manager', 'auditor', 'sysadmin', 'anon')
       AND has_function_privilege(r.oid, p.oid, 'EXECUTE') AND has_schema_privilege(r.oid, 'home', 'USAGE')$q$,
    ARRAY['kpis accountant', 'kpis finance_manager', 'cash_projection accountant', 'cash_projection finance_manager',
          'todo accountant', 'todo finance_manager', 'board accountant', 'board finance_manager', 'auditor_summary auditor',
          'admin_summary sysadmin'],
    'the effective rights of every role on every function');
  RETURN NEXT is_empty($q$SELECT oid::regprocedure FROM pg_proc WHERE pronamespace = 'home'::regnamespace
                           AND NOT coalesce('default_transaction_isolation=repeatable read' = ANY (proconfig), false)$q$,
                       'each asks the API for one snapshot per call');
  RETURN NEXT is((t.run('omar', 'SELECT home.kpis()')).code, '42501', 'the auditor has no kpis');
  RETURN NEXT is((t.run('admin', 'SELECT home.todo()')).code, '42501', 'nor the sysadmin a to-do');
  RETURN NEXT is((t.run('omar', 'SELECT home.board()')).code, '42501', 'nor the auditor a board');
  PERFORM t.posted('2025-06-10', 500, '6131');
  RETURN NEXT is(t.kpis('ilyas'), t.kpis('aya'), 'a finance manager''s figures are an accountant''s');
  RETURN NEXT is(t.must('ilyas', 'SELECT json_agg(p ORDER BY week) FROM home.cash_projection() p'),
                 t.must('aya', 'SELECT json_agg(p ORDER BY week) FROM home.cash_projection() p'), 'and so is the projection');
END $$;

CREATE FUNCTION test."F9-11 before the next year opens, balances are the last year's closing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k jsonb;
BEGIN
  PERFORM t.hand('2025-06-10', '[["5141", 300, 0], ["3421", 0, 300, "Souk"]]');
  PERFORM t.hand('2025-06-11', '[["3421", 1000, 0, "Souk"], ["7111", 0, 1000]]');
  PERFORM t.hand('2025-06-12', '[["2340", 400, 0], ["4411", 0, 400, "Atlas"]]');
  PERFORM t.today('2026-02-10');
  k := t.kpis();
  RETURN NEXT is(ARRAY[k ->> 'cash', k ->> 'receivables', k ->> 'payables'], ARRAY['300.00', '700.00', '400.00'], 'the 2025 closing');
  RETURN NEXT is(ARRAY[k -> 'month', k -> 'year'], ARRAY['null'::jsonb, 'null'::jsonb], 'no month or year figures');
  RETURN NEXT is(t.must('aya', 'SELECT concat_ws(''/'', ending_cash - inflow + outflow, overdue_inflow, overdue_outflow) FROM home.cash_projection() WHERE week = 1'),
                 '300.00/700.00/400.00', 'the projection opens on that cash; the open items are overdue');
  RETURN NEXT is((t.run('ilyas', 'SELECT count(*) FROM home.todo()')).code, NULL, 'the to-do still answers');
END $$;

CREATE FUNCTION test."F9-12 while the opening entries wait, balances carry the year before"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  an uuid;
BEGIN
  PERFORM t.hand('2025-06-10', '[["5141", 300, 0], ["3421", 0, 300, "Souk"]]');
  PERFORM t.hand('2025-06-11', '[["3421", 1000, 0, "Souk"], ["7111", 0, 1000]]');
  PERFORM t.hand('2025-06-12', '[["2340", 400, 0], ["4411", 0, 400, "Atlas"]]');
  an := t.opening_draft();
  PERFORM t.today('2026-02-10');
  RETURN NEXT is(t.balances(), '300.00/700.00/400.00 300.00 700.00/400.00', 'AN submitted: the 2025 closing, the projection and the aged totals agree');
  -- a 2026 receipt validated before the opening entries
  PERFORM t.hand('2026-01-20', '[["5141", 100, 0], ["7111", 0, 100]]');
  RETURN NEXT is(t.balances(), '400.00/700.00/400.00 400.00 700.00/400.00', 'plus what 2026 has posted, once');
  -- rejected: still waiting (the rejection is undone at the end of the block)
  BEGIN
    PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, ''Check'')', an, (SELECT version FROM core.draft_entry WHERE id = an)));
    RETURN NEXT is(t.balances(), '400.00/700.00/400.00 400.00 700.00/400.00', 'AN rejected: the same');
    RAISE EXCEPTION 'undo';
  EXCEPTION WHEN raise_exception THEN
  END;
  PERFORM t.must('ilyas', t.approve(an));
  RETURN NEXT is(t.balances(), '400.00/700.00/400.00 400.00 700.00/400.00', 'AN posted: the same, carried by the entry and not twice');
END $$;

CREATE FUNCTION test."F9-14 a draft's time is when it entered its status"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d1 uuid := t.draft('2025-06-11', 'aya', 1000, 'D1');
  d2 uuid := t.draft('2025-06-12', 'aya', 1000, 'D2');
  w  timestamptz;
BEGIN
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET piece_ref = ''P-2'' WHERE id = %L', d1));
  RETURN NEXT is(t.todo('aya'), 'draft D2 | draft D1', 'an edit does not move a draft up');
  RETURN NEXT is(t.must('aya', format('SELECT at FROM home.todo() WHERE draft_id = %L', d1))::timestamptz,
                 (SELECT created_at FROM core.draft_entry WHERE id = d1), 'D1 shows when it was made');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d1));
  w := clock_timestamp();
  PERFORM t.must('aya', format('SELECT core.draft_withdraw(%L)', d1));
  RETURN NEXT is(t.todo('aya'), 'draft D1 | draft D2', 'withdrawn, it is the newest draft');
  RETURN NEXT ok(t.must('aya', format('SELECT at FROM home.todo() WHERE draft_id = %L', d1))::timestamptz > w, 'its time is the withdrawal''s');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d2));
  RETURN NEXT is(t.must('ilyas', format('SELECT at FROM home.todo() WHERE draft_id = %L', d2))::timestamptz,
                 (SELECT status_at FROM core.draft_entry WHERE id = d2), 'to validate: when it was submitted');
END $$;

CREATE FUNCTION test."F9-15 the overdue card counts invoices past due"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i uuid;
BEGIN
  UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
  i := t.invoice('sale', 500, '2025-06-23');
  PERFORM t.paid('Souk', i, 300);
  PERFORM t.invoice('purchase', 100, '2025-06-22');
  PERFORM t.invoice('sale', 50, '2025-06-24');
  PERFORM t.paid('Souk', t.invoice('sale', 100, '2025-06-20'), 120);
  PERFORM t.invoice('sale', 70, '2025-06-15', false);
  PERFORM t.today('2025-06-24');
  RETURN NEXT is(t.kpis() -> 'overdue', '{"sales": {"count": 1, "amount": 300.00}, "purchases": {"count": 1, "amount": 120.00}}'::jsonb,
                 'the sale part-paid, the purchase; not one due today, a paid one or a draft');
END $$;

-- ---------------------------------------------------------------- the board (F9.14 to F9.22)

CREATE FUNCTION t.board(who text DEFAULT 'ilyas') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, 'SELECT home.board()')::jsonb;

-- A PDF uploaded by Aya; `tag` makes it unique.
CREATE FUNCTION t.doc(tag text) RETURNS uuid
  LANGUAGE sql
  RETURN t.must('aya', t.upload(format('%L::bytea', '%PDF-1.4 ' || tag), tag || '.pdf'))::uuid;

-- A RIB with its right key (F5.2).
CREATE FUNCTION t.rib(first22 text) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN first22 || lpad((97 - (first22::numeric * 100) % 97)::text, 2, '0');

-- 5141 at BMCE, with an import profile the first time.
CREATE FUNCTION t.bank(active boolean DEFAULT true) RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.must('ilyas', format('SELECT bank.account_set(%L, %L, %L, %L, %L)', '5141', 'BQ', 'BMCE',
                                 t.rib('0117800000123456789012'), active));
  IF NOT EXISTS (SELECT 1 FROM bank.import_profile WHERE account_no = '5141') THEN
    PERFORM t.must('ilyas', format('SELECT bank.profile_set(NULL, %L)', jsonb_build_object(
      'account_no', '5141', 'name', 'BMCE CSV', 'delimiter', ';', 'encoding', 'windows-1252', 'date_format', 'dd/mm/yyyy',
      'decimal_sep', ',', 'header_rows', 1, 'col_date', 1, 'col_label', 2, 'col_ref', 3, 'col_debit', 4, 'col_credit', 5)));
  END IF;
END
$$;

-- A statement of 5141 imported as Aya; returns its id.
CREATE FUNCTION t.stmt(date_from date, date_to date, opening numeric, closing numeric, lines jsonb) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  r t.result := t.run('aya', format('SELECT bank.statement_import(%L, %s, %L, sha256(convert_to(%L, ''UTF8'')), %L, %L, %s, %s, %L)',
                  '5141', (SELECT min(id) FROM bank.import_profile WHERE account_no = '5141'), 'releve.csv', lines::text,
                  date_from, date_to, opening, closing, lines));
BEGIN
  IF r.code IS NOT NULL THEN
    RAISE EXCEPTION 'import refused: % %', r.code, r.message;
  END IF;
  RETURN (r.value::json ->> 'statement_id')::bigint;
END
$$;

-- A sale invoice of `price` (20 % TVA) to `party`, dated 10/06, falling due on `due`, posted.
CREATE FUNCTION t.sale(party text, price numeric, due date) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', 'sale', 'party_id', t.party(party), 'invoice_date', '2025-06-10', 'due_date', due,
    'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', price, 'tva_code', 'T20',
                                                  'account_no', '7111')))))::uuid;
  d uuid := (SELECT draft_id FROM inv.invoice WHERE id = i);
BEGIN
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('ilyas', t.approve(d));
  RETURN i;
END
$$;

-- Moves the times the board reads, as the clock would have set them.
CREATE FUNCTION t.times(sql text) RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  SET LOCAL session_replication_role = replica;
  EXECUTE sql;
  SET LOCAL session_replication_role = origin;
END
$$;

CREATE FUNCTION test."F9-16 the board's drafts are the caller's to-do, with their amounts"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d1 uuid := t.submitted('2025-06-10', 'aya', 100);
  d2 uuid := t.draft('2025-06-12', 'youssef', 250);
  d3 uuid;
  d4 uuid;
  d5 uuid;
  b jsonb;
BEGIN
  PERFORM t.must('youssef', format('UPDATE core.draft_entry SET document_id = %L WHERE id = %L', t.doc('d2'), d2));
  PERFORM t.must('youssef', format('SELECT core.draft_submit(%L)', d2));
  PERFORM t.submitted('2025-05-20', 'aya', 40);
  d3 := t.draft('2025-06-15', 'aya', 7);
  d4 := t.submitted('2025-06-11', 'aya', 3);
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, %L)', d4, (SELECT version FROM core.draft_entry WHERE id = d4), 'No receipt'));
  PERFORM t.today('2025-06-20');
  b := t.board('ilyas') -> 'drafts';
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r -> 'draft_id', r -> 'status', r ->> 'amount', r -> 'document', r -> 'maker_name',
                                                    r ? 'invoice_id'))
                    FROM jsonb_array_elements(b -> 'rows') r),
                 jsonb_build_array(jsonb_build_array(d1, 'to_validate', '100.00', false, 'Aya', true),
                                   jsonb_build_array(d2, 'to_validate', '250.00', true, 'Youssef', true),
                                   jsonb_build_array((SELECT id FROM core.draft_entry WHERE entry_date = '2025-05-20'), 'to_validate',
                                                     '40.00', false, 'Aya', true)),
                 'others'' submitted drafts, oldest first, to validate, with their debit total, document and invoice key');
  RETURN NEXT is(((b ->> 'count')::int, (b ->> 'total')::numeric, b -> 'makers'), (3, 390::numeric, '["Aya", "Youssef"]'::jsonb),
                 'count, total, each maker once');
  RETURN NEXT is((SELECT jsonb_agg((r ->> 'version')::int) FROM jsonb_array_elements(b -> 'rows') r),
                 (SELECT jsonb_agg(x.version ORDER BY r.n) FROM jsonb_array_elements(b -> 'rows') WITH ORDINALITY r(v, n)
                    JOIN core.draft_entry x ON x.id = (r.v ->> 'draft_id')::uuid),
                 'each with the version validation asks for (C8.2)');
  RETURN NEXT is((b ->> 'in_period')::int, 4, 'live drafts of anyone dated in today''s period, rejected included; not May''s');
  RETURN NEXT is((b ->> 'total', b #>> '{rows,0,amount}'), ('390.00'::text, '100.00'::text), 'amounts carry two decimals');
  b := t.board('aya') -> 'drafts';
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r -> 'status', r -> 'draft_id')) FROM jsonb_array_elements(b -> 'rows') r),
                 t.must('aya', $q$SELECT json_agg(json_build_array(list, draft_id)) FROM home.todo() WHERE list <> 'to_close'$q$)::jsonb,
                 'an accountant''s own live drafts, in the to-do''s order');
  RETURN NEXT is((SELECT jsonb_agg(r -> 'status' ORDER BY r ->> 'status') FROM jsonb_array_elements(b -> 'rows') r),
                 '["draft", "rejected", "submitted", "submitted"]'::jsonb, 'rejected, draft and submitted ones');
  RETURN NEXT is((b ->> 'total')::numeric, 150::numeric, 'their total');
  PERFORM t.today('2026-03-01');
  RETURN NEXT is(t.board('ilyas') #>> '{drafts,in_period}', '0', 'no period holds today: none');
  PERFORM t.today('2025-06-20');
  d5 := t.draft('2025-06-16', 'aya', 600000000000);
  PERFORM t.must('aya', format('INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES '
                               '(%1$L, 3, ''6131'', 600000000000, 0), (%1$L, 4, ''5141'', 0, 600000000000)', d5));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', d5));
  PERFORM t.submitted('2025-06-17', 'aya', 600000000000);
  b := t.board('ilyas') -> 'drafts';
  RETURN NEXT is((b ->> 'total', (SELECT r ->> 'amount' FROM jsonb_array_elements(b -> 'rows') r WHERE r ->> 'draft_id' = d5::text)),
                 ('1800000000390.00'::text, '1200000000000.00'::text), 'a draft or a total past 12 digits, with its two decimals');
END $$;

CREATE FUNCTION test."F9-17 the board's bank is the reconciliation of each active account"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1 bigint;
  s bigint;
  b jsonb;
BEGIN
  PERFORM t.bank();
  e1 := t.hand('2025-06-05', '[["5141", 100, 0], ["7111", 0, 100]]', 'BQ');
  PERFORM t.hand('2025-06-20', '[["6131", 30, 0], ["5141", 0, 30]]', 'BQ');
  RETURN NEXT is(t.board() -> 'bank', '{"statement": 0, "ledger": 0, "gap": 0, "open": 0, "rows": []}'::jsonb, 'no statement yet: nothing');
  RETURN NEXT is(t.board() #>> '{bank,gap}', '0.00', 'a zero carries its two decimals');
  s := t.stmt('2025-06-01', '2025-06-28', 0, 130, jsonb_build_array(
         jsonb_build_object('op_date', '2025-06-05', 'amount', 100, 'label', 'VIR SOUK'),
         jsonb_build_object('op_date', '2025-06-10', 'amount', 50, 'label', 'VIR ATLAS'),
         jsonb_build_object('op_date', '2025-06-12', 'amount', -20, 'label', 'FRAIS')));
  PERFORM t.must('aya', format('SELECT bank.match(ARRAY[%s]::bigint[], ARRAY[%s]::bigint[], NULL)',
    (SELECT id FROM bank.statement_line WHERE statement_id = s AND line_no = 1),
    (SELECT id FROM core.entry_line WHERE entry_id = e1 AND account_no = '5141')));
  b := t.board() -> 'bank';
  RETURN NEXT is((b ->> 'statement', b ->> 'ledger', b ->> 'gap', (b ->> 'open')::int),
                 ('130.00'::text, '70.00'::text, '60.00'::text, 3), 'gap = statement − ledger; 2 statement lines and 1 entry open');
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r -> 'side', r -> 'date', r ->> 'amount')) FROM jsonb_array_elements(b -> 'rows') r),
                 '[["statement", "2025-06-10", "50.00"], ["statement", "2025-06-12", "-20.00"], ["ledger", "2025-06-20", "-30.00"]]'::jsonb,
                 'statement lines, then ledger lines, oldest first');
  PERFORM t.times('UPDATE bank.account SET active = false');  -- as if its lines were matched first (F5)
  RETURN NEXT is(t.board() #>> '{bank,open}', '0', 'an inactive account adds nothing');
  PERFORM t.times('UPDATE bank.account SET active = true');
  PERFORM t.today('2026-03-01');
  RETURN NEXT is(t.board() #> '{bank,rows}', '[]'::jsonb, 'no fiscal year holds today: the board answers, with no bank row');
END $$;

CREATE FUNCTION test."F9-18 the board's inbox holds new documents, its late customers overdue sales"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.doc('a');
  c uuid := t.doc('c');
  i uuid;
  b jsonb;
BEGIN
  PERFORM t.must('aya', format('SELECT inbox.dismiss(%L, %L)', t.doc('b'), 'Duplicate'));
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET document_id = %L WHERE id = %L', c, t.draft('2025-06-10')));
  b := t.board() -> 'inbox';
  RETURN NEXT is((b ->> 'count')::int, 1, 'one new document');
  RETURN NEXT is(b #>> '{rows,0,document_id}', a::text, 'not the dismissed one, nor the one on a draft');
  UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('customer', 'Medina', true, '000000000000194');
  PERFORM t.sale('Souk', 100, '2025-06-20');
  PERFORM t.sale('Souk', 50, '2025-06-22');
  PERFORM t.sale('Medina', 200, '2025-06-23');
  PERFORM t.invoice('purchase', 100, '2025-06-20');
  i := t.must('aya', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', 'sale', 'party_id', t.party('Medina'), 'invoice_date', '2025-06-21', 'due_date', '2025-07-21',
    'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', 10, 'tva_code', 'T20',
                                                  'account_no', '7111')))))::uuid;
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', (SELECT draft_id FROM inv.invoice WHERE id = i)));
  PERFORM t.submitted('2025-06-21');
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r ? 'invoice_id', r -> 'invoice_id') ORDER BY (r ->> 'amount')::numeric)
                    FROM jsonb_array_elements(t.board() #> '{drafts,rows}') r),
                 jsonb_build_array(jsonb_build_array(true, to_jsonb(i)), jsonb_build_array(true, 'null'::jsonb)),
                 'a draft names its invoice; a hand draft none, with the key present');
  PERFORM t.today('2025-06-24');
  b := t.board() -> 'late';
  RETURN NEXT is(((b ->> 'count')::int, (b ->> 'customers')::int, (b ->> 'max_days')::int, b ->> 'total'),
                 (3, 2, 4, '420.00'::text), 'three sales, two customers, 4 days at most, their open amounts');
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r -> 'party_name', r -> 'days_late', r ->> 'amount')) FROM jsonb_array_elements(b -> 'rows') r),
                 '[["Souk", 4, "120.00"], ["Souk", 2, "60.00"], ["Medina", 1, "240.00"]]'::jsonb, 'most days late first; no purchase');
END $$;

CREATE FUNCTION test."F9-21 the board's late customers say who was reminded today"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  b jsonb;
BEGIN
  UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca';
  INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('customer', 'Medina', true, '000000000000194');
  PERFORM t.sale('Souk', 100, '2025-06-20');
  PERFORM t.sale('Souk', 50, '2025-06-22');
  PERFORM t.sale('Medina', 200, '2025-06-23');
  PERFORM t.today('2025-06-24');
  PERFORM t.must('aya', format('SELECT inv.remind(%L)', t.party('Souk')));
  b := t.board() -> 'late';
  RETURN NEXT is(((b ->> 'customers')::int, (b ->> 'reminded')::int), (2, 1), 'two late customers, one reminded today');
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r -> 'party_name', r ->> 'party_id' = t.party(r ->> 'party_name')::text, r -> 'reminded'))
                    FROM jsonb_array_elements(b -> 'rows') r),
                 '[["Souk", true, true], ["Souk", true, true], ["Medina", true, false]]'::jsonb, 'each row with its customer and whether reminded');
  PERFORM t.today('2025-06-25');
  RETURN NEXT is((t.board() #>> '{late,reminded}')::int, 0, 'the next day, no one is');
END $$;

CREATE FUNCTION test."F9-19 the board's close steps and TVA return"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  r uuid;
  b jsonb;
BEGIN
  PERFORM t.today('2025-06-15');
  d := t.submitted('2025-06-10');
  PERFORM t.must('ilyas', $q$SELECT close.item_set('cash_counted', 'Cash counted', 'month', true)$q$);
  b := t.board() -> 'close';
  RETURN NEXT is((b ->> 'starts_on', (b ->> 'drafts')::boolean, (b ->> 'checklist')::boolean, (b ->> 'done')::int),
                 ('2025-06-01'::text, false, false, 2), 'June: a live draft and an unticked item; bank and TVA pass');
  PERFORM t.must('ilyas', t.approve(d));
  PERFORM t.must('aya', format('SELECT close.tick_set(%L, %s, true, NULL)', 'cash_counted', (b ->> 'period_id')));
  b := t.board() -> 'close';
  RETURN NEXT is(((b ->> 'drafts')::boolean, (b ->> 'bank')::boolean, (b ->> 'checklist')::boolean, (b ->> 'done')::int),
                 (true, true, true, 4), 'posted and ticked: all four done');
  PERFORM t.must('ilyas', $q$SELECT close.item_set('drafts', 'Drafts filed in the binder', 'month', true)$q$);
  b := t.board() -> 'close';
  RETURN NEXT is(((b ->> 'drafts')::boolean, (b ->> 'checklist')::boolean, (b ->> 'done')::int), (true, false, 3),
                 'a checklist item named drafts is a checklist step, not the drafts step');
  b := t.board() -> 'tva';
  RETURN NEXT is((b ->> 'deadline', b -> 'return_id', b -> 'collected', b -> 'deductible', b -> 'due'),
                 ('2025-06-30'::text, 'null'::jsonb, 'null'::jsonb, 'null'::jsonb, 'null'::jsonb), 'May''s return not prepared: no amounts');
  PERFORM t.hand('2025-05-15', '[["5141", 1800, 0], ["7111", 0, 1500, null, "T20"], ["4455", 0, 300, null, "T20"]]', 'BQ');
  PERFORM t.hand('2025-05-16', '[["6131", 1800, 0], ["5141", 0, 1800]]');
  r := (t.must('aya', $q$SELECT tva.prepare('2025-05-01', '2025-05-31')$q$)::json ->> 'return_id')::uuid;
  b := t.board() -> 'tva';
  RETURN NEXT is(jsonb_build_object('return_id', b -> 'return_id', 'collected', b -> 'collected', 'deductible', b -> 'deductible', 'due', b -> 'due'),
                 t.must('aya', format($q$SELECT json_build_object('return_id', id, 'collected', collected,
                          'deductible', deductible_goods + deductible_assets, 'due', due) FROM tva.returns() WHERE id = %L$q$, r))::jsonb,
                 'prepared: the return''s own amounts');
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', (SELECT draft_id FROM tva.return WHERE id = r)));
  PERFORM t.must('ilyas', t.approve((SELECT draft_id FROM tva.return WHERE id = r)));
  b := t.board() -> 'tva';
  RETURN NEXT is(jsonb_build_object('return_id', b -> 'return_id', 'collected', b -> 'collected', 'deductible', b -> 'deductible', 'due', b -> 'due'),
                 t.must('aya', format($q$SELECT json_build_object('return_id', id, 'collected', collected,
                          'deductible', deductible_goods + deductible_assets, 'due', due) FROM tva.returns() WHERE id = %L$q$, r))::jsonb,
                 'validated: still the return''s own amounts');
END $$;

CREATE FUNCTION test."F9-20 the board's latest activity"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.submitted('2025-06-10');
  e bigint;
  b jsonb;
BEGIN
  PERFORM t.must('ilyas', format('SELECT core.draft_reject(%L, %s, %L)', a, (SELECT version FROM core.draft_entry WHERE id = a), 'Wrong account'));
  e := t.posted('2025-06-11', 500);
  PERFORM t.times(format($q$
    UPDATE core.draft_entry SET created_at = now() - interval '4 hours' WHERE id = %1$L;
    UPDATE core.draft_entry SET rejected_at = now() - interval '3 hours' WHERE id = %1$L;
    UPDATE core.draft_entry SET created_at = now() - interval '2 hours' WHERE id = (SELECT draft_id FROM core.entry WHERE id = %2$s);
    UPDATE core.entry SET validated_at = now() - interval '1 hour' WHERE id = %2$s$q$, a, e));
  b := t.board();
  RETURN NEXT is((SELECT jsonb_agg(jsonb_build_array(r -> 'kind', r -> 'user_name')) FROM jsonb_array_elements(b -> 'latest') r),
                 '[["validated", "Ilyas"], ["drafted", "Aya"], ["rejected", "Ilyas"]]'::jsonb, 'the 3 newest, newest first');
  RETURN NEXT is(t.board('aya') -> 'latest', b -> 'latest', 'an accountant reads the same');
  RETURN NEXT is(b #> '{latest,0,entry_id}', to_jsonb(e), 'an event names its entry');
  PERFORM setval('core.entry_id_seq', greatest(97, (SELECT max(id) FROM core.entry)));
  PERFORM t.posted('2025-06-12', 1), t.posted('2025-06-12', 2), t.posted('2025-06-12', 3), t.posted('2025-06-12', 4);
  PERFORM t.times('UPDATE core.entry SET validated_at = now() + interval ''1 minute'' WHERE id > 97');
  RETURN NEXT is((SELECT jsonb_agg(r -> 'entry_id') FROM jsonb_array_elements(t.board() -> 'latest') r),
                 (SELECT jsonb_agg(x.id ORDER BY x.id DESC) FROM (SELECT id FROM core.entry ORDER BY id DESC LIMIT 3) x),
                 'validations at the same time: highest entry id first, as numbers');
END $$;
