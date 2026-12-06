-- migrate:up

-- Runs as a superuser. Roles are cluster-wide: each is created only when
-- missing, then its attributes are set, so a second database in the same
-- cluster (the test database) migrates the same way.

-- N.1: Database roles of users: `accountant`, `finance_manager`, `auditor`, `sysadmin`, and `system` (a non-login user).
-- (`system` is a value of core.app_role, never a database role: it cannot log in or be switched to.)
DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY[
    'sync_owner', 'sync_engine',
    'sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep', 'sync_close', 'sync_home', 'sync_cmd',
    'anon', 'accountant', 'finance_manager', 'auditor', 'sysadmin',
    'authenticator', 'sync_ops', 'sync_backup'
  ] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('CREATE ROLE %I', r);
    END IF;
  END LOOP;
END
$$;

ALTER ROLE sync_owner      NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_engine     NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_inbox      NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_inv        NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_bank       NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_tva        NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_rep        NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_close      NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_home       NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_cmd        NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE anon            NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE accountant      NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE finance_manager NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE auditor         NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sysadmin        NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
ALTER ROLE sync_ops        LOGIN   NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;

-- R.22: Database role `authenticator`: login; used by PostgREST; can switch to `anon`, `accountant`, `finance_manager`, `auditor`, `sysadmin`.
ALTER ROLE authenticator LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT anon, accountant, finance_manager, auditor, sysadmin TO authenticator;

-- R.25: Database role `sync_backup`: login; used by the jobs service; `pg_read_all_data`, `BYPASSRLS`, `CREATEDB`; no write grant (P5).
-- P5.3: `sync_backup` has `pg_read_all_data` and `BYPASSRLS`, and no write grant. GUARD: row security is forced on every table and `pg_read_all_data` does not bypass it; `pg_dump` fails on tables whose policies hide rows.
ALTER ROLE sync_backup LOGIN BYPASSRLS CREATEDB NOSUPERUSER NOCREATEROLE NOREPLICATION INHERIT;
GRANT pg_read_all_data TO sync_backup;

-- Login passwords are set by the migrate service from the secret files, never here.

-- Statement timeouts (P2.9). PostgREST applies these settings to the role it switches to.
ALTER ROLE anon            SET statement_timeout = '15s';
ALTER ROLE accountant      SET statement_timeout = '15s';
ALTER ROLE finance_manager SET statement_timeout = '15s';
ALTER ROLE auditor         SET statement_timeout = '15s';
ALTER ROLE sysadmin        SET statement_timeout = '15s';
ALTER ROLE sync_ops        SET statement_timeout = '60s';
ALTER ROLE sync_backup     SET statement_timeout = '60s';

-- R.28: The first migration runs `ALTER DEFAULT PRIVILEGES FOR ROLE <r> REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC` for `sync_owner`, `sync_engine` and every plugin owner role.
ALTER DEFAULT PRIVILEGES FOR ROLE sync_owner  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_engine REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_inbox  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_inv    REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_bank   REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_tva    REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_rep    REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_close  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_home   REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE sync_cmd    REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- Nobody but the superuser creates objects in public.
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- Extensions live in schema ext, outside the API schemas; callers qualify them (ext.crypt, ext.hmac).
CREATE SCHEMA ext;
CREATE EXTENSION pgcrypto  SCHEMA ext;
CREATE EXTENSION btree_gist SCHEMA ext;
CREATE EXTENSION pg_trgm   SCHEMA ext;
GRANT USAGE ON SCHEMA ext TO
  sync_owner, sync_engine,
  sync_inbox, sync_inv, sync_bank, sync_tva, sync_rep, sync_close, sync_home, sync_cmd;

-- migrate:down
