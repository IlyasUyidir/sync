# Sync

Double-entry accounting for Moroccan SMEs (CGNC, TVA).

- `docs/ARCHITECTURE.md`: the big picture in one page.
- `docs/CDC.md`: how Sync answers the CDC, what changed, open questions.
- `docs/DECISIONS.md`: decisions and their reasons. `docs/PRIVACY.md`: personal data inventory.
- `db/migrations/`: the database, one migration per area. `db/tests/`: its tests. `jobs/`: backups, logs, integrity, with their tests.
- `web/`: the app. `caddy/`: the server in front of it.

Ids like `C8.4` in the code name the rule a line enforces. The rules (`docs/build/`) and the mockup (`design/`) are in the git history: `git show fb06215:docs/build/INDEX.md`.

## Run the database

Needs Docker Desktop running.

- `make reset`: deletes the local database and builds it again from `db/migrations/`, loads the demo, starts the app, then runs the tests.
- `make test`: runs the database tests on copies of the database; your data is not touched. One file: `make test FILE=c08`. The jobs (backups, logs, integrity): `make test FILE=jobs`.
- `make admin EMAIL=you@company.ma NAME='Your Name'`: on a new installation, adds the first sysadmin; it asks for a temporary password, to change at the first sign-in.
- `make demo`: loads the `june` demo data (`make reset` does it too). Demo users: `aya@sync-demo.ma` (accountant, `Aya-demo-2025`), `ilyas@sync-demo.ma` (finance manager, `Ilyas-demo-2025`), `omar@sync-demo.ma` (auditor, `Omar-demo-2025`), `admin@sync-demo.ma` (sysadmin, `Admin-demo-2025`). With demo data loaded, `make admin` is refused: the demo already has its sysadmin.
- `make switch SCENARIO=yearend`: puts the year-end demo in place of June (demo step 9: December to close, then the year). `make switch SCENARIO=june` starts June again. The first switch to a scenario loads it, the next ones take seconds. What was done in the demo since is lost; a database with no demo data is refused.
- `make backup-key`: once per machine, makes the key the backups are encrypted to, then a first backup and its restore test. The private key goes to `~/sync-backup-key.txt`: move it to a USB key or a password manager, since no backup opens without it.
- `make backup`: backs up now, into `backups/`; the jobs service does it every night by itself. `make restore-test`: backs up now and proves the backup restores; every week by itself.
- `make restore FILE=backups/….dump.age`: puts a backup in place of the database, after checking it. `KEY=…`: its private key. `FORCE=1`: over books in use, which are lost.
- `make rotate-jwt`: changes the key that signs sessions, after a leak.
- `make psql`: opens the database. `make logs`: follows its log.

## Run the app

- `make up`: starts the API (PostgREST), the app (Caddy) and the jobs, rebuilding the app from `web/`: open https://localhost. `make reset` and `make demo` do it too. Another site name: `SYNC_HOST=…` in `.env` (see `.env.example`) or in the shell; Make uses it as Compose does.
- The first time, trust Caddy's own certificate authority, so the browser stops warning: `security add-trusted-cert -d -r trustRoot -k ~/Library/Keychains/login.keychain-db secrets/caddy/caddy/pki/authorities/local/root.crt` (it stays across `make reset`).

## Run the frontend

Needs Node 26.12.1 and npm 11.20.0.

- In `web/`: `npm ci`, then `npm run build`, `npm run lint`, `npm test` (unit tests: formats, the plugin import rule, Home's tasks and cash line, the session and its refreshes, the French of every text).
- A new text on a screen goes through `tr` (`web/src/core/lang.ts`), and its French into `web/src/core/fr.ts`; `npm test` names the ones that have none.
