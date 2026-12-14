-- A TVA return prepared while its year closes (F8.7, F6.61). It commits, so it has a file of its own.

CREATE FUNCTION test."F8-19 a TVA return and the annual close of its year take turns"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r record;
BEGIN
  PERFORM t.connect('s');
  PERFORM dblink_exec('s', $q$UPDATE core.company SET demo_today = '2026-01-10'$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.close_upto('2025-12-31')$q$);

  -- The annual close first: the prepare waits, then finds the year closed.
  r := t.race('kenza', format('SELECT close.year_close(%s)', (SELECT id FROM core.fiscal_year WHERE label = '2025')),
              'salma', $q$SELECT tva.prepare('2025-12-01', '2025-12-31')$q$);
  RETURN NEXT ok(r.blocked, 'the prepare waits for the annual close');
  RETURN NEXT is((r.first).code, NULL, 'the annual close succeeds');
  RETURN NEXT is((r.second).code, 'SYNC-ECR-07', 'then the prepare is refused');
  RETURN NEXT is((SELECT status FROM core.fiscal_year WHERE label = '2025') || ' ' ||
                 (SELECT count(*) FROM tva.return WHERE period_to = '2025-12-31') || ' ' ||
                 (SELECT count(*) FROM core.audit_log WHERE category = 'refusal' AND action = 'tva_prepare' AND object_id = '2025-12-01/2025-12-31'),
                 'closed 0 1', 'committed: 2025 closed, no December return, one refusal row');

  -- 2026 with a cash sale in December, every month closed before any return.
  PERFORM dblink_exec('s', $q$UPDATE core.company SET demo_today = '2026-12-20'$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.sale_on('2026-12-11')$q$);
  PERFORM dblink_exec('s', $q$UPDATE core.company SET demo_today = '2027-01-10'$q$);
  PERFORM t.on('s', 'postgres', $q$SELECT t.close_upto('2026-12-31')$q$);

  -- The prepare first: the annual close waits, then sees a return to validate.
  r := t.race('salma', $q$SELECT tva.prepare('2026-12-01', '2026-12-31')$q$,
              'kenza', format('SELECT close.year_close(%s)', (SELECT id FROM core.fiscal_year WHERE label = '2026')));
  RETURN NEXT ok(r.blocked, 'the annual close waits for the prepare');
  RETURN NEXT is((r.first).code, NULL, 'the return is prepared');
  RETURN NEXT is((r.second).code, 'SYNC-CLO-01', 'then the annual close is refused');
  RETURN NEXT ok((r.second).message LIKE '%12/2026: TVA return for 12/2026 is not validated%', 'naming the return: ' || (r.second).message);
  RETURN NEXT is((SELECT status FROM core.fiscal_year WHERE label = '2026') || ' ' ||
                 (SELECT count(*) FROM core.fiscal_year WHERE starts_on > '2026-12-31') || ' ' ||
                 (SELECT count(*) FROM tva.return x JOIN core.draft_entry d ON d.id = x.draft_id
                   WHERE x.period_to = '2026-12-31' AND d.status IN ('draft', 'submitted')) || ' ' ||
                 (SELECT count(*) FROM tva.lock WHERE period_to = '2026-12-31'),
                 'open 0 1 0', 'committed: 2026 open, no 2027, one December return with a live settlement, no lock');
  PERFORM t.disconnect('s');
END $$;

-- A cash sale with TVA dated `day`: D 5161 120, C 7111 100 and C 4455 20 at T20.
CREATE FUNCTION t.sale_on(day date) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (''CAI'', %L, ''Cash sale'', ''T-1'') RETURNING id', day));
BEGIN
  PERFORM t.must('salma', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code)
    VALUES (%1$L, 1, '5161', 120, 0, NULL), (%1$L, 2, '7111', 0, 100, 'T20'), (%1$L, 3, '4455', 0, 20, 'T20')$q$, d));
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('kenza', t.approve(d))::bigint;
END
$$;
