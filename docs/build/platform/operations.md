# Backups, jobs, technical logs

Touches: `core/audit.md`

SQL: `ops` (to write)

## P5 Backups and restore test

- P5.1: Daily at 01:30: custom-format dump by `sync_backup`, with `--exclude-table-data=core.jwt_key`, plus a manifest: time, size, SHA-256, both chain heads, entry count, trial-balance digest.
- P5.2: On restore, `migrate` writes `core.jwt_key` back from the secret file.
- P5.3: `sync_backup` has `pg_read_all_data` and `BYPASSRLS`, and no write grant. GUARD: row security is forced on every table and `pg_read_all_data` does not bypass it; `pg_dump` fails on tables whose policies hide rows.
- P5.4: Retention: 14 daily, 8 weekly, 24 monthly.
- P5.5: After each annual close, a year-end backup is kept at least 10 years; pruning never removes it.
- P5.6: Weekly restore test: restore the latest dump into a scratch database, run `core.verify_integrity()` there, compare chain heads, counts and digest with the manifest; the result is one `ops.job_run` row.
- P5.7: `make backup`; `make restore FILE=…` refuses a non-empty database without `FORCE=1`.
- P5.8: Backups on their own volume, files mode 0600.
- P5.9: Off-site copies and encryption are not built.

## P6 Jobs and technical logs

- P6.1: The `jobs` service runs: backup and restore test (P5), nightly integrity check (C12.16), log ingest every minute, purge.
- P6.2: Each job run writes one `ops.job_run` row: job (`backup`, `restore_test`, `integrity`, `log_ingest`, `purge`), start, end, status (`running`, `ok`, `failed`), detail (sizes, counts, heads; never book data).
- P6.3: Ingested into `ops.tech_log`: Caddy access and error log (JSON), Postgres log (JSON, user id from `application_name` `u:<uuid>`), the jobs' own output.
- P6.4: Redaction at ingest: path without query string; no header except user agent.
- P6.5: Redaction at ingest for Postgres: only time, severity, SQL state, message, role, user id; never statement text or parameters.
- P6.6: `ops.log_cursor (file, inode, offset)` tracks ingest position.
- P6.7: PostgREST's process log stays on its standard output (`docker compose logs api`).
- P6.8: `ops.purge()` deletes `ops.tech_log` rows older than 90 days, revoked or expired sessions older than 90 days, and `core.login_guard` rows whose window and lock both ended more than 1 day ago; nothing else.
- P6.9: Audit rows are never purged.
- P6.10: `sync_ops`: INSERT on `ops.tech_log` and `ops.job_run`; UPDATE on `ops.log_cursor` and on `ops.job_run` columns `finished_at`, `status`, `detail`; EXECUTE `ops.purge()`.
- P6.11: `sysadmin` reads `ops.v_tech_log` and `ops.v_job_last`; nobody writes technical logs or job runs through the API.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
ops.tech_log                                        -- purged after 90 days by ops.purge()
  id           bigint generated always as identity pk
  at           timestamptz not null
  source       text not null check (source in ('caddy','postgres','jobs'))
  level        text not null
  message      text not null check (length(message) <= 2000)
  http_method  text null
  http_path    text null                            -- query string removed at ingest
  http_status  smallint null
  duration_ms  int null
  user_id      uuid null                            -- from application_name 'u:<uuid>'
  ip           inet null
  sqlstate     text null
  db_role      text null
index on tech_log (at), (source, level)

ops.log_cursor
  file    text pk
  inode   bigint not null
  offset  bigint not null

ops.job_run
  id           bigint generated always as identity pk
  job          text not null check (job in ('backup','restore_test','integrity','log_ingest','purge'))
  started_at   timestamptz not null
  finished_at  timestamptz null
  status       text not null check (status in ('running','ok','failed'))
  detail       jsonb not null default '{}'          -- sizes, counts, chain heads; never book data
```

## Tests

- [P5-1] backup then restore gives the same trial balance and chain heads.
- [P5-2] the restore test marks a corrupted or truncated dump as failed; the Sysadmin home shows it.
- [P5-3] retention pruning never removes a year-end backup.
- [P5-4] the backup succeeds with row security forced on every table, and the dump holds no JWT secret.
- [P5-5] restoring an older dump gives back exactly the chain heads of its manifest.
- [P6-1] a request to `/api/…?email=eq.x` appears in the technical log without its query string.
- [P6-2] a permission-denied call appears with the caller's user id.
- [P6-3] every job run writes one row with its status.
- [P6-4] the purge removes technical logs older than 90 days and touches no audit row.
