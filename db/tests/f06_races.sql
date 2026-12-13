-- TVA tests where two users act at the same moment (P4.1). They commit, so this file has its own data.

UPDATE core.company SET ice = '000000000000291', if_number = '1234567', rc_number = '89012', address = '1 Rue Atlas', city = 'Casablanca',
                        demo_today = '2025-08-10';
INSERT INTO core.party (kind, name, is_professional, ice) VALUES ('customer', 'Souk', true, '000000000000388');

CREATE FUNCTION t.today(d date) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  UPDATE core.company SET demo_today = d;
END;

CREATE FUNCTION t.post_draft(d uuid) RETURNS bigint
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('kenza', t.approve(d))::bigint;
END
$$;

-- A sale of 1 000,00 HT at T20 to Souk dated `sold`, paid by transfer on `paid`, then the month's return prepared
-- and its settlement submitted, and a cash sale dated `cash` submitted. Returns 'settlement draft,cash sale draft'.
CREATE FUNCTION t.month_ready(sold date, paid date, cash date) RETURNS text
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := t.must('salma', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'sale', 'party_id', t.party('Souk'),
              'invoice_date', sold, 'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1,
              'unit_price', 1000, 'tva_code', 'T20', 'account_no', '7111')))))::uuid;
  r json;
  h uuid;
BEGIN
  PERFORM t.post_draft((SELECT draft_id FROM inv.invoice WHERE id = i));
  PERFORM t.post_draft(t.must('salma', format('SELECT inv.payment_draft(%L, %L, ''transfer'', ''VIR-1'', NULL, NULL, %L)', t.party('Souk'),
            jsonb_build_array(jsonb_build_object('invoice_id', i)), paid))::uuid);
  r := t.must('salma', format('SELECT tva.prepare(%L, %L)', date_trunc('month', sold), (date_trunc('month', sold) + interval '1 month - 1 day')::date))::json;
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', r ->> 'draft_id'));
  h := t.must('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (''CAI'', %L, ''Cash sale'', ''CS-1'') RETURNING id', cash));
  PERFORM t.must('salma', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code) VALUES
    (%1$L, 1, '5161', 120, 0, NULL), (%1$L, 2, '7111', 0, 100, 'T20'), (%1$L, 3, '4455', 0, 20, 'T20')$q$, h));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', h));
  RETURN (r ->> 'draft_id') || ',' || h;
END
$$;

CREATE FUNCTION test."F6-29 two prepares of one period at the same moment give one return"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r record;
BEGIN
  r := t.race('salma', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$, 'youssef', $q$SELECT tva.prepare('2025-06-01', '2025-06-30')$q$);
  RETURN NEXT ok(r.blocked, 'the second waited for the first');
  RETURN NEXT is((r.first).code, NULL, 'the first prepares');
  RETURN NEXT is((r.second).code, 'SYNC-TVA-04', 'the second is refused');
  RETURN NEXT is((SELECT count(*) FROM tva.return WHERE period_from = '2025-06-01'), 1::bigint, 'one return');
END $$;

CREATE FUNCTION test."F6-37 a settlement and a TVA line validated at the same moment never deadlock"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  ds text[];
  r  record;
  d  text;
BEGIN
  PERFORM t.connect('s');
  -- The settlement first: the cash sale waits, then meets the lock.
  ds := string_to_array(btrim((t.on('s', 'postgres', $q$SELECT t.month_ready('2025-07-10', '2025-07-20', '2025-07-25')$q$)).value, '"'), ',');
  r := t.race('kenza', t.approve(ds[1]::uuid), 'hicham', t.approve(ds[2]::uuid));
  RETURN NEXT ok(r.blocked, 'the cash sale waited for the settlement');
  RETURN NEXT is((r.first).code, NULL, 'the settlement posts');
  RETURN NEXT is((r.second).code, 'SYNC-TVA-01', 'the cash sale meets the lock');
  -- The TVA line first: the settlement waits, then sees it.
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.today('2025-09-10')$q$);
  ds := string_to_array(btrim((t.on('s', 'postgres', $q$SELECT t.month_ready('2025-08-05', '2025-08-10', '2025-08-25')$q$)).value, '"'), ',');
  PERFORM t.disconnect('s');
  r := t.race('hicham', t.approve(ds[2]::uuid), 'kenza', t.approve(ds[1]::uuid));
  RETURN NEXT ok(r.blocked, 'the settlement waited for the cash sale');
  RETURN NEXT is((r.first).code, NULL, 'the cash sale posts');
  RETURN NEXT is((r.second).code, 'SYNC-TVA-03', 'the settlement sees it and asks for a refresh');
  -- F6.39 GUARD: refreshed, the settlement waits for a TVA line under way before it inserts any line of its own.
  PERFORM t.connect('s');
  PERFORM t.on('s', 'salma', format('SELECT core.draft_withdraw(%L)', ds[1]));
  d := (t.on('s', 'salma', format('SELECT tva.refresh(%L)', (SELECT id FROM tva.return WHERE draft_id = ds[1]::uuid)))).value::json ->> 'draft_id';
  PERFORM t.on('s', 'salma', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.disconnect('s');
  PERFORM t.connect('a', 'b');
  PERFORM dblink_exec('a', 'BEGIN');
  PERFORM * FROM dblink('a', $q$SELECT 1 FROM pg_advisory_xact_lock_shared(hashtext('tva'))$q$) x(v int);
  PERFORM dblink_send_query('b', t.call('kenza', t.approve(d::uuid)));
  RETURN NEXT ok(t.waits('b', 'kenza'), 'the settlement waits');
  RETURN NEXT is_empty(format($q$SELECT 1 FROM pg_locks k JOIN pg_stat_activity s ON s.pid = k.pid
                                  WHERE s.application_name IN ('race_b', 'u:' || %L) AND k.relation = 'core.entry_line'::regclass
                                    AND k.mode = 'RowExclusiveLock'$q$, t.uid('kenza')), 'with no line of its own inserted');
  PERFORM dblink_exec('a', 'COMMIT');
  RETURN NEXT is((t.result_of('b')).code, NULL, 'then it posts');
  PERFORM t.disconnect('a', 'b');
END $$;

CREATE FUNCTION test."F6-56 a match under way when a nil return is prepared is waited for"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  i  uuid;
  e  bigint;
  r  record;
BEGIN
  PERFORM t.connect('s');
  PERFORM t.on('s', 'postgres', $q$SELECT t.today('2025-10-10')$q$);
  -- A sale of 1 200,00 TTC in September and its transfer, not matched: September is a nil return under encaissements.
  i := btrim((t.on('s', 'salma', format('SELECT inv.invoice_create(%L)', jsonb_build_object('kind', 'sale', 'party_id', t.party('Souk'),
         'invoice_date', '2025-09-10', 'items', jsonb_build_array(jsonb_build_object('description', 'Goods', 'quantity', 1,
         'unit_price', 1000, 'tva_code', 'T20', 'account_no', '7111')))))).value, '"');
  PERFORM t.on('s', 'postgres', format('SELECT t.post_draft(%L)', (SELECT draft_id FROM inv.invoice WHERE id = i)));
  e := (t.on('s', 'postgres', format('SELECT t.post_draft(t.must(%L, %L)::uuid)', 'salma', format('SELECT core.draft_from_template(%L, %L)', 'CUST_PAY',
         jsonb_build_object('date', '2025-09-20', 'party_id', t.party('Souk'), 'piece_ref', 'VIR-56', 'amount', 1200))))).value::bigint;
  PERFORM t.disconnect('s');
  r := t.race('salma', format('SELECT inv.allocate(%s, %s, 1200)',
                              (SELECT party_line_id FROM inv.v_invoice WHERE id = i),
                              (SELECT id FROM core.entry_line WHERE entry_id = e AND account_no = '3421')),
              'youssef', $q$SELECT tva.prepare('2025-09-01', '2025-09-30')$q$);
  RETURN NEXT ok(r.blocked, 'the prepare waits for the match');
  RETURN NEXT is((r.second).code, NULL, 'then prepares');
  RETURN NEXT ok((r.second).value::json ->> 'draft_id' IS NOT NULL, 'a return with its settlement, not a nil one');
  RETURN NEXT is((SELECT count(*) FROM tva.lock WHERE period_from = '2025-09-01'), 0::bigint, 'not validated');
END $$;

-- A second connection holding the `tva` lock as `mode`, until COMMIT on it.
CREATE FUNCTION t.hold_tva(con text, mode text) RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.connect(con);
  PERFORM dblink_exec(con, 'BEGIN');
  PERFORM * FROM dblink(con, format('SELECT 1 FROM %s(hashtext(%L))', mode, 'tva')) x(v int);
END
$$;

-- The locks a waiting call holds: `kind` advisory (classid.objid) or a relation name.
CREATE FUNCTION t.holds(con text, who text, what text) RETURNS boolean
  LANGUAGE sql
  RETURN EXISTS (SELECT 1 FROM pg_locks k JOIN pg_stat_activity s ON s.pid = k.pid
                  WHERE s.application_name IN ('race_' || con, 'u:' || t.uid(who)) AND k.granted
                    AND CASE WHEN what LIKE 'advisory %' THEN k.locktype = 'advisory' AND k.classid || '.' || k.objid = split_part(what, ' ', 2)
                             ELSE k.relation = what::regclass AND k.mode = 'RowExclusiveLock' END);

CREATE FUNCTION test."F6-80 payment evidence waits for a return being stored"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e text;
BEGIN
  PERFORM t.connect('s');
  e := (t.on('s', 'postgres', format('SELECT t.post_draft(t.must(%L, %L)::uuid)', 'salma', format('SELECT core.draft_from_template(%L, %L)', 'SUPP_PAY',
         jsonb_build_object('date', '2025-10-03', 'party_id', t.party('Atlas'), 'piece_ref', 'CHQ-80', 'amount', 100))))).value;
  PERFORM t.disconnect('s');
  PERFORM t.hold_tva('a', 'pg_advisory_xact_lock');
  PERFORM t.connect('b');
  PERFORM dblink_send_query('b', t.call('salma', format($q$SELECT inv.payment_evidence_add(%s, 'cheque', 'CHQ-80')$q$, e)));
  RETURN NEXT ok(t.waits('b', 'salma'), 'it waits');
  RETURN NEXT ok(NOT t.holds('b', 'salma', 'inv.payment'), 'before writing its record');
  PERFORM dblink_exec('a', 'COMMIT');
  RETURN NEXT is((t.result_of('b')).code, NULL, 'then adds it');
  PERFORM t.disconnect('a', 'b');
END $$;

CREATE FUNCTION test."F6-81 a TVA line waits for a settlement before it takes its entry number"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d text;
BEGIN
  PERFORM t.connect('s');
  d := (t.on('s', 'salma', $q$INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES ('OD', '2025-10-05', 'By hand', 'H-81') RETURNING id$q$)).value;
  PERFORM t.on('s', 'salma', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code) VALUES
    (%1$L, 1, '5161', 120, 0, NULL), (%1$L, 2, '7111', 0, 100, 'T20'), (%1$L, 3, '4455', 0, 20, 'T20')$q$, d));
  PERFORM t.on('s', 'salma', format('SELECT core.draft_submit(%L)', d));
  PERFORM t.disconnect('s');
  PERFORM t.hold_tva('a', 'pg_advisory_xact_lock');
  PERFORM t.connect('b');
  PERFORM dblink_send_query('b', t.call('kenza', t.approve(d::uuid)));
  RETURN NEXT ok(t.waits('b', 'kenza'), 'it waits');
  RETURN NEXT ok(NOT t.holds('b', 'kenza', 'core.entry'), 'before numbering its entry');
  PERFORM dblink_exec('a', 'COMMIT');
  RETURN NEXT is((t.result_of('b')).code, NULL, 'then posts');
  PERFORM t.disconnect('a', 'b');
END $$;

CREATE FUNCTION test."F6-82 refresh waits for the TVA lock before it discards"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r uuid := (SELECT id FROM tva.return WHERE period_from = '2025-09-01');   -- prepared by Youssef in F6-56
BEGIN
  PERFORM t.hold_tva('a', 'pg_advisory_xact_lock_shared');
  PERFORM t.connect('b');
  PERFORM dblink_send_query('b', t.call('youssef', format('SELECT tva.refresh(%L)', r)));
  RETURN NEXT ok(t.waits('b', 'youssef'), 'it waits');
  RETURN NEXT ok(NOT t.holds('b', 'youssef', 'advisory 1.2'), 'before it takes the audit chain');
  PERFORM dblink_exec('a', 'COMMIT');
  RETURN NEXT is((t.result_of('b')).code, NULL, 'then refreshes');
  PERFORM t.disconnect('a', 'b');
END $$;

CREATE FUNCTION test."F6-83 closing a month waits for a return being prepared"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.connect('a', 'b');
  PERFORM dblink_exec('a', 'BEGIN');
  PERFORM * FROM dblink('a', $q$SELECT 1 FROM pg_advisory_xact_lock(hashtext('tva_return'))$q$) x(v int);
  PERFORM dblink_send_query('b', t.call('kenza', t.close('2025-01-31')));
  RETURN NEXT ok(t.waits('b', 'kenza'), 'the close check waits');
  PERFORM dblink_exec('a', 'COMMIT');
  RETURN NEXT is((t.result_of('b')).code, NULL, 'then closes');
  PERFORM t.disconnect('a', 'b');
END $$;
