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

- `make reset`: deletes the local database and builds it again from `db/migrations/`, then runs the tests.
- `make test`: runs the database tests on copies of the database; your data is not touched. One file: `make test FILE=c08`.
- `sh scripts/trace.sh --missing`: lists the test ids that have no test yet.
- `make admin EMAIL=you@company.ma NAME='Your Name'`: on a new installation, adds the first sysadmin; it asks for a temporary password, to change at the first sign-in.
- `make demo`: loads the `june` demo data (`make reset` does it too). Demo users: `salma@sync-demo.ma` (accountant, `Salma-demo-2025`), `kenza@sync-demo.ma` (finance manager, `Kenza-demo-2025`), `omar@sync-demo.ma` (auditor, `Omar-demo-2025`), `ilyas@sync-demo.ma` (sysadmin, `Ilyas-demo-2025`). With demo data loaded, `make admin` is refused: the demo already has its sysadmin.
- `make psql`: opens the database. `make logs`: follows its log.
