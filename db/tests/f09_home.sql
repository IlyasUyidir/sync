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
  d uuid := t.must('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, ''By hand'', ''H-1'') RETURNING id', journal, on_date));
BEGIN
  PERFORM t.must('salma', format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, party_id, tax_code) SELECT %L, n, l ->> 0, (l ->> 1)::numeric, (l ->> 2)::numeric, (l ->> 3)::uuid, l ->> 4 FROM jsonb_array_elements(%L) WITH ORDINALITY x(l, n)',
    d, (SELECT jsonb_agg(CASE WHEN l ->> 3 IS NULL THEN l ELSE jsonb_set(l, '{3}', to_jsonb(t.party(l ->> 3))) END ORDER BY n)
          FROM jsonb_array_elements(lines) WITH ORDINALITY x(l, n))));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('kenza', t.approve(d))::bigint;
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
  r := (t.must('salma', $q$SELECT tva.prepare('2025-05-01', '2025-05-31')$q$)::json ->> 'return_id')::uuid;
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', (SELECT draft_id FROM tva.return WHERE id = r)));
  PERFORM t.must('kenza', t.approve((SELECT draft_id FROM tva.return WHERE id = r)));
  RETURN r;
END
$$;

-- Names a draft, so a list can be read (the label is not what the to-do sorts by).
CREATE FUNCTION t.label(d uuid, name text) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.draft_entry SET label = name WHERE id = d;
END;

CREATE FUNCTION t.kpis(who text DEFAULT 'salma') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, 'SELECT home.kpis()')::jsonb;

-- The projection as text, amounts exact: `inflow/outflow/overdue in/overdue out/ending/negative | …`.
CREATE FUNCTION t.projection() RETURNS text
  LANGUAGE sql
  RETURN t.must('salma', $q$SELECT string_agg(concat_ws('/', inflow, outflow, overdue_inflow, overdue_outflow, ending_cash,
                                                        CASE negative WHEN true THEN 'yes' WHEN false THEN 'no' ELSE 'null' END), ' | ' ORDER BY week)
                              FROM home.cash_projection()$q$);

-- Cash, receivables and payables of home.kpis(), the projection's opening cash, and the aged-balance totals at today:
-- `cash/receivables/payables opening aged customers/aged suppliers`.
CREATE FUNCTION t.balances() RETURNS text
  LANGUAGE sql
  RETURN (SELECT concat_ws('/', k ->> 'cash', k ->> 'receivables', k ->> 'payables')
                 || ' ' || t.must('salma', 'SELECT ending_cash - inflow + outflow FROM home.cash_projection() WHERE week = 1')
                 || ' ' || t.must('salma', 'SELECT sum(total) FROM inv.aged_balance(core.today(), ''customers'', NULL)')
                 || '/' || t.must('salma', 'SELECT sum(total) FROM inv.aged_balance(core.today(), ''suppliers'', NULL)')
            FROM t.kpis() k);

-- An invoice posted as Salma and Kenza (20 % TVA): `price` excluding tax, dated 10/06, falling due on `due`.
CREATE FUNCTION t.invoice(kind text, price numeric, due date, post boolean DEFAULT true) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('salma', format('SELECT inv.invoice_create(%L)', jsonb_build_object(
    'kind', kind, 'party_id', t.party(CASE kind WHEN 'sale' THEN 'Souk' ELSE 'Atlas' END),
    'invoice_date', '2025-06-10', 'due_date', due,
    'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1, 'unit_price', price, 'tva_code', 'T20',
                                                  'account_no', CASE kind WHEN 'sale' THEN '7111' ELSE '6111' END)))
    || CASE kind WHEN 'purchase' THEN jsonb_build_object('supplier_number', 'A-' || price) ELSE '{}' END))::uuid;
  d uuid := (SELECT draft_id FROM inv.invoice WHERE id = i);
BEGIN
  IF post THEN
    PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
    PERFORM t.must('kenza', t.approve(d));
  END IF;
  RETURN i;
END
$$;

-- A payment of `amount` against one invoice of `party`, on 20/06, posted.
CREATE FUNCTION t.paid(party text, i uuid, amount numeric) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('salma', format('SELECT inv.payment_draft(%L, %L, %L, %L, NULL, NULL, %L, NULL, NULL)', t.party(party),
                     jsonb_build_array(jsonb_build_object('invoice_id', i, 'amount', amount)), 'transfer', 'VIR-' || amount, '2025-06-20'))::uuid;
BEGIN
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.must('kenza', t.approve(d));
END
$$;

-- A figure of core.trial_balance over a range, read as Salma: `kind` revenue (credit − debit of 71), closing of 51.
CREATE FUNCTION t.tb(date_from date, date_to date, what text) RETURNS numeric
  LANGUAGE sql
  RETURN t.must('salma', format($q$SELECT coalesce(sum(%s), 0) FROM core.trial_balance(%L, %L) WHERE account_no IS NOT NULL$q$,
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
  RETURN t.must('ilyas', 'SELECT home.admin_summary()')::jsonb;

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
                 t.must('salma', $q$SELECT sum(total) FROM inv.aged_balance('2025-06-15', 'customers', NULL)$q$)::numeric, 'the customers'' aged balance');
  RETURN NEXT is((k ->> 'payables')::numeric, 700.00, 'payables: 4411 and 4481');
  RETURN NEXT is((k ->> 'payables')::numeric,
                 t.must('salma', $q$SELECT sum(total) FROM inv.aged_balance('2025-06-15', 'suppliers', NULL)$q$)::numeric, 'the suppliers'' aged balance');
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
  RETURN NEXT is(t.must('salma', $q$SELECT string_agg(first_day || ' ' || last_day, ', ' ORDER BY week) FROM home.cash_projection()$q$),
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
  RETURN NEXT is((t.run('ilyas', 'SELECT home.admin_summary()')).code, NULL, 'the sysadmin');
  FOREACH who IN ARRAY ARRAY['salma', 'kenza', 'omar'] LOOP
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
  RETURN NEXT is(t.kpis() -> 'tva', t.must('salma', 'SELECT row_to_json(d) FROM (SELECT period_from, period_to, deadline, days_left, alert FROM tva.v_next_deadline) d')::jsonb,
                 'the row of tva.v_next_deadline');
  RETURN NEXT is(t.kpis() #>> '{tva,alert}', 'false', '8 days before: not orange');
  PERFORM t.today('2025-06-23');
  RETURN NEXT is(t.kpis() #>> '{tva,days_left}', '7', '7 days left');
  RETURN NEXT is(t.kpis() #>> '{tva,alert}', 'true', '7 days before: orange');
  PERFORM t.today('2025-06-28');
  PERFORM t.must('salma', format('SELECT tva.record_filing(%L, %L, %L)', r, '2025-06-27', 'S-1'));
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
  VALUES ('2025/26', '2025-01-01', '2026-03-30', 'closed', now(), t.uid('kenza'));
  INSERT INTO core.fiscal_year (label, starts_on, ends_on) VALUES ('2026/27', '2026-03-31', '2027-03-30');
  PERFORM t.today('2026-03-31');
  k := t.kpis();
  RETURN NEXT is(ARRAY[k #>> '{month,from}', k #>> '{month,to}'], ARRAY['2026-03-31', '2026-03-31'], 'the month to date is the 31st');
  RETURN NEXT is(ARRAY[k #>> '{previous_month,from}', k #>> '{previous_month,to}'], ARRAY['2026-02-28', '2026-02-28'],
                 'both days clipped to the end of February');
  -- back to the file's year 2025
  PERFORM t.no_year();
  PERFORM t.must('kenza', $q$SELECT core.fiscal_year_open('2025', '2025-01-01', '2025-12-31')$q$);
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
  RETURN NEXT is(t.must('salma', 'SELECT first_day FROM home.cash_projection() WHERE week = 1'), '2025-06-20', 'the projection starts on it');
  PERFORM t.password('salma', 'right password');
  PERFORM t.run('anon', t.login('salma', 'wrong password'));
  PERFORM t.backdate('login_failure', interval '2 hours');
  RETURN NEXT is(t.admin() ->> 'failed_sign_ins', '1', 'a failed sign-in of 2 real hours ago');
END $$;

CREATE FUNCTION test."F9-7 each to-do lists its own"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid;
  i int;
BEGIN
  -- Youssef: 4 rejected; Salma: 1 rejected, 2 draft, 3 submitted (made in that order, so newest last)
  FOR i IN 1..4 LOOP
    d := t.submitted('2025-06-10', 'youssef');
    PERFORM t.must('kenza', format('SELECT core.draft_reject(%L, %s, ''Wrong account'')', d, (SELECT version FROM core.draft_entry WHERE id = d)));
  END LOOP;
  d := t.submitted('2025-06-10');
  PERFORM t.label(d, 'R1');
  PERFORM t.must('kenza', format('SELECT core.draft_reject(%L, %s, ''Wrong account'')', d, (SELECT version FROM core.draft_entry WHERE id = d)));
  PERFORM t.label(t.draft('2025-06-11'), 'D1');
  PERFORM t.label(t.draft('2025-06-12'), 'D2');
  FOR i IN 1..3 LOOP
    PERFORM t.label(t.submitted('2025-06-13'), 'S' || i);
  END LOOP;
  RETURN NEXT is(t.todo('salma'), 'rejected R1 | draft D2 | draft D1 | submitted S3 | submitted S2 | submitted S1', 'Salma: hers, newest first');
  RETURN NEXT is((SELECT count(*) FROM regexp_matches(t.todo('youssef'), 'rejected', 'g')), 4::bigint, 'Youssef: his 4');

  -- Hicham made one while he was an accountant: as finance manager he does not see it
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''accountant'', ''cover'')', t.uid('hicham')));
  PERFORM t.label(t.submitted('2025-06-14', 'hicham'), 'H1');
  PERFORM t.must('ilyas', format('SELECT core.user_set_role(%L, ''finance_manager'', ''back'')', t.uid('hicham')));
  RETURN NEXT is(t.todo('hicham', 'to_validate'), 'to_validate S1 | to_validate S2 | to_validate S3', 'Hicham: the others'', oldest first');
  RETURN NEXT is(t.todo('kenza', 'to_validate'), 'to_validate S1 | to_validate S2 | to_validate S3 | to_validate H1', 'Kenza: Hicham''s too');

  -- periods: only the first open month can close, and not with a live draft or a blocker in it; never the current month
  RETURN NEXT is(t.todo('kenza', 'to_close'), 'to_close 01', 'January only, while it is open');
  PERFORM t.close_upto('2025-04-01');
  RETURN NEXT is(t.todo('kenza', 'to_close'), 'to_close 05', 'then May, the ended month with no blocker');
  d := t.draft('2025-05-20');
  RETURN NEXT is(t.todo('kenza', 'to_close'), '', 'not with a live draft in it');
  PERFORM t.must('salma', format('SELECT core.draft_discard(%L)', d));
  UPDATE close.checklist_item SET active = true WHERE code = (SELECT min(code) FROM close.checklist_item WHERE scope = 'month');
  RETURN NEXT ok(cardinality(t.must('kenza', format('SELECT core.period_blockers(%s)', t.month('2025-05-01')))::text[]) > 0, 'May has a blocker');
  RETURN NEXT is(t.todo('kenza', 'to_close'), '', 'not with a blocker');
END $$;

CREATE FUNCTION test."F9-8 the auditor's week"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
  k jsonb;
  i int;
BEGIN
  FOR i IN 1..11 LOOP
    PERFORM t.run('kenza', t.close('2025-06-01'));
    IF i <= 9 THEN
      PERFORM t.backdate('refusal', interval '8 days');
    END IF;
  END LOOP;
  PERFORM t.must('salma', format('SELECT core.entry_reverse(%s)', t.posted('2025-06-11')));
  PERFORM t.reversed(e);
  PERFORM t.close_upto('2025-01-01');
  PERFORM t.must('kenza', format('SELECT core.period_reopen(%s, ''Late invoice'')', t.month('2025-01-01')));
  PERFORM t.must('salma', format('SELECT core.draft_discard(%L)', t.draft('2025-06-12')));
  k := t.auditor();
  RETURN NEXT is(k -> 'counts', '{"refusal": 2, "period_reopen": 1, "reversal": 1, "draft_discard": 1}'::jsonb,
                 '2 refusals of the last day, not the 9 of 8 days ago; a validated reversal, not a requested one');
  RETURN NEXT is((SELECT string_agg(x ->> 'kind', ' ') FROM jsonb_array_elements(k -> 'rows') x),
                 'draft_discard period_reopen reversal refusal refusal', 'the rows, newest first');
  RETURN NEXT is(k -> 'integrity', 'null'::jsonb, 'no integrity run: none');
  INSERT INTO ops.job_run (job, started_at, finished_at, status, detail) VALUES ('integrity', now(), now(), 'failed', '{}');
  RETURN NEXT is(t.auditor() #>> '{integrity,ok}', 'false', 'a failed last run: broken');
  RETURN NEXT is((t.run('ilyas', 'SELECT home.auditor_summary()')).code, '42501', 'not the sysadmin');
END $$;

CREATE FUNCTION test."F9-9 the sysadmin's day"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  k jsonb;
BEGIN
  PERFORM t.password('salma', 'right password');
  PERFORM t.run('anon', t.login('salma', 'wrong password'));
  PERFORM t.backdate('login_failure', interval '24 hours 1 minute');
  PERFORM t.run('anon', t.login('salma', 'wrong password', '10.0.0.2'));
  PERFORM t.backdate('login_failure', interval '23 hours 59 minutes');
  -- sessions: Ilyas's own, active; one of Salma's, expired
  UPDATE core.session SET revoked_at = now(), revoked_reason = 'admin' WHERE revoked_at IS NULL;
  INSERT INTO core.session (user_id, refresh_hash, expires_at, must_change_password)
  VALUES (t.uid('ilyas'), sha256('a'), now() + interval '8 hours', false),
         (t.uid('salma'), sha256('b'), now() - interval '1 minute', false);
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
    PERFORM t.run('anon', t.login('kenza', 'wrong password', '10.0.0.3'));
  END LOOP;
  PERFORM t.run('anon', t.login('kenza', 'wrong password', '10.0.0.3'));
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
          'auditor_summary auditor', 'admin_summary sysadmin'], 'the callers of F9.8');
  RETURN NEXT is_empty($q$SELECT oid::regprocedure FROM pg_proc WHERE pronamespace = 'home'::regnamespace AND (prosecdef OR provolatile <> 's')$q$,
                       'SECURITY INVOKER and STABLE');
  RETURN NEXT is((SELECT count(*) FROM pg_proc WHERE pronamespace = 'home'::regnamespace), 5::bigint, 'five functions');
  RETURN NEXT is_empty($q$SELECT p.oid::regprocedure FROM pg_proc p WHERE p.pronamespace = 'home'::regnamespace
                           AND has_function_privilege('public', p.oid, 'EXECUTE')$q$, 'no grant to PUBLIC');
  RETURN NEXT set_eq($q$
    SELECT p.proname || ' ' || r.rolname
      FROM pg_proc p CROSS JOIN pg_roles r
     WHERE p.pronamespace = 'home'::regnamespace AND r.rolname IN ('accountant', 'finance_manager', 'auditor', 'sysadmin', 'anon')
       AND has_function_privilege(r.oid, p.oid, 'EXECUTE') AND has_schema_privilege(r.oid, 'home', 'USAGE')$q$,
    ARRAY['kpis accountant', 'kpis finance_manager', 'cash_projection accountant', 'cash_projection finance_manager',
          'todo accountant', 'todo finance_manager', 'auditor_summary auditor', 'admin_summary sysadmin'],
    'the effective rights of every role on every function');
  RETURN NEXT is_empty($q$SELECT oid::regprocedure FROM pg_proc WHERE pronamespace = 'home'::regnamespace
                           AND NOT coalesce('default_transaction_isolation=repeatable read' = ANY (proconfig), false)$q$,
                       'each asks the API for one snapshot per call');
  RETURN NEXT is((t.run('omar', 'SELECT home.kpis()')).code, '42501', 'the auditor has no kpis');
  RETURN NEXT is((t.run('ilyas', 'SELECT home.todo()')).code, '42501', 'nor the sysadmin a to-do');
  PERFORM t.posted('2025-06-10', 500, '6131');
  RETURN NEXT is(t.kpis('kenza'), t.kpis('salma'), 'a finance manager''s figures are an accountant''s');
  RETURN NEXT is(t.must('kenza', 'SELECT json_agg(p ORDER BY week) FROM home.cash_projection() p'),
                 t.must('salma', 'SELECT json_agg(p ORDER BY week) FROM home.cash_projection() p'), 'and so is the projection');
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
  RETURN NEXT is(t.must('salma', 'SELECT concat_ws(''/'', ending_cash - inflow + outflow, overdue_inflow, overdue_outflow) FROM home.cash_projection() WHERE week = 1'),
                 '300.00/700.00/400.00', 'the projection opens on that cash; the open items are overdue');
  RETURN NEXT is((t.run('kenza', 'SELECT count(*) FROM home.todo()')).code, NULL, 'the to-do still answers');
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
    PERFORM t.must('kenza', format('SELECT core.draft_reject(%L, %s, ''Check'')', an, (SELECT version FROM core.draft_entry WHERE id = an)));
    RETURN NEXT is(t.balances(), '400.00/700.00/400.00 400.00 700.00/400.00', 'AN rejected: the same');
    RAISE EXCEPTION 'undo';
  EXCEPTION WHEN raise_exception THEN
  END;
  PERFORM t.must('kenza', t.approve(an));
  RETURN NEXT is(t.balances(), '400.00/700.00/400.00 400.00 700.00/400.00', 'AN posted: the same, carried by the entry and not twice');
END $$;

CREATE FUNCTION test."F9-14 a draft's time is when it entered its status"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d1 uuid := t.draft('2025-06-11', 'salma', 1000, 'D1');
  d2 uuid := t.draft('2025-06-12', 'salma', 1000, 'D2');
  w  timestamptz;
BEGIN
  PERFORM t.must('salma', format('UPDATE core.draft_entry SET piece_ref = ''P-2'' WHERE id = %L', d1));
  RETURN NEXT is(t.todo('salma'), 'draft D2 | draft D1', 'an edit does not move a draft up');
  RETURN NEXT is(t.must('salma', format('SELECT at FROM home.todo() WHERE draft_id = %L', d1))::timestamptz,
                 (SELECT created_at FROM core.draft_entry WHERE id = d1), 'D1 shows when it was made');
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d1));
  w := clock_timestamp();
  PERFORM t.must('salma', format('SELECT core.draft_withdraw(%L)', d1));
  RETURN NEXT is(t.todo('salma'), 'draft D1 | draft D2', 'withdrawn, it is the newest draft');
  RETURN NEXT ok(t.must('salma', format('SELECT at FROM home.todo() WHERE draft_id = %L', d1))::timestamptz > w, 'its time is the withdrawal''s');
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d2));
  RETURN NEXT is(t.must('kenza', format('SELECT at FROM home.todo() WHERE draft_id = %L', d2))::timestamptz,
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
