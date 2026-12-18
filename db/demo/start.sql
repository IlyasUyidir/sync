-- Run by load.sh over the superuser connection, before any step: demo mode, the first demo date, the demo sysadmin
-- (C14.10, C14.19), in one transaction: on a database that already has a sysadmin, nothing changes.
-- 22/12/2024 lets the TVA settings start on 01/01/2025, a future month (F6.1).
\set ON_ERROR_STOP on
\set VERBOSITY terse
BEGIN;
SELECT core.demo_start('2024-12-22');
SELECT core.sysadmin_bootstrap('ilyas@sync-demo.ma', 'Ilyas Bouazza', :'boot');
COMMIT;
