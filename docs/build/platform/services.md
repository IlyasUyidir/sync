# Caddy, services, secrets

## P1 Edge: Caddy

- P1.1: Only Caddy publishes ports: 443, and 80 redirecting to 443.
- P1.2: Postgres, PostgREST and jobs sit on an internal network with no host port.
- P1.3: TLS: Caddy's internal CA on the laptop; a real certificate on a domain; HSTS one year. The site's name is `SYNC_HOST` (default `localhost`); Caddy's CA and certificates live in `secrets/caddy/`, so `make reset` keeps them and the browser keeps trusting the CA.
- P1.4: Route `/api/*` → PostgREST with the prefix stripped.
- P1.5: Every other route → the built UI; hashed assets cached one year; `index.html` never cached.
- P1.6: Caddy sets `X-Forwarded-For`, replacing any client value.
- P1.7: Header on every response: `Content-Security-Policy: default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; img-src 'self' blob: data:; media-src 'self'; font-src 'self'; connect-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'`.
- P1.8: The CSP never contains `'unsafe-inline'` or `'unsafe-eval'`.
- P1.9: Headers on every response: `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Permissions-Policy: camera=(), microphone=(), geolocation=()`, `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Resource-Policy: same-origin`.
- P1.10: Body limit 256 KB on `/api`; 6 MB on `/api/rpc/document_upload` only; over → 413.
- P1.11: Rate limits per IP: 10 logins per minute, 30 refreshes per minute, 600 API calls per minute; over → 429.
- P1.12: Caddy is built with its rate-limit module (`caddy/Dockerfile`).
- P1.13: The rate limits of P1.11 count an IPv6 client by its /64 network, which one subscriber holds whole (`caddy/client_net.caddy`).
- P1.14: A refusal of the edge itself (413, 429) carries the headers of P1.7 and P1.9 too.

## P2 Services, configuration, secrets

- P2.1: Compose services: `db` (PostgreSQL 16), `api` (PostgREST), `web` (Caddy + built UI), `jobs` (scheduler), one-shot `migrate`, and one-shot `test`, started only by `make test`.
- P2.2: Every image is pinned by digest.
- P2.3: Every service has a healthcheck; `api` waits for `db`, `web` waits for `api`. `api`'s is `postgrest --ready`, on an admin server bound inside its container; `web`'s is Caddy's admin endpoint, inside its container too.
- P2.4: Secrets (JWT secret of at least 32 random bytes, database passwords) are Docker secret files under `secrets/`; never in images or git. `secrets/api_db_uri` is PostgREST's connection string, written by `make secrets` from the authenticator's password; `.dockerignore` keeps `secrets/` out of every build.
- P2.5: `.env.example` lists names only.
- P2.6: PostgREST: `db-schemas = core,inbox,inv,bank,tva,rep,close,home,cmd,ops`, `db-anon-role = anon`, `db-pre-request = core.check_request`, `db-max-rows = 5000`, `openapi-mode = follow-privileges`, `db-plan-enabled = false`, `jwt-secret` from the secret file.
- P2.7: Exports read more than 5 000 rows by paging.
- P2.8: Functions are called as `POST /api/rpc/<name>`; plugin-only functions are not callable by user roles (R.31).
- P2.9: Statement timeouts: user roles 15 s; `sync_ops` and `sync_backup` 60 s; `pg_dump` sets its own session timeout to 0.
- P2.10: Postgres: `password_encryption = scram-sha-256`, `logging_collector = on`, `log_destination = jsonlog`, `log_directory` on the shared `logs` volume, `log_min_error_statement = panic`, `log_parameter_max_length_on_error = 0`, `log_connections = on`, `shared_buffers = 512MB`.
- P2.11: Run order: `migrate` applies every migration on a fresh volume, then `api` and `web` start; `make demo SCENARIO=june` loads data; `jobs` starts its schedule.
- P2.12: Makefile targets: `reset`, `demo`, `up` (starts `api` and `web`, building the UI), `test`, `e2e`, `backup`, `restore`, `restore-test`, `admin`, `rotate-jwt`, `psql`, `logs`.
- P2.13: Repository layout: `compose.yaml`; `.env.example`; `Makefile`; `caddy/` (`Dockerfile`, `Caddyfile`); `jobs/` (`Dockerfile` with postgres client, dbmate, cron; `crontab`, `backup.sh`, `restore_test.sh`, `integrity.sh`, `ingest_logs.sh`, `purge.sh`); `db/migrations/`; `db/schema.sql`; `db/demo/` (`load.sh`, `june.sql`, `yearend.sql`, `documents/`); `db/tests/` (`run.sh`, `setup.sql`, test files); `web/src/core/`; `web/src/plugins/<name>/`; `e2e/`; `scripts/docs.py`; `scripts/trace.sh`; `.github/workflows/ci.yml`.
- P2.14: PostgREST pool: `db-pool = 10`, `db-pool-acquisition-timeout = 10` (seconds; then 504). With the jobs, `migrate`, backups and the test runner, connections stay far below Postgres' `max_connections` (100).
- P2.15: `db` gets `shm_size: 256m`: parallel queries use `/dev/shm`, which Docker limits to 64 MB by default.

## Tests

- [P1-1] the headers of P1.7 and P1.9 are present on `/`, on `/api` responses and on a 413 of the edge (P1.14); a route of the app is `no-store`, a hashed asset cached one year (P1.5).
- [P1-2] the 11th login in one minute from one IP → 429.
- [P1-3] Postgres and PostgREST ports are not reachable from the host.
- [P1-4] a body over the limit → 413.
- [P1-5] the CSP contains neither `'unsafe-inline'` nor `'unsafe-eval'`.
- [P1-6] the 601st API call in one minute from one IP → 429.
- [P1-7] a client's own `X-Forwarded-For` reaches PostgREST replaced by the client's address (P1.6); 601 calls from two addresses of one IPv6 /64 → 429 (P1.13).
- [P1-8] the app served by `web` signs Ilyas in through the API, shows Home, keeps the session over a reload, and the browser refuses nothing under the CSP.
- [P2-1] the resolved Compose configuration contains no secret value.
- [P2-2] every app role has a statement timeout.
- [P2-3] every image reference is pinned by digest.
- [P2-4] the resolved Compose configuration gives `db` 256 MB of shared memory and sets the PostgREST pool of P2.14 and the settings of P2.6.
