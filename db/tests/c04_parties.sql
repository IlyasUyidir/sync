-- `ice` and `more` are SQL text; ICEs of this file are multiples of 97 written on 15 digits.
CREATE FUNCTION t.add_party(name text, ice text, days int DEFAULT 60, decree text DEFAULT NULL, professional boolean DEFAULT true) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('INSERT INTO core.party (kind, name, is_professional, ice, payment_terms_days, sector_decree_ref) VALUES (''both'', %L, %L, %L, %s, %L)',
                name, professional, ice, days, decree);

CREATE FUNCTION test."C4-1 a professional party has a 15-digit ICE"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('aya', t.add_party('A', '00000000000194'))).code, 'SYNC-REF-03', '14 digits');
  RETURN NEXT is((t.run('aya', t.add_party('A', '00000000000019A'))).code, 'SYNC-REF-03', 'a letter');
  RETURN NEXT is((t.run('aya', t.add_party('A', NULL))).code, 'SYNC-REF-03', 'none');
  RETURN NEXT is((t.run('aya', t.add_party('A', NULL, 60, NULL, false))).code, NULL, 'none, not professional');
  RETURN NEXT is((t.run('aya', t.add_party('A', '000000000000194'))).code, NULL, '15 digits');
END $$;

CREATE FUNCTION test."C4-2 a party edit is audited, old and new"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  last bigint := (SELECT max(id) FROM core.audit_log);
BEGIN
  PERFORM t.must('aya', $q$UPDATE core.party SET name = 'Atlas Trading', payment_terms_days = 30 WHERE name = 'Atlas'$q$);
  RETURN NEXT results_eq(
    format('SELECT action, before ->> ''name'', after ->> ''name'', before ->> ''payment_terms_days'', after ->> ''payment_terms_days'' FROM core.audit_log WHERE id > %s', last),
    $q$VALUES ('party_update', 'Atlas', 'Atlas Trading', '60', '30')$q$, 'one row');
END $$;

CREATE FUNCTION test."C4-3 payment terms have a limit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('aya', t.add_party('A', '000000000000194', 181, 'Decree 1'))).code, 'SYNC-REF-06', '181 days');
  RETURN NEXT is((t.run('aya', t.add_party('A', '000000000000194', 150))).code, 'SYNC-REF-06', '150 without a decree');
  RETURN NEXT is((t.run('aya', t.add_party('A', '000000000000194', -1))).code, 'SYNC-REF-06', 'below 0');
  RETURN NEXT is((t.run('aya', t.add_party('A', '000000000000194', 180, 'Decree 1'))).code, NULL, '180 with a decree');
  RETURN NEXT is((t.run('aya', t.add_party('B', '000000000000291', 120))).code, NULL, '120 without');
END $$;

CREATE FUNCTION test."C4-4 a party with a balance stays active"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  off text := $q$UPDATE core.party SET active = false WHERE name = 'Atlas'$q$;
  e   bigint := t.purchased('Atlas');
  r   t.result := t.run('aya', off);
BEGIN
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REF-05 Party still has a balance of −120,00', 'refused');
  PERFORM t.reversed(e);
  RETURN NEXT is((t.run('aya', off)).code, NULL, 'allowed at zero');
END $$;

CREATE FUNCTION test."C4-5 an ICE with a wrong key is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('aya', t.add_party('A', '000000000000195'))).code, 'SYNC-REF-09', 'a party');
  RETURN NEXT is((t.run('ilyas', $q$SELECT core.company_update('{"ice": "000000000000195"}')$q$)).code, 'SYNC-REF-09', 'the company');
END $$;

CREATE FUNCTION test."C4-6 an ICE belongs to one active party"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result := t.run('aya', t.add_party('Copy', '000000000000097'));
BEGIN
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REF-02 Already exists: Atlas has this ICE', 'names the party');
  PERFORM t.must('aya', $q$UPDATE core.party SET active = false WHERE name = 'Atlas'$q$);
  RETURN NEXT is((t.run('aya', t.add_party('Copy', '000000000000097'))).code, NULL, 'free once that one is inactive');
  RETURN NEXT is((t.run('aya', $q$UPDATE core.party SET active = true WHERE name = 'Atlas'$q$)).code, 'SYNC-REF-02', 'which then cannot come back');
END $$;

CREATE FUNCTION test."C4-8 a party is made in one call"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  add  text := 'SELECT core.party_create(%L)';
  n    bigint;
  last bigint;
  made uuid;
  bad  text[];
BEGIN
  PERFORM t.must('aya', 'SELECT 1');
  last := (SELECT max(a.id) FROM core.audit_log a);
  made := t.must('aya', format(add, '{"kind": "supplier", "name": "  Garage Tilila ", "ice": "000 000 000 000 194", "city": "Agadir"}'))::uuid;
  RETURN NEXT is((SELECT concat_ws('|', p.kind, p.name, p.ice, p.is_professional, p.payment_terms_days, p.city, p.active, p.created_by = t.uid('aya')) FROM core.party p WHERE p.id = made),
                 'supplier|Garage Tilila|000000000000194|t|60|Agadir|t|t', 'its fields');
  RETURN NEXT is((SELECT string_agg(a.action || ' ' || a.object_id, ',') FROM core.audit_log a WHERE a.id > last), 'party_insert ' || made, 'one audit row');
  made := t.must('ilyas', format(add, '{"kind": "both", "name": "Hammou", "ice": " ", "payment_terms_days": "0"}'))::uuid;
  RETURN NEXT is((SELECT concat_ws('|', p.is_professional, coalesce(p.ice::text, 'none'), p.payment_terms_days) FROM core.party p WHERE p.id = made), 'f|none|0', 'without an ICE, not professional');
  n := (SELECT count(*) FROM core.party);
  FOREACH bad SLICE 1 IN ARRAY ARRAY[
    ['SYNC-REF-03', '{"kind": "supplier", "name": "A", "ice": "00000000000029"}', '14 digits'],
    ['SYNC-REF-03', '{"kind": "supplier", "name": "A", "ice": "0000000000002910"}', '16 digits'],
    ['SYNC-REF-09', '{"kind": "supplier", "name": "A", "ice": "000000000000292"}', 'a wrong key'],
    ['SYNC-REF-02', '{"kind": "supplier", "name": "A", "ice": "000000000000194"}', 'one already used'],
    ['SYNC-REF-06', '{"kind": "supplier", "name": "A", "payment_terms_days": "181"}', '181 days'],
    ['SYNC-REF-06', '{"kind": "supplier", "name": "A", "payment_terms_days": "ten"}', 'ten days'],
    ['22023', '{"kind": "supplier", "name": "  "}', 'no name'],
    ['22023', '{"kind": "friend", "name": "A"}', 'an unknown kind'],
    ['22023', '{"kind": "supplier", "name": "A", "active": "false"}', 'an unknown key'],
    ['22023', '["A"]', 'not an object']] LOOP
    RETURN NEXT is((t.run('aya', format(add, bad[2]))).code, bad[1], bad[3]);
  END LOOP;
  RETURN NEXT is((SELECT count(*) FROM core.party), n, 'nothing written');
  RETURN NEXT is((t.run('omar', format(add, '{"kind": "supplier", "name": "A"}'))).code, '42501', 'not the auditor');
END $$;

CREATE FUNCTION test."C4-9 core.party_update changes what it is given; core.party_list finds"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  p    uuid := t.must('aya', $q$SELECT core.party_create('{"kind": "supplier", "name": "Garage Tilila", "ice": "000000000000194", "city": "Agadir", "phone": "0528"}')$q$)::uuid;
  put  constant text := 'SELECT core.party_update(%L, %L)';
  find constant text := 'SELECT core.party_list(%L, %L)';
  bad  text[];
BEGIN
  PERFORM t.must('ilyas', format(put, p, '{"city": " Taroudant ", "payment_terms_days": "90"}'));
  RETURN NEXT is((SELECT concat_ws('|', x.name, x.ice, x.is_professional, x.city, x.phone, x.payment_terms_days) FROM core.party x WHERE x.id = p), 'Garage Tilila|000000000000194|t|Taroudant|0528|90', 'the rest stays');
  FOREACH bad SLICE 1 IN ARRAY ARRAY[
    ['SYNC-REF-03', '{"ice": "12"}', 'a short ICE'], ['SYNC-REF-09', '{"ice": "000000000000292"}', 'a wrong key'], ['SYNC-REF-06', '{"payment_terms_days": "150"}', '150 days and no decree'], ['22023', '{"name": " "}', 'no name'],
    ['22023', '{"kind": null}', 'no kind'], ['22023', '{"created_by": "x"}', 'a field that is not theirs']] LOOP
    RETURN NEXT is((t.run('aya', format(put, p, bad[2]))).code, bad[1], bad[3]);
  END LOOP;
  PERFORM t.must('aya', format(put, p, '{"ice": null}'));
  RETURN NEXT is((SELECT is_professional FROM core.party x WHERE x.id = p), false, 'its ICE taken off: not professional');
  PERFORM t.must('aya', format(put, p, '{"ice": "000 000 000 000 194", "active": false}'));
  RETURN NEXT is(concat_ws(' ', t.must('aya', format(find, 'TILI', false))::json ->> 'count', t.must('aya', format(find, 'TILI', true))::json ->> 'count', t.must('omar', format(find, '000 194', true))::json #>> '{rows,0,name}', t.must('omar', format(find, '%', true))::json ->> 'count'),
                 '0 1 Garage Tilila 0', 'inactive ones when asked; by ICE with spaces; a % is a letter');
  RETURN NEXT is((t.run('omar', format(put, p, '{"city": "X"}'))).code || ' ' || (t.run('aya', format(put, gen_random_uuid(), '{"city": "X"}'))).code, '42501 P0002', 'not the auditor; no such party');
END $$;
