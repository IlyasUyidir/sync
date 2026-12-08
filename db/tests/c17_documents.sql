CREATE FUNCTION test."C17-1 the content decides the type, not the name"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  x uuid;
BEGIN
  RETURN NEXT is((t.run('salma', t.upload($q$'<html>'::bytea$q$, 'a.pdf'))).code, 'SYNC-DOC-01', 'another type named .pdf');
  x := t.must('salma', t.upload($q$'\x89504e470d0a1a0a00'::bytea$q$, 'a.pdf'));
  RETURN NEXT is((SELECT mime FROM core.document WHERE id = x), 'image/png', 'a PNG named .pdf');
END $$;

CREATE FUNCTION test."C17-2 a file has 1 byte to 5 MB"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  pdf text := $q$convert_to('%%PDF-' || repeat('x', %s), 'UTF8')$q$;
BEGIN
  RETURN NEXT is((t.run('salma', t.upload(format(pdf, 5242880 - 5)))).code, NULL, '5 242 880 bytes');
  RETURN NEXT is((t.run('salma', t.upload(format(pdf, 5242881 - 5)))).code, 'SYNC-DOC-02', '5 242 881 bytes');
  RETURN NEXT is((t.run('salma', t.upload($q$''::bytea$q$))).code, 'SYNC-DOC-01', 'empty');
END $$;

CREATE FUNCTION test."C17-3 the same file twice is one document"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n bigint := (SELECT count(*) FROM core.document);
  a text := t.must('salma', t.upload($q$'%PDF-same'::bytea$q$, 'a.pdf'));
  b text := t.must('youssef', t.upload($q$'%PDF-same'::bytea$q$, 'b.pdf'));
BEGIN
  RETURN NEXT is(b, a, 'same id');
  RETURN NEXT is((SELECT count(*) FROM core.document), n + 1, 'one row');
END $$;

CREATE FUNCTION test."C17-5 the stored name is a decoded base name"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  f record;
  x uuid;
BEGIN
  FOR f IN SELECT * FROM (VALUES ('..%2Fa%20b.pdf', 'a b.pdf'), ('C%3A%5Cx%5Cre%C3%A7u.pdf', 'reçu.pdf'),
                                 ('a%0Ab.pdf', 'ab.pdf'), ('', 'document'), (repeat('a', 250), repeat('a', 200))) v(sent, stored) LOOP
    x := t.must('salma', t.upload(format('%L::bytea', '%PDF-' || md5(f.sent)), f.sent));
    RETURN NEXT is((SELECT filename FROM core.document WHERE id = x), f.stored, left(f.sent, 30));
  END LOOP;
END $$;

CREATE FUNCTION test."C17-6 a download has safe headers, for books readers"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  id  uuid := t.must('salma', t.upload($q$'%PDF-x'::bytea$q$, 'a%20b.pdf'));
  get text := format('SELECT core.document_file(%L)', id);
  h   text;
BEGIN
  RETURN NEXT is(t.must('omar', get), '\x' || encode('%PDF-x', 'hex'), 'the stored bytes');
  h := current_setting('response.headers');
  RETURN NEXT is(h::jsonb -> 0 ->> 'Content-Type', 'application/pdf', 'type');
  RETURN NEXT ok(h::jsonb -> 1 ->> 'Content-Disposition' LIKE 'attachment; filename="a b.pdf"%', 'attachment');
  RETURN NEXT is(h::jsonb -> 2 ->> 'X-Content-Type-Options', 'nosniff', 'nosniff');
  RETURN NEXT is((t.run('ilyas', get)).code, '42501', 'the sysadmin is refused');
END $$;
