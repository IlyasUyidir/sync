# Caddy, services, secrets

## P1 Edge: Caddy

- P1.1: Only Caddy publishes ports: 443, and 80, which answers only with a 308 redirect to 443.
- P1.2: Postgres, PostgREST and jobs sit on an internal network with no host port.
- P1.3: TLS: Caddy's internal CA on the laptop; a real certificate on a domain; HSTS one year. The site's name is `SYNC_HOST` (default `localhost`); Caddy's CA and certificates live in `secrets/caddy/`, so `make reset` keeps them and the browser keeps trusting the CA. Make takes `SYNC_HOST` as Compose resolves it (the shell's value, else `.env`'s), so its messages and the end-to-end tests use the name the stack runs under.
- P1.4: Route `/api` and `/api/*` → PostgREST with the prefix stripped: `/api` is PostgREST's root, as `/api/` is.
- P1.5: Every other route → the built UI; hashed assets cached one year; `index.html` never cached, whether reached as `/`, as a route of the app or by its own name.
- P1.6: Caddy sets `X-Forwarded-For`, replacing any client value.
- P1.7: Header on every response: `Content-Security-Policy: default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; img-src 'self' blob: data:; media-src 'self'; font-src 'self'; connect-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'`.
- P1.8: The CSP never contains `'unsafe-inline'` or `'unsafe-eval'`.
- P1.9: Headers on every response: `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Permissions-Policy: camera=(), microphone=(), geolocation=()`, `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Resource-Policy: same-origin`.
- P1.10: Body limit 256 KB (256 000 bytes) on `/api`; 6 MB (6 000 000 bytes) on `/api/rpc/document_upload` only; over → 413.
- P1.11: Rate limits per IP: 10 logins per minute, 30 refreshes per minute, 600 API calls per minute; over → 429.
- P1.12: Caddy is built with its rate-limit module (`caddy/Dockerfile`).
- P1.13: The rate limits of P1.11 count an IPv6 client by its /64 network, which one subscriber holds whole (`caddy/client_net.caddy`).
- P1.14: A refusal of the edge itself (413, 429) carries the headers of P1.7 and P1.9 too.

## P2 Services, configuration, secrets

- P2.1: Compose services: `db` (PostgreSQL 16), `api` (PostgREST), `web` (Caddy + built UI), `jobs` (scheduler), one-shot `migrate`, one-shot `test` and `test-jobs`, started only by `make test` (`test` by `make test-core` too), and one-shot `restore`, started only by `make restore`.
- P2.2: Every image is pinned by digest.
- P2.3: Every long-running service (`db`, `api`, `web`, `jobs`) has a healthcheck; a one-shot service (`migrate`, `test`, `test-jobs`, `restore`) has none and is waited for by its successful exit. `api` waits for `db` and `migrate`, `web` waits for `api`. `api`'s is `postgrest --ready`, on an admin server bound inside its container; `web`'s is Caddy's admin endpoint, inside its container too; `jobs`' is a log ingest in the last 5 minutes.
- P2.4: Secrets (JWT secret of at least 32 random bytes, database passwords) are Docker secret files under `secrets/`; never in images or git. `make secrets` writes each missing file once and never replaces a password; it refuses an existing `jwt_secret` that is not one line of 64 or more hex characters. `secrets/api_db_uri` is PostgREST's connection string, written by `make secrets` from the authenticator's password, and written again, whole, whenever that password changed; `.dockerignore` keeps `secrets/` out of every build. `secrets/backup_age.pub` is no secret; it is empty until `make backup-key`.
- P2.5: `.env.example` lists names only.
- P2.6: PostgREST: `db-schemas = core,inbox,inv,bank,tva,rep,close,home,cmd,ops`, `db-anon-role = anon`, `db-pre-request = core.check_request`, `db-max-rows = 5000`, `openapi-mode = follow-privileges`, `db-plan-enabled = false`, `jwt-secret` from the secret file.
- P2.7: What can be longer than 5 000 rows is read page by page or comes as one value; the API client refuses a list as long as the limit, which may have been cut.
- P2.8: Functions are called as `POST /api/rpc/<name>`; plugin-only functions are not callable by user roles (R.31).
- P2.9: Statement timeouts: user roles 15 s; `sync_ops` and `sync_backup` 60 s; `pg_dump` sets its own session timeout to 0.
- P2.10: Postgres: `password_encryption = scram-sha-256`, `logging_collector = on`, `log_destination = jsonlog`, `log_directory` on the shared `logs` volume, `log_min_error_statement = panic`, `log_parameter_max_length_on_error = 0`, `log_connections = on`, `shared_buffers = 512MB`.
- P2.11: Run order: `migrate` applies every migration on a fresh volume, then `api` and `web` start; `make demo SCENARIO=june` runs `migrate`, then loads data with `api` and `jobs` stopped, and when the loader fails starts again those that ran and fails with the loader's status; `jobs` starts its schedule with `make up`.
- P2.12: Makefile targets: `reset`, `demo`, `up` (starts `api`, `web` and `jobs`, building the UI), `test`, `test-core`, `e2e`, `backup-key`, `backup`, `restore`, `restore-test`, `admin`, `rotate-jwt`, `psql`, `logs`.
- P2.13: Repository layout: `compose.yaml`; `.env.example`; `Makefile`; `caddy/` (`Dockerfile`, `Caddyfile`); `jobs/` (`Dockerfile`, `crontab`, one script per job, `restore.sh`, `test.sh`); `db/migrations/`; `db/schema.sql`; `db/demo/` (`load.sh`, `june.sql`, `yearend.sql`, `documents/`); `db/tests/` (`run.sh`, `setup.sql`, test files); `web/src/core/`; `web/src/plugins/<name>/`; `web/e2e/`; `scripts/docs.py`; `scripts/trace.sh`; `.github/workflows/ci.yml`.
- P2.14: PostgREST pool: `db-pool = 10`, `db-pool-acquisition-timeout = 10` (seconds; then 504). With the jobs, `migrate`, backups and the test runner, connections stay far below Postgres' `max_connections` (100).
- P2.15: `db` gets `shm_size: 256m`: parallel queries use `/dev/shm`, which Docker limits to 64 MB by default.

## Tests

- [P1-1] the headers of P1.7 and P1.9 are present on `/`, `/home`, `/index.html`, a hashed asset, `/api` responses and a 413 of the edge (P1.14); `/`, a route of the app and `/index.html` are `no-store`, a hashed asset cached one year (P1.5).
- [P1-2] the 11th login in one minute from one IP → 429, with the headers of P1.7 and P1.9 (P1.14).
- [P1-3] in the running stack only `web` publishes host ports, 80 and 443: Postgres and PostgREST ports are not reachable from the host.
- [P1-4] a body one byte over each limit of P1.10 → 413; a body at the limit is let through.
- [P1-5] the CSP contains neither `'unsafe-inline'` nor `'unsafe-eval'`.
- [P1-6] the 601st API call in one minute from one IP → 429, with the headers of P1.7 and P1.9.
- [P1-7] a login from a known address with its own `X-Forwarded-For` is audited with that address (P1.6); 601 calls from two addresses of one IPv6 /64 → 429 (P1.13).
- [P1-8] the app served by `web` signs Ilyas in through the API, shows Home, keeps the session over a reload, and the browser refuses nothing under the CSP.
- [P1-9] the 31st refresh in one minute from one IP → 429, with the headers of P1.7 and P1.9.
- [P1-10] a request to port 80 gets a 308 to the same path on https, with the headers of P1.7 and P1.9 (P1.1).
- [P1-11] `/api` answers as `/api/` does, not with the UI, and a body over 256 000 bytes to it → 413 (P1.4, P1.10).
- [P1-12] the resolved Compose configuration, every profile included, publishes only `web`'s 80 and 443 and keeps every other service on `internal` alone (P1.1, P1.2).
- [P2-1] the resolved Compose configuration contains no secret value: neither the values of synthetic secret files nor this checkout's own.
- [P2-2] every app role has a statement timeout.
- [P2-3] every image reference is pinned by digest; a reference without a digest is found too, and refused.
- [P2-4] the resolved Compose configuration gives `db` 256 MB of shared memory and sets the PostgREST pool of P2.14 and the settings of P2.6.
- [P2-5] `make secrets`: new files hold a JWT secret of 64 hex characters and the URI of the authenticator's password; a changed password rewrites the URI; an existing JWT secret is kept when valid and refused when it is not one line of 64 or more hex characters (P2.4).
- [P2-6] `SYNC_HOST` set in `.env`, or in the shell, reaches `make up`'s message and `make e2e`'s tests as it reaches Compose (P1.3).
- [P2-7] `make demo` runs `migrate` before the loader; when the loader fails, make fails with its status and an `api` that ran runs again (P2.11).
