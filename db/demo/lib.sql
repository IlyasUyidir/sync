-- Helpers of the demo loader, in the session's own temporary schema: they vanish when the loader disconnects.
-- The loader connects as `authenticator` and acts only as the demo users (C14.5, C14.6).
-- Each request is one top-level statement, so one transaction, as a PostgREST request is. A helper that needs several
-- requests returns their statements, which the scenario runs one by one with \gexec. In a request's SQL, `{key}` is
-- replaced, when it runs, by the quoted value an earlier request kept under that key.

\set ON_ERROR_STOP on
\set VERBOSITY terse
SET client_min_messages = warning;

-- The demo users signed in: one session each (C14-4).
CREATE TEMP TABLE who (name text PRIMARY KEY, email text NOT NULL, claims text NOT NULL);

-- What earlier requests returned, by key.
CREATE TEMP TABLE val (key text PRIMARY KEY, value text);

CREATE FUNCTION pg_temp.keep(key text, value text) RETURNS text
  LANGUAGE sql
BEGIN ATOMIC
  INSERT INTO val VALUES (keep.key, keep.value) ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
  SELECT keep.value;
END;

-- `sql` with each `{key}` replaced by the quoted value kept under it.
CREATE FUNCTION pg_temp.fill(sql text) RETURNS text
  LANGUAGE plpgsql
AS $$
DECLARE
  k text;
  v val;
BEGIN
  FOR k IN SELECT DISTINCT m[1] FROM regexp_matches(fill.sql, '\{([A-Za-z0-9_-]+)\}', 'g') m LOOP
    SELECT x.* INTO v FROM val x WHERE x.key = k;
    IF v.key IS NULL THEN
      RAISE EXCEPTION 'demo loader: nothing kept as %', k;
    END IF;
    fill.sql := replace(fill.sql, '{' || k || '}', quote_nullable(v.value));
  END LOOP;
  RETURN fill.sql;
END
$$;

-- The statement of one request: `sql` run as `user_name`, its result kept as `key`.
CREATE FUNCTION pg_temp.req(user_name text, sql text, key text DEFAULT NULL) RETURNS text
  LANGUAGE sql
  RETURN CASE WHEN key IS NULL THEN format('SELECT pg_temp.act(%L, %L)', user_name, sql)
              ELSE format('SELECT pg_temp.keep(%L, pg_temp.act(%L, %L))', key, user_name, sql) END;

CREATE FUNCTION pg_temp.need(ok text, what text) RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  IF ok IS DISTINCT FROM 'ok' THEN
    RAISE EXCEPTION 'demo loader: % failed', what;
  END IF;
END
$$;

-- Signs a demo user in through core.login, as `anon`, from the loader's address; keeps the token's claims.
CREATE FUNCTION pg_temp.sign_in(user_name text, email text, password text) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  r json;
  p text;
BEGIN
  PERFORM set_config('request.headers', '{"x-forwarded-for": "10.77.0.1", "user-agent": "sync-demo-loader"}', true);
  PERFORM set_config('request.cookies', '', true);
  PERFORM set_config('request.path', '/rpc/login', true);
  PERFORM set_config('role', 'anon', true);
  r := core.login(sign_in.email, sign_in.password);
  PERFORM set_config('role', 'authenticator', true);
  IF r ->> 'access_token' IS NULL THEN
    RAISE EXCEPTION 'demo loader: % could not sign in: % %', sign_in.user_name, r ->> 'hint', r ->> 'message';
  END IF;
  p := translate(split_part(r ->> 'access_token', '.', 2), '-_', '+/');
  p := p || repeat('=', (4 - length(p) % 4) % 4);
  INSERT INTO who VALUES (sign_in.user_name, sign_in.email, convert_from(decode(p, 'base64'), 'UTF8'))
  ON CONFLICT (name) DO UPDATE SET claims = EXCLUDED.claims;
END
$$;

-- Runs one statement as a demo user, in its session, as PostgREST would; returns the first value, or null.
-- A refusal (a raised error, or a returned error body) stops the loader.
CREATE FUNCTION pg_temp.act(user_name text, statement text, path text DEFAULT '/rpc/demo', headers jsonb DEFAULT '{}') RETURNS text
  LANGUAGE plpgsql
AS $$
DECLARE
  w who;
  v text;
BEGIN
  SELECT x.* INTO w FROM who x WHERE x.name = act.user_name;
  IF w.name IS NULL THEN
    RAISE EXCEPTION 'demo loader: % is not signed in', act.user_name;
  END IF;
  -- the values kept are read as the loader, before it takes the user's role
  act.statement := pg_temp.fill(act.statement);
  PERFORM set_config('request.headers', ('{"x-forwarded-for": "10.77.0.1", "user-agent": "sync-demo-loader"}'::jsonb || act.headers)::text, true);
  PERFORM set_config('request.jwt.claims', w.claims, true);
  PERFORM set_config('request.path', act.path, true);
  PERFORM set_config('response.status', '', true);
  PERFORM set_config('role', w.claims::json ->> 'role', true);
  PERFORM core.check_request();
  IF act.statement ~* '^\s*(select|with|values)\M|\mreturning\M' THEN
    EXECUTE act.statement INTO v;
  ELSE
    EXECUTE act.statement;
  END IF;
  PERFORM set_config('role', 'authenticator', true);
  PERFORM set_config('request.jwt.claims', '', true);
  IF v LIKE '{%"hint"%SYNC-%' OR coalesce(nullif(current_setting('response.status', true), ''), '200')::int >= 400 THEN
    RAISE EXCEPTION 'demo loader: % was refused: % (%)', act.user_name, v, act.statement;
  END IF;
  RETURN btrim(v, '"');
END
$$;

-- ------------------------------------------------------------------ books helpers (Aya makes, Ilyas validates)
-- Each returns the statements of its requests, in order, for \gexec.

-- Submitted by Aya, then validated by Ilyas: the draft kept as `draft` (the validated entry kept as `entry`).
CREATE FUNCTION pg_temp.post_steps(draft text, stage text DEFAULT 'posted', entry text DEFAULT NULL) RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
BEGIN
  IF stage IN ('submitted', 'posted') THEN
    RETURN NEXT pg_temp.req('aya', format('SELECT core.draft_submit({%s})', draft));
  END IF;
  IF stage = 'posted' THEN
    RETURN NEXT pg_temp.req('ilyas', format('SELECT core.draft_approve(d.id, d.version) FROM core.draft_entry d WHERE d.id = {%s}', draft), entry);
  END IF;
END
$$;

-- An invoice with one item at TVA code `code`, kept as `key`; its draft as `<key>-draft`.
CREATE FUNCTION pg_temp.invoice(key text, kind text, party text, on_date date, ht numeric, account text,
                                supplier_number text DEFAULT NULL, code text DEFAULT 'T20', label text DEFAULT 'Goods',
                                stage text DEFAULT 'posted') RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
BEGIN
  RETURN NEXT pg_temp.req('aya', format(
    'SELECT inv.invoice_create(jsonb_strip_nulls(jsonb_build_object(''kind'', %L, ''party_id'', (SELECT id FROM core.party WHERE name = %L), ''invoice_date'', %L, ''supplier_number'', %L, ''items'', %L::jsonb)))',
    kind, party, on_date, supplier_number,
    jsonb_build_array(jsonb_build_object('description', label, 'quantity', 1, 'unit_price', ht, 'tva_code', code, 'account_no', account))), key);
  RETURN NEXT pg_temp.req('aya', format('SELECT draft_id FROM inv.v_invoice WHERE id = {%s}', key), key || '-draft');
  RETURN QUERY SELECT * FROM pg_temp.post_steps(key || '-draft', stage);
END
$$;

-- A payment by bank of invoice `key`: its whole open amount, or `amount`; the validated entry kept as `pay-<key>`.
CREATE FUNCTION pg_temp.pay(key text, on_date date, amount numeric DEFAULT NULL, method text DEFAULT 'transfer',
                            reference text DEFAULT NULL) RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
BEGIN
  RETURN NEXT pg_temp.req('aya', format(
    'SELECT inv.payment_draft((SELECT party_id FROM inv.v_invoice WHERE id = {%s}), jsonb_strip_nulls(jsonb_build_array(jsonb_build_object(''invoice_id'', {%s}, ''amount'', %s::numeric))), %L, %L, %L, NULL, %L, ''BQ'', %s)',
    key, key, coalesce(amount::text, 'NULL'), method, coalesce(reference, 'VIR-' || key),
    CASE WHEN method = 'cheque' THEN on_date END, on_date, coalesce(amount::text, 'NULL')), 'pay-' || key || '-draft');
  RETURN QUERY SELECT * FROM pg_temp.post_steps('pay-' || key || '-draft', 'posted', 'pay-' || key);
END
$$;

-- An entry written by Aya: lines [[account, debit, credit, tva code, party name]]; its draft kept as `key`.
CREATE FUNCTION pg_temp.hand(key text, journal text, on_date date, label text, piece_ref text, lines jsonb,
                             stage text DEFAULT 'posted') RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
BEGIN
  RETURN NEXT pg_temp.req('aya', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, %L, %L) RETURNING id',
    journal, on_date, label, piece_ref), key);
  RETURN NEXT pg_temp.req('aya', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code, party_id)
    SELECT {%s}, n, l ->> 0, (l ->> 1)::numeric, (l ->> 2)::numeric, l ->> 3, (SELECT p.id FROM core.party p WHERE p.name = l ->> 4)
      FROM jsonb_array_elements(%L) WITH ORDINALITY x(l, n)$q$, key, lines));
  RETURN QUERY SELECT * FROM pg_temp.post_steps(key, stage, key || '-entry');
END
$$;

-- The 5141 statement of a range, kept as `key`: the books' movements on 5141 in it, less the entries kept under the
-- keys `not_yet`, then the lines `not_booked` the books do not have yet; opening balance `opening` (a number, or the
-- key of an earlier statement's closing); its closing kept as `<key>-closing`.
CREATE FUNCTION pg_temp.statement(key text, date_from date, date_to date, opening text, not_yet text[] DEFAULT '{}',
                                  not_booked jsonb DEFAULT '[]') RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
DECLARE
  v_ids  text := '''{}''::bigint[]';
  v_open text := CASE WHEN opening ~ '^-?[0-9.]+$' THEN opening ELSE format('{%s}::numeric', opening) END;
BEGIN
  IF cardinality(not_yet) > 0 THEN
    v_ids := 'ARRAY[' || (SELECT string_agg(format('{%s}', k), ', ') FROM unnest(not_yet) k) || ']::bigint[]';
  END IF;
  -- the books' lines, read by Aya as she would on screen
  RETURN NEXT pg_temp.req('aya', format($q$SELECT coalesce(jsonb_agg(jsonb_build_object('op_date', e.entry_date,
      'label', upper(left(e.label, 40)), 'amount', l.debit - l.credit, 'line', l.id) ORDER BY e.entry_date, l.id), '[]') || %L::jsonb
      FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
     WHERE l.account_no = '5141' AND e.entry_date BETWEEN %L AND %L AND e.journal_code <> 'OD' AND e.id <> ALL (%s)$q$,
    not_booked, date_from, date_to, v_ids), key || '-lines');
  RETURN NEXT pg_temp.req('aya', format($q$SELECT bank.statement_import('5141', (SELECT min(id) FROM bank.import_profile WHERE account_no = '5141'),
      %L, sha256(%L::bytea), %L, %L, %s, %s + (SELECT coalesce(sum((x ->> 'amount')::numeric), 0) FROM jsonb_array_elements({%s}::jsonb) x),
      (SELECT jsonb_agg(x - 'line') FROM jsonb_array_elements({%s}::jsonb) x)) ->> 'statement_id'$q$,
    'releve-' || to_char(date_from, 'YYYY-MM') || '.csv', 'releve ' || date_from, date_from, date_to, v_open, v_open,
    key || '-lines', key || '-lines'), key);
  RETURN NEXT pg_temp.req('aya', format($q$SELECT closing_balance FROM bank.statement WHERE id = {%s}$q$, key), key || '-closing');
END
$$;

-- The statement `key`'s lines matched to the books' lines they came from, one request each. Its own query reads the
-- statement's lines as Aya (one request), so it runs once the statement is imported.
CREATE FUNCTION pg_temp.matches(key text) RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
DECLARE
  v_sl jsonb := pg_temp.act('aya', format('SELECT jsonb_agg(id ORDER BY id) FROM bank.statement_line WHERE statement_id = {%s}', key))::jsonb;
  v_bl jsonb := (SELECT x.value::jsonb FROM val x WHERE x.key = matches.key || '-lines');
BEGIN
  RETURN QUERY
    SELECT pg_temp.req('aya', format('SELECT bank.match(ARRAY[%s]::bigint[], ARRAY[%s]::bigint[], NULL)', v_sl ->> (b.n - 1)::int, b.l ->> 'line'))
      FROM jsonb_array_elements(v_bl) WITH ORDINALITY b(l, n)
     WHERE b.l ? 'line'
     ORDER BY b.n;
END
$$;

-- A month's TVA return prepared by Aya, validated by Ilyas (unless nil), its filing recorded on the demo date unless
-- `filed` is false; kept as `tva-<yyyy-mm>`.
CREATE FUNCTION pg_temp.tva_return(month date, filed boolean DEFAULT true) RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
DECLARE
  k text := 'tva-' || to_char(month, 'YYYY-MM');
BEGIN
  RETURN NEXT pg_temp.req('aya', format('SELECT tva.prepare(%L, %L) ->> ''return_id''', month, (month + interval '1 month - 1 day')::date), k);
  RETURN NEXT pg_temp.req('aya', format('SELECT draft_id FROM tva.return WHERE id = {%s}', k), k || '-draft');
  RETURN NEXT format('SELECT pg_temp.act(%L, %L) WHERE pg_temp.fill(%L) IS NOT NULL', 'aya',
                     format('SELECT core.draft_submit({%s})', k || '-draft'), format('{%s}', k || '-draft'));
  RETURN NEXT format('SELECT pg_temp.act(%L, %L) WHERE pg_temp.fill(%L) IS NOT NULL', 'ilyas',
                     format('SELECT core.draft_approve(d.id, d.version) FROM core.draft_entry d WHERE d.id = {%s}', k || '-draft'),
                     format('{%s}', k || '-draft'));
  IF filed THEN
    RETURN NEXT pg_temp.req('aya', format('SELECT tva.record_filing({%s}, core.today(), %L)', k, 'SIMPL-' || to_char(month, 'YYYYMM')));
  END IF;
END
$$;

-- The TVA due of a month's return paid by bank, dated on the demo date.
CREATE FUNCTION pg_temp.tva_pay(month date) RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
DECLARE
  k text := 'tva-' || to_char(month, 'YYYY-MM');
BEGIN
  RETURN NEXT pg_temp.req('aya', format('SELECT tva.payment_draft({%s}, ''BQ'')', k), k || '-pay');
  RETURN QUERY SELECT * FROM pg_temp.post_steps(k || '-pay');
END
$$;

-- A month's checklist ticked by Aya.
CREATE FUNCTION pg_temp.tick_month(month date) RETURNS SETOF text
  LANGUAGE sql
  RETURN pg_temp.req('aya', format('SELECT close.tick_set(%L, (SELECT id FROM core.period WHERE starts_on = %L), true, NULL)',
                                   unnest(ARRAY['cash_counted', 'payroll_booked']), month));

-- A month closed by Ilyas once Aya has ticked its checklist.
CREATE FUNCTION pg_temp.close_month(month date) RETURNS SETOF text
  LANGUAGE plpgsql
AS $$
BEGIN
  RETURN QUERY SELECT * FROM pg_temp.tick_month(month);
  RETURN NEXT pg_temp.req('ilyas', format('SELECT core.period_close((SELECT id FROM core.period WHERE starts_on = %L))', month));
END
$$;

-- A document uploaded to the Inbox by Aya (C17.4), kept as `key`. One request.
CREATE FUNCTION pg_temp.upload(key text, file_base64 text, filename text) RETURNS text
  LANGUAGE sql
  RETURN pg_temp.keep(key, pg_temp.act('aya', format('SELECT core.document_upload(decode(%L, ''base64''))', file_base64),
                                       '/rpc/document_upload', jsonb_build_object('sync-filename', filename)));

-- One failed sign-in on an email from an address (C14.16); returns the refusal's code. One request.
CREATE FUNCTION pg_temp.fail_sign_in(email text, ip text, attempt int) RETURNS text
  LANGUAGE plpgsql
AS $$
DECLARE
  r json;
BEGIN
  PERFORM set_config('request.headers', json_build_object('x-forwarded-for', ip, 'user-agent', 'curl/8.7')::text, true);
  PERFORM set_config('request.path', '/rpc/login', true);
  PERFORM set_config('role', 'anon', true);
  r := core.login(fail_sign_in.email, 'Wrong-password-' || attempt);
  PERFORM set_config('role', 'authenticator', true);
  RETURN r ->> 'hint';
END
$$;
