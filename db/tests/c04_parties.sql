-- `ice` and `more` are SQL text; ICEs of this file are multiples of 97 written on 15 digits.
CREATE FUNCTION t.add_party(name text, ice text, days int DEFAULT 60, decree text DEFAULT NULL, professional boolean DEFAULT true) RETURNS text
  LANGUAGE sql IMMUTABLE
  RETURN format('INSERT INTO core.party (kind, name, is_professional, ice, payment_terms_days, sector_decree_ref) VALUES (''both'', %L, %L, %L, %s, %L)',
                name, professional, ice, days, decree);

CREATE FUNCTION test."C4-1 a professional party has a 15-digit ICE"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('salma', t.add_party('A', '00000000000194'))).code, 'SYNC-REF-03', '14 digits');
  RETURN NEXT is((t.run('salma', t.add_party('A', '00000000000019A'))).code, 'SYNC-REF-03', 'a letter');
  RETURN NEXT is((t.run('salma', t.add_party('A', NULL))).code, 'SYNC-REF-03', 'none');
  RETURN NEXT is((t.run('salma', t.add_party('A', NULL, 60, NULL, false))).code, NULL, 'none, not professional');
  RETURN NEXT is((t.run('salma', t.add_party('A', '000000000000194'))).code, NULL, '15 digits');
END $$;

CREATE FUNCTION test."C4-2 a party edit is audited, old and new"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  last bigint := (SELECT max(id) FROM core.audit_log);
BEGIN
  PERFORM t.must('salma', $q$UPDATE core.party SET name = 'Atlas Trading', payment_terms_days = 30 WHERE name = 'Atlas'$q$);
  RETURN NEXT results_eq(
    format('SELECT action, before ->> ''name'', after ->> ''name'', before ->> ''payment_terms_days'', after ->> ''payment_terms_days'' FROM core.audit_log WHERE id > %s', last),
    $q$VALUES ('party_update', 'Atlas', 'Atlas Trading', '60', '30')$q$, 'one row');
END $$;

CREATE FUNCTION test."C4-3 payment terms have a limit"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('salma', t.add_party('A', '000000000000194', 181, 'Decree 1'))).code, 'SYNC-REF-06', '181 days');
  RETURN NEXT is((t.run('salma', t.add_party('A', '000000000000194', 150))).code, 'SYNC-REF-06', '150 without a decree');
  RETURN NEXT is((t.run('salma', t.add_party('A', '000000000000194', -1))).code, 'SYNC-REF-06', 'below 0');
  RETURN NEXT is((t.run('salma', t.add_party('A', '000000000000194', 180, 'Decree 1'))).code, NULL, '180 with a decree');
  RETURN NEXT is((t.run('salma', t.add_party('B', '000000000000291', 120))).code, NULL, '120 without');
END $$;

CREATE FUNCTION test."C4-4 a party with a balance stays active"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  off text := $q$UPDATE core.party SET active = false WHERE name = 'Atlas'$q$;
  e   bigint := t.purchased('Atlas');
  r   t.result := t.run('salma', off);
BEGIN
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REF-05 Party still has a balance of −120,00', 'refused');
  PERFORM t.reversed(e);
  RETURN NEXT is((t.run('salma', off)).code, NULL, 'allowed at zero');
END $$;

CREATE FUNCTION test."C4-5 an ICE with a wrong key is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('salma', t.add_party('A', '000000000000195'))).code, 'SYNC-REF-09', 'a party');
  RETURN NEXT is((t.run('kenza', $q$SELECT core.company_update('{"ice": "000000000000195"}')$q$)).code, 'SYNC-REF-09', 'the company');
END $$;

CREATE FUNCTION test."C4-6 an ICE belongs to one active party"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  r t.result := t.run('salma', t.add_party('Copy', '000000000000097'));
BEGIN
  RETURN NEXT is(r.code || ' ' || r.message, 'SYNC-REF-02 Already exists: Atlas has this ICE', 'names the party');
  PERFORM t.must('salma', $q$UPDATE core.party SET active = false WHERE name = 'Atlas'$q$);
  RETURN NEXT is((t.run('salma', t.add_party('Copy', '000000000000097'))).code, NULL, 'free once that one is inactive');
  RETURN NEXT is((t.run('salma', $q$UPDATE core.party SET active = true WHERE name = 'Atlas'$q$)).code, 'SYNC-REF-02', 'which then cannot come back');
END $$;
