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

- `make reset`: deletes the local database and builds it again from `db/migrations/`.
- `make psql`: opens it. `make logs`: follows its log.
