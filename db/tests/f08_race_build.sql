-- Two builds of the opening entries at the same moment (F8.13). It commits, so it has a file of its own.

-- t.run as a user, with the plugin role close calls core with.
CREATE FUNCTION t.call_as(who text, statement text, db_role name) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('SELECT * FROM t.run(%L, %L, %L)', who, statement, db_role);

CREATE FUNCTION test."F8-11 two builds of one year's opening entries give one draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  build   text := format('SELECT core.draft_create_system(%s)', (SELECT id FROM core.fiscal_year WHERE label = '2025'));
  first   t.result;
  second  t.result;
  blocked boolean;
BEGIN
  -- 2025 with one entry, closed; 2026 open (as t.opening_draft, without the draft)
  PERFORM t.connect('s', 'a', 'b');
  PERFORM t.on('s', 'postgres', $q$SELECT t.posted('2025-06-10')$q$);
  PERFORM dblink_exec('s', $q$
    UPDATE core.period SET status = 'closed', closed_at = now() WHERE fiscal_year_id = (SELECT id FROM core.fiscal_year WHERE label = '2025');
    UPDATE core.fiscal_year SET status = 'closed', closed_at = now() WHERE label = '2025';
    INSERT INTO core.fiscal_year (label, starts_on, ends_on) VALUES ('2026', '2026-01-01', '2026-12-31');
    INSERT INTO core.period (fiscal_year_id, starts_on, ends_on)
    SELECT (SELECT id FROM core.fiscal_year WHERE label = '2026'), m::date, (m + interval '1 month - 1 day')::date
      FROM generate_series('2026-01-01'::timestamp, '2026-12-01', '1 month') m;
    UPDATE core.company SET demo_today = '2026-01-05'$q$);
  PERFORM dblink_exec('a', 'BEGIN');
  first := (SELECT (r.value, r.code, r.message, r.detail)::t.result
              FROM dblink('a', t.call_as('kenza', build, 'sync_close')) r(value text, code text, message text, detail text));
  PERFORM dblink_send_query('b', t.call_as('hicham', build, 'sync_close'));
  blocked := t.waits('b', 'hicham');
  PERFORM dblink_exec('a', 'COMMIT');
  second := t.result_of('b');
  PERFORM t.disconnect('s', 'a', 'b');
  RETURN NEXT ok(blocked, 'the second waits for the first');
  RETURN NEXT is(first.code, NULL, 'the first builds the draft');
  RETURN NEXT is(second.code, 'SYNC-REF-02', 'the second is refused as already existing');
  RETURN NEXT is((SELECT string_agg(status::text, ',') FROM core.draft_entry WHERE journal_code = 'AN'), 'submitted', 'one submitted AN draft');
  RETURN NEXT is((SELECT string_agg(account_no || CASE WHEN debit > 0 THEN ' D ' || debit ELSE ' C ' || credit END, ' | ' ORDER BY line_no)
                    FROM core.draft_line WHERE draft_id = first.value::uuid), '5141 C 1000.00 | 1181 D 1000.00', 'with its lines');
END $$;
