-- Helpers of the demo loader, in the session's own temporary schema: they vanish when the loader disconnects.
-- The loader connects as `authenticator` and acts only as the demo users (C14.5, C14.6).

\set ON_ERROR_STOP on
\set VERBOSITY terse
SET client_min_messages = warning;

-- The demo users signed in: one session each (C14-4).
CREATE TEMP TABLE who (name text PRIMARY KEY, email text NOT NULL, claims text NOT NULL);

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

-- ------------------------------------------------------------------ books helpers (each step as Salma, validated by Kenza)

CREATE TEMP TABLE doc (key text PRIMARY KEY, id uuid NOT NULL);

CREATE FUNCTION pg_temp.post(draft uuid) RETURNS bigint
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM pg_temp.act('salma', format('SELECT core.draft_submit(%L)', draft));
  RETURN pg_temp.act('kenza', format('SELECT core.draft_approve(%L, (SELECT version FROM core.draft_entry WHERE id = %L))', draft, draft))::bigint;
END
$$;

-- An invoice made and validated: `kind` sale or purchase, one item at TVA code `code`.
CREATE FUNCTION pg_temp.invoice(key text, kind text, party text, on_date date, ht numeric, account text,
                                supplier_number text DEFAULT NULL, code text DEFAULT 'T20', label text DEFAULT 'Goods') RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid;
BEGIN
  i := pg_temp.act('salma', format('SELECT inv.invoice_create(%L)', jsonb_strip_nulls(jsonb_build_object(
         'kind', kind, 'party_id', pg_temp.act('salma', format('SELECT id FROM core.party WHERE name = %L', party)), 'invoice_date', on_date,
         'supplier_number', supplier_number,
         'items', jsonb_build_array(jsonb_build_object('description', label, 'quantity', 1, 'unit_price', ht,
                                                       'tva_code', code, 'account_no', account))))))::uuid;
  PERFORM pg_temp.post(pg_temp.act('salma', format('SELECT draft_id FROM inv.v_invoice WHERE id = %L', i))::uuid);
  INSERT INTO doc VALUES (invoice.key, i);
  RETURN i;
END
$$;

-- The whole open amount of an invoice paid by bank transfer on `on_date`.
CREATE FUNCTION pg_temp.pay(key text, on_date date) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := (SELECT d.id FROM doc d WHERE d.key = pay.key);
BEGIN
  RETURN pg_temp.post(pg_temp.act('salma', format(
    'SELECT inv.payment_draft((SELECT party_id FROM inv.v_invoice WHERE id = %L), %L, %L, %L, NULL, NULL, %L, %L, NULL)',
    i, jsonb_build_array(jsonb_build_object('invoice_id', i)), 'transfer', 'VIR-' || pay.key, on_date, 'BQ'))::uuid);
END
$$;

-- The bank statement of 5141 for a range: one line per movement of the books on 5141 in it, each then matched to its
-- entry line, as the accountant does from the statement.
CREATE FUNCTION pg_temp.statement(date_from date, date_to date, opening numeric, not_yet bigint[] DEFAULT '{}',
                                  not_booked jsonb DEFAULT '[]') RETURNS numeric
  LANGUAGE plpgsql
AS $$
DECLARE
  v_lines jsonb;
  v_close numeric;
  v_s     bigint;
  r       record;
BEGIN
  SELECT pg_temp.act('salma', format($q$SELECT coalesce(jsonb_agg(jsonb_build_object('op_date', e.entry_date,
             'label', upper(left(e.label, 40)), 'amount', l.debit - l.credit) ORDER BY e.entry_date, l.id), '[]')
             FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
            WHERE l.account_no = '5141' AND e.entry_date BETWEEN %L AND %L AND e.journal_code <> 'OD' AND e.id <> ALL (%L::bigint[])$q$,
            date_from, date_to, not_yet))::jsonb || not_booked
    INTO v_lines;
  v_close := opening + (SELECT coalesce(sum((x ->> 'amount')::numeric), 0) FROM jsonb_array_elements(v_lines) x);
  v_s := (pg_temp.act('salma', format('SELECT bank.statement_import(%L, (SELECT min(id) FROM bank.import_profile WHERE account_no = %L), %L, sha256(%L::bytea), %L, %L, %s, %s, %L)',
           '5141', '5141', 'releve-' || to_char(date_from, 'YYYY-MM') || '.csv', 'releve ' || date_from, date_from, date_to,
           opening, v_close, v_lines))::json ->> 'statement_id')::bigint;
  FOR r IN
    SELECT (x ->> 0)::bigint AS sl, (x ->> 1)::bigint AS el
      FROM jsonb_array_elements(pg_temp.act('salma', format($q$SELECT coalesce(jsonb_agg(jsonb_build_array(s.id, l.id) ORDER BY s.n), '[]')
             FROM (SELECT x.id, row_number() OVER (ORDER BY x.id) n FROM bank.statement_line x WHERE x.statement_id = %s) s
             JOIN (SELECT l.id, row_number() OVER (ORDER BY e.entry_date, l.id) n
                     FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
                    WHERE l.account_no = '5141' AND e.entry_date BETWEEN %L AND %L AND e.journal_code <> 'OD'
                      AND e.id <> ALL (%L::bigint[])) l ON l.n = s.n$q$,
             v_s, date_from, date_to, not_yet))::jsonb) x
  LOOP
    PERFORM pg_temp.act('salma', format('SELECT bank.match(ARRAY[%s]::bigint[], ARRAY[%s]::bigint[], NULL)', r.sl, r.el));
  END LOOP;
  RETURN v_close;
END
$$;

-- A month's TVA return prepared by Salma, validated by Kenza, its filing recorded on the demo date.
CREATE FUNCTION pg_temp.tva_return(month date) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  r json := pg_temp.act('salma', format('SELECT tva.prepare(%L, %L)', month, (month + interval '1 month - 1 day')::date))::json;
  d uuid;
BEGIN
  d := pg_temp.act('salma', format('SELECT draft_id FROM tva.return WHERE id = %L', r ->> 'return_id'))::uuid;
  IF d IS NOT NULL THEN
    PERFORM pg_temp.post(d);
  END IF;
  PERFORM pg_temp.act('salma', format('SELECT tva.record_filing(%L, core.today(), %L)', r ->> 'return_id',
                                      'SIMPL-' || to_char(month, 'YYYYMM')));
  INSERT INTO doc VALUES ('tva-' || to_char(month, 'YYYY-MM'), (r ->> 'return_id')::uuid);
  RETURN (r ->> 'return_id')::uuid;
END
$$;

-- The TVA due of a month's return paid by bank, dated on the demo date.
CREATE FUNCTION pg_temp.tva_pay(month date) RETURNS void
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM pg_temp.post(pg_temp.act('salma', format('SELECT tva.payment_draft(%L, %L)',
    (SELECT d.id FROM doc d WHERE d.key = 'tva-' || to_char(month, 'YYYY-MM')), 'BQ'))::uuid);
END
$$;

-- A month closed by Kenza once Salma has ticked its checklist.
CREATE FUNCTION pg_temp.close_month(month date) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  p int := pg_temp.act('salma', format('SELECT id FROM core.period WHERE starts_on = %L', month))::int;
BEGIN
  PERFORM pg_temp.act('salma', format('SELECT close.tick_set(%L, %s, true, NULL)', 'cash_counted', p));
  PERFORM pg_temp.act('salma', format('SELECT close.tick_set(%L, %s, true, NULL)', 'payroll_booked', p));
  PERFORM pg_temp.act('kenza', format('SELECT core.period_close(%s)', p));
END
$$;

-- A document uploaded to the Inbox by Salma (C17.4).
CREATE FUNCTION pg_temp.upload(key text, file_base64 text, filename text) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := pg_temp.act('salma', format('SELECT core.document_upload(decode(%L, ''base64''))', file_base64), '/rpc/document_upload',
                        jsonb_build_object('sync-filename', filename))::uuid;
BEGIN
  INSERT INTO doc VALUES (upload.key, d);
  RETURN d;
END
$$;

-- Failed sign-ins on one email from one address (C14.16).
CREATE FUNCTION pg_temp.fail_sign_in(email text, ip text, times int) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  r json;
BEGIN
  FOR i IN 1..times LOOP
    PERFORM set_config('request.headers', json_build_object('x-forwarded-for', ip, 'user-agent', 'curl/8.7')::text, true);
    PERFORM set_config('request.path', '/rpc/login', true);
    PERFORM set_config('role', 'anon', true);
    r := core.login(fail_sign_in.email, 'Wrong-password-' || i);
    PERFORM set_config('role', 'authenticator', true);
  END LOOP;
  IF r ->> 'hint' IS DISTINCT FROM 'SYNC-AUTH-02' THEN
    RAISE EXCEPTION 'demo loader: % is not locked for %', fail_sign_in.email, fail_sign_in.ip;
  END IF;
END
$$;

-- An invoice made by Salma and only submitted: it waits for Kenza's validation.
CREATE FUNCTION pg_temp.invoice_submitted(key text, kind text, party text, on_date date, ht numeric, account text,
                                          supplier_number text DEFAULT NULL, code text DEFAULT 'T20', label text DEFAULT 'Goods') RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid;
BEGIN
  i := pg_temp.act('salma', format('SELECT inv.invoice_create(%L)', jsonb_strip_nulls(jsonb_build_object(
         'kind', kind, 'party_id', pg_temp.act('salma', format('SELECT id FROM core.party WHERE name = %L', party)), 'invoice_date', on_date,
         'supplier_number', supplier_number,
         'items', jsonb_build_array(jsonb_build_object('description', label, 'quantity', 1, 'unit_price', ht,
                                                       'tva_code', code, 'account_no', account))))))::uuid;
  PERFORM pg_temp.act('salma', format('SELECT core.draft_submit((SELECT draft_id FROM inv.v_invoice WHERE id = %L))', i));
  INSERT INTO doc VALUES (invoice_submitted.key, i);
  RETURN i;
END
$$;

-- An entry written by Salma: lines [[account, debit, credit, tva code, party name]]; `stage` saved, submitted or posted.
CREATE FUNCTION pg_temp.hand(journal text, on_date date, label text, piece_ref text, lines jsonb, stage text DEFAULT 'posted')
  RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := pg_temp.act('salma', format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (%L, %L, %L, %L) RETURNING id',
    journal, on_date, label, piece_ref))::uuid;
BEGIN
  PERFORM pg_temp.act('salma', format($q$INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit, tax_code, party_id)
    SELECT %L, n, l ->> 0, (l ->> 1)::numeric, (l ->> 2)::numeric, l ->> 3, (SELECT p.id FROM core.party p WHERE p.name = l ->> 4)
      FROM jsonb_array_elements(%L) WITH ORDINALITY x(l, n)$q$, d, lines));
  IF stage = 'submitted' THEN
    PERFORM pg_temp.act('salma', format('SELECT core.draft_submit(%L)', d));
  ELSIF stage = 'posted' THEN
    PERFORM pg_temp.post(d);
  END IF;
  RETURN d;
END
$$;

-- A payment by cheque of an invoice's open amount.
CREATE FUNCTION pg_temp.pay_cheque(key text, on_date date, cheque text) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  i uuid := (SELECT d.id FROM doc d WHERE d.key = pay_cheque.key);
BEGIN
  RETURN pg_temp.post(pg_temp.act('salma', format(
    'SELECT inv.payment_draft((SELECT party_id FROM inv.v_invoice WHERE id = %L), %L, %L, %L, %L, NULL, %L, %L, NULL)',
    i, jsonb_build_array(jsonb_build_object('invoice_id', i)), 'cheque', cheque, on_date, on_date, 'BQ'))::uuid);
END
$$;
