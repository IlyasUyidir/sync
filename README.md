# Sync

Double-entry accounting for Moroccan SMEs (CGNC, TVA).

- `docs/ARCHITECTURE.md`: the big picture in one page.
- `docs/build/INDEX.md`: rules, tables and tests, one file per area. Start here to build or review.
- `docs/build/REVIEW-PLAN.md`: the project cut into parts to review, one command and one sentence each.
- `docs/CDC.md`: how Sync answers the CDC, what changed, open questions.
- `docs/DECISIONS.md`: decisions and their reasons. `docs/PRIVACY.md`: personal data inventory.
- `db/migrations/`: the database, one migration per area.

## Run the database

Needs Docker Desktop running.

- `make reset`: deletes the local database and builds it again from `db/migrations/`, loads the demo, starts the app, then runs the tests.
- `make test`: runs the database tests on copies of the database; your data is not touched. One file: `make test FILE=c08`. The jobs (backups, logs, integrity): `make test FILE=jobs`.
- `sh scripts/trace.sh --missing`: lists the test ids that have no test yet.
- `make admin EMAIL=you@company.ma NAME='Your Name'`: on a new installation, adds the first sysadmin; it asks for a temporary password, to change at the first sign-in.
- `make demo`: loads the `june` demo data (`make reset` does it too). Demo users: `aya@sync-demo.ma` (accountant, `Aya-demo-2025`), `ilyas@sync-demo.ma` (finance manager, `Ilyas-demo-2025`), `omar@sync-demo.ma` (auditor, `Omar-demo-2025`), `admin@sync-demo.ma` (sysadmin, `Admin-demo-2025`). With demo data loaded, `make admin` is refused: the demo already has its sysadmin.
- `make switch SCENARIO=yearend`: puts the year-end demo in place of June (demo step 9: December to close, then the year). `make switch SCENARIO=june` starts June again. The first switch to a scenario loads it, the next ones take seconds. What was done in the demo since is lost; a database with no demo data is refused.
- `make backup-key`: once per machine, makes the key the backups are encrypted to, then a first backup and its restore test. The private key goes to `~/sync-backup-key.txt`: move it to a USB key or a password manager, since no backup opens without it.
- `make backup`: backs up now, into `backups/`; the jobs service does it every night by itself. `make restore-test`: backs up now and proves the backup restores; every week by itself.
- `make restore FILE=backups/….dump.age`: puts a backup in place of the database, after checking it. `KEY=…`: its private key. `FORCE=1`: over books in use, which are lost.
- `make rotate-jwt`: changes the key that signs sessions, after a leak.
- `make psql`: opens the database. `make logs`: follows its log.

## Run the app

- `make up`: starts the API (PostgREST), the app (Caddy) and the jobs, rebuilding the app from `web/`: open https://localhost. `make reset` and `make demo` do it too. Another site name: `SYNC_HOST=…` in `.env` (see `.env.example`) or in the shell; Make and the tests use it as Compose does.
- The first time, trust Caddy's own certificate authority, so the browser stops warning: `security add-trusted-cert -d -r trustRoot -k ~/Library/Keychains/login.keychain-db secrets/caddy/caddy/pki/authorities/local/root.crt` (it stays across `make reset`).
- `make e2e`: the end-to-end tests against the running app, the edge tests included (headers, limits, rate limits). Needs the `sync_june_0` checkpoint once: `make reset CHECKPOINT=1`. Demo step 9's test is skipped until `make switch SCENARIO=yearend` has run once. The first time: `cd web && npx playwright install chromium`.
- `python3 -m unittest scripts/tests/test_services.py`: the services as Compose resolves them (ports, networks, secrets, pinned images, PostgREST settings).
- `python3 -m unittest scripts/tests/test_make.py`: the Makefile's own steps (secrets, `SYNC_HOST`, `make demo`'s order and its failure), with Docker replaced by a stub.

## Run the frontend

Needs Node 26.12.1 and npm 11.20.0 (STACK.md H.4).

- `python3 scripts/ui.py golden`: builds `design/golden/` from the mockup and `design/patches.json`.
- `python3 scripts/ui.py font`: copies the mockup's font into `web/public/fonts/`.
- `python3 scripts/ui.py signin`: copies the mockup's ink drawing into `web/src/core/signin/ink.js`, and its film and still frame into `web/public/signin/`.
- `python3 scripts/ui.py check`: `tokens.css` against the golden, no literal colours or sizes in `web/src`, the font file, the sign-in's drawing, film and still frame.
- `python3 -m unittest discover -s scripts/tests`: the tests of `scripts/ui.py`.
- In `web/`: `npm ci`, then `npm run build`, `npm run lint`, `npm test` (unit tests: formats, the plugin import rule, Home's tasks and cash line, the session and its refreshes).
- In `web/`: `npm run e2e` compares the app with the golden for each state of `design/states.json` (P7.8), and checks the build (P8-4). It needs the database with the `sync_june_0` checkpoint (`make reset CHECKPOINT=1`); with Docker, run it as `SYNC_PSQL='docker compose -f ../compose.yaml exec -T db psql -U postgres' npm run e2e`. The first time: `npx playwright install chromium`.
