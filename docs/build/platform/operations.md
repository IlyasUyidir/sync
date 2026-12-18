# Backups, jobs, technical logs

Touches: `core/audit.md`

SQL: `ops`

## P5 Backups and restore test

- P5.1: Daily at 01:30: custom-format dump by `sync_backup`, with `--exclude-table-data=core.jwt_key`, plus a manifest: time, size, SHA-256, both chain heads, entry count, trial-balance digest.
- P5.2: On restore, `migrate` writes `core.jwt_key` back from the secret file.
- P5.3: `sync_backup` has `pg_read_all_data` and `BYPASSRLS`, and no write grant. GUARD: row security is forced on every table and `pg_read_all_data` does not bypass it; `pg_dump` fails on tables whose policies hide rows.
- P5.4: Retention: 14 daily, 8 weekly, 24 monthly.
- P5.5: After each annual close, a year-end backup is kept at least 10 years; pruning never removes it.
- P5.6: Weekly restore test: restore the latest dump into a scratch database, run `core.verify_integrity()` there, compare chain heads, counts and digest with the manifest; the result is one `ops.job_run` row.
- P5.7: `make backup`; `make restore FILE=…` refuses a non-empty database without `FORCE=1`.
- P5.8: Backups on their own volume, files mode 0600.
- P5.9: Off-site copies are not built; the encrypted dumps (P5.10) and their manifests (P5.11) are safe to copy off the machine by hand.
- P5.10: Each dump is written to a scratch file, encrypted with `age` to the public key `secrets/backup_age.pub` as `<name>.dump.age`, then the scratch file is deleted; the private key is kept off the machine (printed, or on a USB key), never under `secrets/`. On restore-test days the job runs P5.6 on the scratch file before deleting it. `make restore` asks for the private key file.
- P5.11: The manifest (P5.1) stays in plain text next to its dump. Copied off the machine, its chain heads let anyone check that the chains were not rewritten from an earlier head, even by the database superuser (C12.16).

## P6 Jobs and technical logs

- P6.1: The `jobs` service runs: backup and restore test (P5), nightly integrity check (C12.16), log ingest every minute, purge.
- P6.2: Each job run writes one `ops.job_run` row: job (`backup`, `restore_test`, `integrity`, `log_ingest`, `purge`), start, end, status (`running`, `ok`, `failed`), detail (sizes, counts, heads; never book data). Chain heads go under the key `heads`, which `ops.v_job_last` leaves out (C12.15).
- P6.3: Ingested into `ops.tech_log`: Caddy access and error log (JSON), Postgres log (JSON, user id from `application_name` `u:<uuid>`), the jobs' own output.
- P6.4: Redaction at ingest: path without query string; no header except user agent.
- P6.5: Redaction at ingest for Postgres: only time, severity, SQL state, message, role, user id; never statement text or parameters.
- P6.6: `ops.log_cursor (file, inode, offset)` tracks ingest position.
- P6.7: PostgREST's process log stays on its standard output (`docker compose logs api`).
- P6.8: `ops.purge()` deletes `ops.tech_log` rows older than 90 days, revoked or expired sessions older than 90 days, and `core.login_guard` rows whose window and lock both ended more than 1 day ago; nothing else.
- P6.9: Audit rows are never purged.
- P6.10: `sync_ops`: INSERT on `ops.tech_log` and `ops.job_run`; UPDATE on `ops.log_cursor` and on `ops.job_run` columns `finished_at`, `status`, `detail`; EXECUTE `ops.purge()`.
- P6.11: `sysadmin` reads `ops.v_tech_log` and `ops.v_job_last`; nobody writes technical logs or job runs through the API.

## Tests

- [P5-1] backup then restore gives the same trial balance and chain heads.
- [P5-2] the restore test marks a corrupted or truncated dump as failed; the Sysadmin home shows it.
- [P5-3] retention pruning never removes a year-end backup.
- [P5-4] the backup succeeds with row security forced on every table, and the dump holds no JWT secret.
- [P5-5] restoring an older dump gives back exactly the chain heads of its manifest.
- [P5-6] a backup file is not readable by `pg_restore` without the private key; with it, `make restore` gives the trial balance and chain heads of its manifest; no unencrypted dump stays on the volume.
- [P5-7] each manifest's heads equal the seal and audit heads at the time of its dump.
- [P6-1] a request to `/api/…?email=eq.x` appears in the technical log without its query string.
- [P6-2] a permission-denied call appears with the caller's user id.
- [P6-3] every job run writes one row with its status.
- [P6-4] the purge removes technical logs older than 90 days and touches no audit row.
- [P6-5] `sync_ops` can write only what P6.10 lists; the Sysadmin reads the `ops` views and writes nothing; user roles read no `ops` table.
