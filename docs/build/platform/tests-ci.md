# Tests and CI

Touches: `core/auth.md`, `core/audit.md`, `core/rules-engine.md`, `core/drafts.md`, `core/ledger.md`, `core/read-models.md`, `platform/migrations.md`, `platform/operations.md`, `features/shell.md`, `features/inbox.md`, `features/journal.md`, `features/invoices.md`, `features/bank.md`, `features/tva.md`, `features/reports.md`, `features/close.md`, `features/exports.md`, `platform/demo-data.md`

## P4 Tests and CI

- P4.1: Database tests: pgTAP, one file per feature in `db/tests/` (`c01_auth.sql` … `c16_studs.sql`, `f02_inbox.sql` … `f11_exports.sql`, `p03_migrations.sql` …); tests where two users act at the same moment are in `races.sql`. Each test is a function of schema `test` whose name starts with its test id. `setup.sql` holds the helpers and the shared data. `run.sh` gives each file its own copy of a freshly migrated database, never the database `sync`. `make test-core` runs the C and G files on the core migrations alone (C16-3).
- P4.2: UI logic tests: Vitest (G2 parsing, formatting, refresh coordinator, CSV mapping, export builders, command parser).
- P4.3: End-to-end tests: Playwright against the full stack with demo data: `web/e2e/demo-step-1.spec.ts` … `web/e2e/demo-step-9.spec.ts`, `web/e2e/roles.spec.ts` (role-matrix smoke test) and `web/e2e/identity.spec.ts` (the screens against the golden mockup).
- P4.4: Demo step 1: sysadmin: security log, a suspicious lock, technical logs, backup status (C1, C2, C11, F1, P5, P6).
- P4.5: Demo step 2: supplier invoice from the Inbox; accountant submits, finance manager validates (F2, F4, C6, C7, C8).
- P4.6: Demo step 3: a mistake fixed by reversal (C9, F3).
- P4.7: Demo step 4: customer invoice, payment matched, aged balance (F4).
- P4.8: Demo step 5: TVA return prepared, validated, locked (F6).
- P4.9: Demo step 6: CPC → bilan, exported to PDF with its stamp (F7, F11, C15).
- P4.10: Demo step 7: month closed from its checklist (C10, F8, F5).
- P4.11: Demo step 8: auditor: read-only, audit trail, integrity check, audit extract (C11, C12, F1, F11).
- P4.12: Demo step 9: annual close and opening entries, scenario `yearend` (F8).
- P4.13: `scripts/trace.sh`: every test id in `docs/build/` ↔ every test name. `--all` also fails on an id with no test; CI uses it once every test is written.
- P4.14: GitHub Actions on every pull request: lint and type check, schema check (P3.8), database tests, UI tests, end-to-end tests, image build, dependency audit (high and above fails), secret scan.
- P4.15: Branch protection on `main` requires every CI job.

## Tests

- [P4-1] the traceability script fails when an id has no test, and when a test names an unknown id.
- [P4-2] the 9 demo steps pass end to end.
- [P4-3] the 9 demo steps run end to end in the database, each made of the calls its users make, from one company and one year to the next, on a small fixture of its own (C14's data is the loader's, tested by C14-1 to C14-3): each close check by its code, the stamped bilan read at its stamp, an audit extract that holds the week's events, the opening entries compared line by line.
