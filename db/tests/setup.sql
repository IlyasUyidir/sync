-- Loaded once into the migrated test database, before it is copied for each test file.
-- Schema t: helpers. Schema test: the tests, one function each, named by its test id.

CREATE EXTENSION pgtap;
CREATE EXTENSION dblink;
CREATE SCHEMA t;
CREATE SCHEMA test;

-- ---------------------------------------------------------------- calling as a user

-- value: first column of the first row. code: null when accepted, else the SYNC code (or the SQLSTATE).
CREATE TYPE t.result AS (value text, code text, message text);

CREATE FUNCTION t.uid(who text) RETURNS uuid
  LANGUAGE sql STABLE
  RETURN (SELECT u.id FROM core.app_user u WHERE u.email = who || '@sync.test');

-- Runs one statement the way the API does: token claims, core.check_request, the role of the user.
-- `who` is a user of this file, or a database role (then there is no token).
-- `db_role` runs it as another role with the user's token, as a plugin function does.
CREATE FUNCTION t.run(who text, statement text, db_role name DEFAULT NULL) RETURNS t.result
  LANGUAGE plpgsql
AS $$
DECLARE
  u       core.app_user;
  v_sid   uuid;
  v_role  text := current_setting('role');
  v_claim text := coalesce(current_setting('request.jwt.claims', true), '');
  r       t.result;
BEGIN
  SELECT x.* INTO u FROM core.app_user x WHERE x.id = t.uid(who);
  IF u.id IS NOT NULL THEN
    SELECT s.id INTO v_sid FROM core.session s WHERE s.user_id = u.id AND core.session_active(s) LIMIT 1;
    IF v_sid IS NULL THEN
      INSERT INTO core.session (user_id, refresh_hash, expires_at, must_change_password)
      VALUES (u.id, sha256(gen_random_uuid()::text::bytea), now() + interval '8 hours', false)
      RETURNING id INTO v_sid;
    END IF;
  END IF;
  BEGIN
    PERFORM set_config('request.jwt.claims',
      CASE WHEN u.id IS NULL THEN '' ELSE json_build_object('sub', u.id, 'sid', v_sid, 'role', u.role)::text END, true);
    PERFORM set_config('role', coalesce(u.role::text, who), true);
    IF u.id IS NOT NULL THEN
      PERFORM core.check_request();
    END IF;
    IF db_role IS NOT NULL THEN
      PERFORM set_config('role', db_role, true);
    END IF;
    IF statement ~* '^\s*(select|with|values)\M|\mreturning\M' THEN
      EXECUTE statement INTO r.value;
    ELSE
      EXECUTE statement;
    END IF;
  EXCEPTION WHEN others THEN
    GET STACKED DIAGNOSTICS r.code = PG_EXCEPTION_HINT, r.message = MESSAGE_TEXT;
    IF r.code NOT LIKE 'SYNC-%' THEN
      r.code := SQLSTATE;
    END IF;
  END;
  PERFORM set_config('role', v_role, true);
  PERFORM set_config('request.jwt.claims', v_claim, true);
  -- A sensitive function returns its refusal (G6.3).
  IF r.value LIKE '{%"hint"%SYNC-%' THEN
    r := (NULL, r.value::json ->> 'hint', r.value::json ->> 'message');
  END IF;
  RETURN r;
END
$$;

-- As t.run, for a step that must be accepted: a refusal stops the test.
CREATE FUNCTION t.must(who text, statement text, db_role name DEFAULT NULL) RETURNS text
  LANGUAGE plpgsql
AS $$
DECLARE
  r t.result := t.run(who, statement, db_role);
BEGIN
  IF r.code IS NOT NULL THEN
    RAISE EXCEPTION '% was refused: % % (%)', who, r.code, r.message, statement;
  END IF;
  RETURN btrim(r.value, '"');
END
$$;

-- ---------------------------------------------------------------- drafts and entries

-- A draft written line by line as the accountant; by default rent of 1 000,00 paid from the bank.
CREATE FUNCTION t.draft(on_date date, who text DEFAULT 'salma', amount numeric DEFAULT 1000, label text DEFAULT 'Rent')
  RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid;
BEGIN
  d := t.must(who, format(
    'INSERT INTO core.draft_entry (journal_code, entry_date, label, piece_ref) VALUES (''OD'', %L, %L, ''P-1'') RETURNING id',
    on_date, label));
  PERFORM t.must(who, format(
    'INSERT INTO core.draft_line (draft_id, line_no, account_no, debit, credit) VALUES (%1$L, 1, ''6131'', %2$s, 0), (%1$L, 2, ''5141'', 0, %2$s)',
    d, amount));
  RETURN d;
END
$$;

CREATE FUNCTION t.submitted(on_date date, who text DEFAULT 'salma', amount numeric DEFAULT 1000) RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.draft(on_date, who, amount);
BEGIN
  PERFORM t.must(who, format('SELECT core.draft_submit(%L)', d));
  RETURN d;
END
$$;

-- The statement that validates a draft at its current version. (Volatile: it must see a draft made in the same statement.)
CREATE FUNCTION t.approve(d uuid) RETURNS text
  LANGUAGE sql
  RETURN (SELECT format('SELECT core.draft_approve(%L, %s)', x.id, x.version) FROM core.draft_entry x WHERE x.id = d);

CREATE FUNCTION t.posted(on_date date, amount numeric DEFAULT 1000) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.submitted(on_date, 'salma', amount);
BEGIN
  RETURN t.must('kenza', t.approve(d));
END
$$;

-- Reverses an entry and validates the reversal.
CREATE FUNCTION t.reversed(entry bigint) RETURNS bigint
  LANGUAGE plpgsql
AS $$
DECLARE
  d uuid := t.must('salma', format('SELECT core.entry_reverse(%s)', entry));
BEGIN
  PERFORM t.must('salma', format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('kenza', t.approve(d));
END
$$;

-- ---------------------------------------------------------------- periods and years

CREATE FUNCTION t.month(day date) RETURNS int
  LANGUAGE sql STABLE
  RETURN (SELECT p.id FROM core.period p WHERE day BETWEEN p.starts_on AND p.ends_on);

CREATE FUNCTION t.close(day date) RETURNS text
  LANGUAGE sql STABLE
  RETURN format('SELECT core.period_close(%s)', t.month(day));

-- Closes every month up to the one of `day`, as the finance manager.
CREATE FUNCTION t.close_upto(day date) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  p record;
BEGIN
  FOR p IN SELECT x.starts_on FROM core.period x WHERE x.status = 'open' AND x.starts_on <= day ORDER BY x.starts_on LOOP
    PERFORM t.must('kenza', t.close(p.starts_on));
  END LOOP;
END
$$;

-- The close plugin does not exist yet: closes 2025, opens 2026, moves today, and writes the opening
-- entries draft with the core function that plugin will call.
CREATE FUNCTION t.opening_draft() RETURNS uuid
  LANGUAGE plpgsql
AS $$
DECLARE
  y25 int := (SELECT y.id FROM core.fiscal_year y WHERE y.label = '2025');
  y26 int;
BEGIN
  UPDATE core.period SET status = 'closed', closed_at = now(), closed_by = t.uid('kenza') WHERE fiscal_year_id = y25;
  UPDATE core.fiscal_year SET status = 'closed', closed_at = now(), closed_by = t.uid('kenza') WHERE id = y25;
  INSERT INTO core.fiscal_year (label, starts_on, ends_on) VALUES ('2026', '2026-01-01', '2026-12-31') RETURNING id INTO y26;
  INSERT INTO core.period (fiscal_year_id, starts_on, ends_on)
  SELECT y26, m::date, (m + interval '1 month - 1 day')::date
    FROM generate_series('2026-01-01'::timestamp, '2026-12-01', '1 month') m;
  UPDATE core.company SET demo_today = '2026-01-05';
  RETURN t.must('kenza', format('SELECT core.draft_create_system(%s)', y25), 'sync_close');
END
$$;

-- ---------------------------------------------------------------- two users at the same moment

-- Each name is a real second connection; what it commits stays in this file's copy of the database.
CREATE FUNCTION t.connect(VARIADIC names text[]) RETURNS void
  LANGUAGE plpgsql
AS $$
DECLARE
  n text;
BEGIN
  FOREACH n IN ARRAY names LOOP
    -- Left open by a test that died.
    IF n = ANY (dblink_get_connections()) THEN
      PERFORM dblink_disconnect(n);
    END IF;
    PERFORM dblink_connect(n, format('dbname=%L user=postgres application_name=%L', current_database(), 'race_' || n));
  END LOOP;
END
$$;

CREATE FUNCTION t.disconnect(VARIADIC names text[]) RETURNS void
  LANGUAGE sql
BEGIN ATOMIC
  SELECT dblink_disconnect(n) FROM unnest(names) n;
END;

CREATE FUNCTION t.call(who text, statement text) RETURNS text
  LANGUAGE sql
  RETURN format('SELECT * FROM t.run(%L, %L)', who, statement);

-- Runs on connection `con` and waits for the result.
CREATE FUNCTION t.on(con text, who text, statement text) RETURNS t.result
  LANGUAGE sql
BEGIN ATOMIC
  SELECT (r.value, r.code, r.message)::t.result
    FROM dblink(con, t.call(who, statement)) r(value text, code text, message text);
END;

-- Waits until the call running on connection `con` as `who` is blocked by another; false if it ends without waiting.
CREATE FUNCTION t.waits(con text, who text) RETURNS boolean
  LANGUAGE plpgsql
AS $$
BEGIN
  FOR i IN 1..200 LOOP
    PERFORM pg_stat_clear_snapshot();
    -- core.check_request renames the connection after its user (C1.33).
    IF EXISTS (SELECT 1 FROM pg_stat_activity
                WHERE datname = current_database() AND wait_event_type = 'Lock'
                  AND application_name IN ('race_' || con, 'u:' || t.uid(who))) THEN
      RETURN true;
    END IF;
    IF dblink_is_busy(con) = 0 THEN
      RETURN false;
    END IF;
    PERFORM pg_sleep(0.02);
  END LOOP;
  RETURN false;
END
$$;

CREATE FUNCTION t.result_of(con text) RETURNS t.result
  LANGUAGE sql
BEGIN ATOMIC
  SELECT (r.value, r.code, r.message)::t.result
    FROM dblink_get_result(con) r(value text, code text, message text);
END;

-- `first` acts and has not committed; `second` starts and must wait for it; then `first` commits.
-- `blocked` says whether the second really waited: without it the test would prove nothing.
CREATE FUNCTION t.race(first_who text, first_do text, second_who text, second_do text,
                       OUT first t.result, OUT second t.result, OUT blocked boolean)
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.connect('a', 'b');
  PERFORM dblink_exec('a', 'BEGIN');
  first := t.on('a', first_who, first_do);
  PERFORM dblink_send_query('b', t.call(second_who, second_do));
  blocked := t.waits('b', second_who);
  PERFORM dblink_exec('a', 'COMMIT');
  second := t.result_of('b');
  PERFORM t.disconnect('a', 'b');
END
$$;

-- ---------------------------------------------------------------- data every test starts from

INSERT INTO core.app_user (email, full_name, role, password_hash, must_change_password)
SELECT x.name || '@sync.test', initcap(x.name), x.role::core.app_role, '!', false
  FROM (VALUES ('salma', 'accountant'), ('youssef', 'accountant'), ('kenza', 'finance_manager'),
               ('hicham', 'finance_manager'), ('omar', 'auditor'), ('ilyas', 'sysadmin')) x(name, role);

-- The rows below come from seed migrations once those exist: each is added only when missing.
INSERT INTO core.app_user (email, full_name, role, password_hash, must_change_password)
SELECT 'system@sync.test', 'System', 'system', '!', false
 WHERE NOT EXISTS (SELECT 1 FROM core.app_user WHERE role = 'system');

INSERT INTO core.company (id, name) VALUES (1, 'Test SARL') ON CONFLICT DO NOTHING;
UPDATE core.company SET mode = 'demo', demo_today = '2025-06-29';

INSERT INTO core.account (number, label, needs_party)
SELECT x.* FROM (VALUES ('1111', 'Capital social', false), ('1181', 'Résultat en instance d''affectation', false),
                        ('3421', 'Clients', true), ('4411', 'Fournisseurs', true), ('5141', 'Banques', false),
                        ('5161', 'Caisse', false), ('6131', 'Locations', false), ('7111', 'Ventes', false)) x(n, l, p)
 WHERE NOT EXISTS (SELECT 1 FROM core.account a WHERE a.number = x.n);

INSERT INTO core.journal (code, label, kind, account_no, system_only)
VALUES ('OD', 'General', 'general', NULL, false), ('BQ', 'Bank', 'bank', '5141', false), ('AN', 'Opening', 'opening', NULL, true)
ON CONFLICT DO NOTHING;

SELECT t.must('kenza', $$SELECT core.fiscal_year_open('2025', '2025-01-01', '2025-12-31')$$);
