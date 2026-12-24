# Backups, jobs, technical logs

Touches: `core/audit.md`

SQL: `ops`, `ops_jobs`

## P5 Backups and restore test

- P5.1: Daily at 01:30: custom-format dump by `sync_backup`, with `--exclude-table-data=core.jwt_key`, plus a manifest: time, size and SHA-256 of the encrypted file, both chain heads, entry count, trial-balance digest, closed years, and `books`, the start of the first audit row's hash, which names the installation. All are read in the snapshot of the dump.
- P5.2: On restore, `migrate` writes `core.jwt_key` back from the secret file.
- P5.3: `sync_backup` has `pg_read_all_data` and `BYPASSRLS`, and no write grant. GUARD: row security is forced on every table and `pg_read_all_data` does not bypass it; `pg_dump` fails on tables whose policies hide rows.
- P5.4: Retention: the newest backup of each of the last 14 days, 8 weeks and 24 months that have one, among those of the same `books`; the backups of other books are never pruned.
- P5.5: The first backup after a year closes is its year-end one (`…-yearend-2025`), as the `year_ends` of the books' own backup runs say; it is kept at least 10 years; pruning never removes it.
- P5.6: Weekly restore test: restore the latest dump into a scratch database, run `core.verify_integrity()` there, compare chain heads, counts and digest with the manifest; the result is one `ops.job_run` row.
- P5.7: `make backup`; `make restore-test` makes a backup and tests it (P5.6); `make restore FILE=…` refuses a database with users of its own without `FORCE=1`. The backup is restored beside `sync`, compared with its manifest and its chains checked before it takes its place, so a refusal changes nothing; the one-shot service `restore` does it with the superuser's password, which `jobs` never holds.
- P5.8: Backups in the folder `backups/` of the checkout, files mode 0600; git and image builds leave it out, and `make reset` keeps it.
- P5.9: Off-site copies are not built; the encrypted dumps (P5.10) and their manifests (P5.11) are safe to copy off the machine by hand.
- P5.10: Each dump is written to a scratch file, encrypted with `age` to the public key `secrets/backup_age.pub` as `<name>.dump.age`, then the scratch file is deleted; the private key is kept off the machine (printed, or on a USB key), never under `secrets/`. On restore-test days the job runs P5.6 on the scratch file before deleting it. `make restore` asks for the private key file (or `KEY=…`) and reads it on standard input. `make backup-key` makes the pair once: the private key goes to `KEY` (default `~/sync-backup-key.txt`), for its owner to move off the machine; another pair needs `FORCE=1`. Without a public key every backup fails and says so.
- P5.11: The manifest (P5.1) stays in plain text next to its dump. Copied off the machine, its chain heads let anyone check that the chains were not rewritten from an earlier head, even by the database superuser (C12.16).

## P6 Jobs and technical logs

- P6.1: The `jobs` service runs: backup and restore test (P5), nightly integrity check (C12.16), log ingest every minute, purge.
- P6.2: Each job run writes one `ops.job_run` row: job (`backup`, `restore_test`, `integrity`, `log_ingest`, `purge`), start, end, status (`running`, `ok`, `failed`), detail (sizes, counts, heads; on failure one sentence of the job's own, never what a tool printed; never book data). One run of a job at a time. Chain heads go under the key `heads`, which `ops.v_job_last` leaves out (C12.15).
- P6.3: Ingested into `ops.tech_log`: Caddy access and error log (JSON, on the volume `edge_logs`), Postgres log (JSON, on the volume `logs`, user id from `application_name` `u:<uuid>`), the jobs' own sentences. Left out: the lines of a connection received or authenticated, which every health check writes, and those of the jobs' own connections.
- P6.4: Redaction at ingest: path without query string; no header. The edge writes neither in the first place.
- P6.5: Redaction at ingest for Postgres: only time, severity, SQL state, message, role, user id; never statement text or parameters.
- P6.6: `ops.log_cursor (file, inode, offset)` tracks ingest position, over a file the edge rolls too; it moves with the rows it stands for. On books without a cursor the ingest starts at the end of the files: what they hold was written for other books.
- P6.7: PostgREST's process log stays on its standard output (`docker compose logs api`).
- P6.8: `ops.purge()` deletes `ops.tech_log` rows older than 90 days, revoked or expired sessions older than 90 days, `core.login_guard` rows whose window and lock both ended more than 1 day ago, and runs of `log_ingest` older than 7 days; nothing else. The purge job also deletes the database's log files last written over 90 days ago; the edge keeps 10 files of 10 MiB, 90 days at most.
- P6.9: Audit rows are never purged.
- P6.10: `sync_ops`: INSERT on `ops.tech_log` and `ops.job_run`; UPDATE on `ops.log_cursor` and on `ops.job_run` columns `finished_at`, `status`, `detail`; EXECUTE `ops.purge()`.
- P6.11: `sysadmin` reads `ops.v_tech_log` and `ops.v_job_last`; nobody writes technical logs or job runs through the API.
- P6.12: Schedule, in Casablanca time (G3.2): log ingest every minute, backup at 01:30 (Sundays with its restore test), integrity check at 02:00, purge at 02:30.
- P6.13: A job whose time passed while the machine was off, or that these books never ran, runs within 15 minutes of the start; one that failed waits for its next time. A run still open when `jobs` starts was cut short: it is marked `failed`, and does not count.

## Tests

- [P5-1] backup then restore gives the same trial balance and chain heads.
- [P5-2] the restore test marks a corrupted or truncated dump as failed; the Sysadmin home shows it.
- [P5-3] retention pruning never removes a year-end backup.
- [P5-4] the backup succeeds with row security forced on every table, and the dump holds no JWT secret.
- [P5-5] restoring an older dump gives back exactly the chain heads of its manifest.
- [P5-6] a backup file is not readable by `pg_restore` without the private key; with it, `make restore` gives the trial balance and chain heads of its manifest; no unencrypted dump stays on the volume.
- [P5-7] each manifest's heads equal the seal and audit heads at the time of its dump.
- [P5-8] the first backup after a year closes is named its year-end one, the next is a daily one beside it.
- [P6-1] a request to `/api/…?email=eq.x` appears in the technical log without its query string.
- [P6-2] a permission-denied call appears with the caller's user id.
- [P6-3] every job run writes one row with its status.
- [P6-4] the purge removes technical logs older than 90 days and touches no audit row.
- [P6-5] `sync_ops` can write only what P6.10 lists; the Sysadmin reads the `ops` views and writes nothing; user roles read no `ops` table.
- [P6-6] `overdue.sh` on books that never ran the jobs → backup, restore test, integrity check and purge, once; a day later all but the restore test.
