-- migrate:up

-- Schema core and the helpers every core migration uses.
-- Conventions of all core_* migrations:
-- - One file per area, in the order tables, grants, row security, helpers, triggers, functions, owners and grants.
-- - A comment `-- C8.4` names the rule a statement enforces; its text is in docs/build/. `GUARD`: read the rule before touching the statement.
-- - Policy names: <role>_<command>. Grants are column-level wherever a role may write only some columns.
-- - sync_engine is reached only through functions that check their caller with core.me(), so its policies
--   admit every row; its grants limit what it can do.
-- - Tables a user writes carry created_at and created_by; created_by is null only for rows seeded by a migration.
-- - Trigger names start with a letter that sets their firing order (same timing fires in name order).
-- - Refusals follow G6.3. Sensitive functions (C11.12) return json: the result, or the error body written by core.refusal.
-- - Functions are created as sync_owner; those that must act as sync_engine change owner at the end.
-- - Parameter names are the API names (PostgREST); `#variable_conflict use_column` keeps column names
--   unambiguous and every parameter is qualified with its function name.
-- - A function that writes its own audit row sets `sync.audited` and puts back the value it found.

CREATE SCHEMA core AUTHORIZATION sync_owner;
SET LOCAL ROLE sync_owner;

GRANT USAGE ON SCHEMA core TO
  sync_engine, anon, accountant, finance_manager, auditor, sysadmin,
  sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd, sync_ops;

-- ---------------------------------------------------------------- helpers

-- Amounts in messages: 2 700,00 and −2 700,00 (G2.1).
CREATE FUNCTION core.fmt_amount(a numeric) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN CASE WHEN a < 0 THEN '−' ELSE '' END
      || regexp_replace(split_part(to_char(abs(a), 'FM999999999990.00'), '.', 1), '(\d)(?=(\d{3})+$)', '\1 ', 'g')
      || ',' || split_part(to_char(abs(a), 'FM999999999990.00'), '.', 2);

-- Dates in messages: 29/06/2025 (G3.1).
CREATE FUNCTION core.fmt_date(d date) RETURNS text
  LANGUAGE sql IMMUTABLE PARALLEL SAFE
  SET search_path = core, pg_temp
  RETURN to_char(d, 'DD/MM/YYYY');

-- ---------------------------------------------------------------- triggers

-- G7.6 (plugin tables get the same pair of triggers in their own migration)
CREATE FUNCTION core.t_forbid_change() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING ERRCODE = 'PT403',
    MESSAGE = 'Validated records can''t change; use a reversal', HINT = 'SYNC-ECR-00';
END
$$;

-- C7.3
-- A runtime insert takes its maker from the token; a function may name another maker (the system user);
-- rows seeded by a migration keep null.
CREATE FUNCTION core.t_set_created_by() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  IF NEW.created_by IS NULL THEN
    NEW.created_by := (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub')::uuid;
  END IF;
  RETURN NEW;
END
$$;

-- ---------------------------------------------------------------- request helpers

CREATE FUNCTION core.request_header(name text) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
  RETURN nullif(current_setting('request.headers', true), '')::json ->> name;

-- C11.8
CREATE FUNCTION core.request_ip() RETURNS inet
  LANGUAGE plpgsql STABLE
  SET search_path = core, pg_temp
AS $$
BEGIN
  RETURN nullif(btrim(split_part(core.request_header('x-forwarded-for'), ',', 1)), '')::inet;
EXCEPTION WHEN others THEN
  RETURN NULL;
END
$$;

-- G6.3
-- Error body of a refusal returned instead of raised: same keys as PostgREST's own errors.
CREATE FUNCTION core.error_body(state text, message text, hint text) RETURNS json
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
BEGIN
  PERFORM set_config('response.status', substr(error_body.state, 3), true);
  RETURN json_build_object('code', error_body.state, 'message', error_body.message, 'hint', error_body.hint);
END
$$;

-- ---------------------------------------------------------------- owners and grants

RESET ROLE;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA core FROM PUBLIC;

-- R.30
-- Helpers run with the caller's privileges, so each function owner that calls them holds EXECUTE.
GRANT EXECUTE ON FUNCTION core.fmt_amount(numeric), core.fmt_date(date), core.request_header(text), core.request_ip(),
                          core.error_body(text, text, text)
  TO sync_engine, sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;

-- migrate:down
