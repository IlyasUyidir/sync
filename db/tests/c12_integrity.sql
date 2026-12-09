-- `ledger ok, audit ok`, or the first bad id.
CREATE FUNCTION t.integrity() RETURNS text
  LANGUAGE sql
  RETURN t.must('omar', $q$SELECT string_agg(chain || ' ' || CASE WHEN ok THEN 'ok' ELSE first_bad_id::text END, ', ' ORDER BY chain DESC)
                             FROM core.verify_integrity()$q$);

-- What only a superuser can do: change rows with every trigger switched off.
CREATE FUNCTION t.tamper(statement text) RETURNS void
  LANGUAGE plpgsql AS $$
BEGIN
  SET LOCAL session_replication_role = replica;
  EXECUTE statement;
  SET LOCAL session_replication_role = origin;
END $$;

CREATE FUNCTION test."C12-1 a fresh database passes"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((SELECT count(*) FROM core.entry), 0::bigint, 'no entry yet');
  RETURN NEXT is(t.integrity(), 'ledger ok, audit ok', 'both chains');
END $$;

CREATE FUNCTION test."C12-2 a changed amount names its entry"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1 bigint := t.posted('2025-06-10');
  e2 bigint := t.posted('2025-06-11');
  e3 bigint := t.posted('2025-06-12');
BEGIN
  RETURN NEXT is(t.integrity(), 'ledger ok, audit ok', 'before');
  PERFORM t.tamper(format('UPDATE core.entry_line SET debit = debit + 0.01 WHERE entry_id = %s AND line_no = 1', e2));
  RETURN NEXT is(t.integrity(), format('ledger %s, audit ok', e2), 'after');
END $$;

CREATE FUNCTION test."C12-3 a changed audit row is named"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  id bigint;
BEGIN
  PERFORM t.posted('2025-06-10');
  SELECT x.id INTO id FROM core.audit_log x WHERE x.action = 'draft_submit';
  PERFORM t.tamper(format('UPDATE core.audit_log SET user_email = ''omar@sync.test'' WHERE id = %s', id));
  RETURN NEXT is(t.integrity(), format('ledger ok, audit %s', id), 'named');
END $$;

-- Text with quotes, separators, accents and line breaks; then a check under other session settings (C12.7).
CREATE FUNCTION test."C12-4 a thousand random entries recompute"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  y    int := (SELECT id FROM core.fiscal_year);
  odd  text[] := ARRAY['plain', 'a|b', 'it''s', 'back\slash', E'two\nlines', 'reçu n° 5 – été', '', '%L', 'عقد'];
  d    uuid;
  e    bigint;
  m    numeric;
BEGIN
  PERFORM setseed(0.42);
  SET CONSTRAINTS ALL DEFERRED;
  PERFORM set_config('sync.audited', 'on', true);
  FOR i IN 1..1000 LOOP
    INSERT INTO core.draft_entry (journal_code, entry_date, label, created_by) VALUES ('OD', '2025-06-01', 'x', t.uid('salma')) RETURNING id INTO d;
    INSERT INTO core.entry (fiscal_year_id, journal_code, number, entry_date, label, piece_ref, draft_id, meta, created_by, validated_by, validated_at)
    VALUES (y, 'OD', i, date '2025-01-01' + (random() * 179)::int, odd[1 + (random() * 8)::int], odd[1 + (random() * 8)::int], d,
            jsonb_build_object('inv', jsonb_build_object('n', random(), 't', odd[1 + (random() * 8)::int])),
            t.uid('salma'), t.uid('kenza'), clock_timestamp())
    RETURNING id INTO e;
    m := round((random() * 99999)::numeric + 0.01, 2);
    INSERT INTO core.entry_line (entry_id, line_no, account_no, party_id, label, tax_code, debit, credit)
    VALUES (e, 1, '6131', NULL, odd[1 + (random() * 8)::int], 'T20', m, 0),
           (e, 2, '4411', t.party('Atlas'), NULL, NULL, 0, m);
  END LOOP;
  SET CONSTRAINTS ALL IMMEDIATE;
  RETURN NEXT is((SELECT count(*) FROM core.entry_seal), 1000::bigint, '1 000 seals');
  RETURN NEXT is(t.integrity(), 'ledger ok, audit ok', 'recomputed');
  SET LOCAL DateStyle = 'German, DMY';
  SET LOCAL TimeZone = 'Asia/Tokyo';
  SET LOCAL extra_float_digits = 0;
  SET LOCAL bytea_output = 'escape';
  SET LOCAL standard_conforming_strings = off;
  SET LOCAL quote_all_identifiers = on;
  RETURN NEXT is(t.integrity(), 'ledger ok, audit ok', 'under other session settings');
END $$;

CREATE FUNCTION test."C12-5 a missing seal is a gap, a skipped id is not"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1 bigint := t.posted('2025-06-10');
  e2 bigint;
  e3 bigint;
BEGIN
  BEGIN
    PERFORM t.posted('2025-06-11');
    RAISE EXCEPTION USING ERRCODE = 'ZZ001';
  EXCEPTION WHEN SQLSTATE 'ZZ001' THEN NULL;
  END;
  e2 := t.posted('2025-06-12');
  e3 := t.posted('2025-06-13');
  RETURN NEXT is(e2, e1 + 2, 'the rolled-back validation used an id');
  RETURN NEXT is(t.integrity(), 'ledger ok, audit ok', 'that is not a gap');
  PERFORM t.tamper(format('DELETE FROM core.entry_seal WHERE entry_id = %s', e2));
  RETURN NEXT is(t.integrity(), format('ledger %s, audit ok', e3), 'a deleted seal breaks the link of the next one');
END $$;

CREATE FUNCTION test."C12-7 the first link of each chain has a hash"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  PERFORM t.posted('2025-06-10');
  RETURN NEXT results_eq('SELECT prev_hash IS NULL, length(hash) FROM core.entry_seal ORDER BY id LIMIT 1', 'VALUES (true, 32)', 'first seal');
  RETURN NEXT results_eq('SELECT prev_hash IS NULL, length(hash) FROM core.audit_log ORDER BY id LIMIT 1', 'VALUES (true, 32)', 'first audit row');
  RETURN NEXT is((SELECT count(*) FROM core.audit_log WHERE prev_hash IS NULL), 1::bigint, 'no other row starts a chain');
END $$;

CREATE FUNCTION test."C12-8 a cut tail shows only against a stored head"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e1   bigint := t.posted('2025-06-10');
  e2   bigint := t.posted('2025-06-11');
  head text := 'SELECT seal_id || '' '' || encode(hash, ''hex'') FROM core.chain_head()';
  kept text := t.must('omar', head);
  held text := 'SELECT count(*) FROM core.entry_seal WHERE id || '' '' || encode(hash, ''hex'') = %L';
  n    int;
BEGIN
  EXECUTE format(held, kept) INTO n;
  RETURN NEXT is(n, 1, 'the stored head is in the chain');
  PERFORM t.tamper(format('DELETE FROM core.entry_seal WHERE entry_id = %s', e2));
  PERFORM t.tamper(format('DELETE FROM core.entry_line WHERE entry_id = %s', e2));
  PERFORM t.tamper(format('DELETE FROM core.entry WHERE id = %s', e2));
  RETURN NEXT is(t.integrity(), 'ledger ok, audit ok', 'the check alone sees nothing');
  EXECUTE format(held, kept) INTO n;
  RETURN NEXT is(n, 0, 'the stored head is gone');
END $$;

CREATE FUNCTION test."C12-9 who gets the chain head"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e   bigint := t.posted('2025-06-10');
  who text;
BEGIN
  FOREACH who IN ARRAY ARRAY['omar', 'salma', 'kenza'] LOOP
    RETURN NEXT is(t.must(who, 'SELECT hash FROM core.chain_head()'), (SELECT hash::text FROM core.entry_seal WHERE entry_id = e), who);
  END LOOP;
  RETURN NEXT is((t.run('ilyas', 'SELECT core.chain_head()')).code, '42501', 'the sysadmin is refused');
  FOREACH who IN ARRAY ARRAY['ilyas', 'salma', 'kenza'] LOOP
    RETURN NEXT is((t.run(who, 'SELECT core.verify_integrity()')).code, '42501', who || ' cannot run the check');
  END LOOP;
  RETURN NEXT is((t.run('sync_ops', 'SELECT bool_and(ok) FROM core.verify_integrity()')).value, 'true', 'the nightly job can');
END $$;

CREATE FUNCTION test."C12-10 the seal exists once validation returns"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  e bigint := t.posted('2025-06-10');
BEGIN
  RETURN NEXT is((SELECT count(*) FROM core.entry_seal WHERE entry_id = e), 1::bigint, 'sealed before commit');
  RETURN NEXT ok((SELECT s.sealed_at < a.at FROM core.entry_seal s, core.audit_log a
                   WHERE s.entry_id = e AND a.action = 'entry_validate' AND a.object_id = e::text), 'seal first, then audit');
END $$;

CREATE FUNCTION test."C12-11 the sysadmin sees only ok or broken, and when"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  heads jsonb := '{"heads": {"ledger": [4, "ab"], "audit": [9, "cd"]}, "rows": 12}';
BEGIN
  INSERT INTO ops.job_run (job, started_at, finished_at, status, detail) VALUES
    ('integrity', '2025-06-27 02:00', '2025-06-27 02:01', 'ok', heads),
    ('integrity', '2025-06-28 02:00', '2025-06-28 02:01', 'failed', heads),
    ('integrity', '2025-06-29 02:00', NULL, 'running', '{}');
  RETURN NEXT is(t.must('ilyas', $q$SELECT ok || ' ' || to_char(checked_at AT TIME ZONE 'UTC', 'DD HH24:MI') FROM core.v_chain_status$q$),
                 'false 28 02:01', 'the last finished check');
  RETURN NEXT is((SELECT array_agg(attname::text ORDER BY attnum) FROM pg_attribute WHERE attrelid = 'core.v_chain_status'::regclass AND attnum > 0),
                 ARRAY['ok', 'checked_at'], 'nothing else');
  INSERT INTO ops.job_run (job, started_at, finished_at, status, detail) VALUES ('backup', now(), now(), 'ok', heads);
  RETURN NEXT is(t.must('ilyas', $q$SELECT string_agg(job || ' ' || status || ' ' || detail::text, ', ' ORDER BY job) FROM ops.v_job_last$q$),
                 'backup ok {"rows": 12}, integrity running {}', 'no head in the job list');
END $$;
