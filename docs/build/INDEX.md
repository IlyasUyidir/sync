# Sync — Build docs

One file per area: its rules, tables, error codes and tests together. Read only what the task needs.

## To build

1. Read `SHARED.md`.
2. For anything in `features/`, read `PLUGINS.md` and `CORE-API.md` too.
3. Read the file of the area.
4. Open a file named on its `Touches:` line only when a rule you are working on cites it.

`python3 scripts/docs.py pack bank` prints steps 1 to 3 as one text, with every rule cited from elsewhere.

## To find a rule

The id says where: `C8.4` is rule 4 of section C8, in the file that lists C8 below. `[C8-3]` is a test, in the same file. `SYNC-BNK-02` is an error code, in the file that owns the prefix.

## To review

`REVIEW-PLAN.md` cuts the project into parts, each with one sentence saying what to verify. `python3 scripts/docs.py review` lists them; `python3 scripts/docs.py review ledger | pbcopy` copies one, ready to paste. `REVIEW.md` holds the questions every part starts with.

## To change

A rule is edited only in its file. Then run `python3 scripts/docs.py check`. After a core migration, run `python3 scripts/docs.py api` first.

## Files

### Read first

- `SHARED.md` (G0, N, G, R): always, before any other file. Codes: `SYNC-PERM`.
- `PLUGINS.md` (C16): before building or reviewing anything in `features/`.
- `CORE-API.md`: every core function and table a plugin or the UI can use (generated).
- `STACK.md`: versions, images, packages; before adding a dependency or an image.

### Core

- `core/auth.md` (C1, C2): passwords, tokens, cookies, user administration. Codes: `SYNC-AUTH`, `SYNC-USR`.
- `core/audit.md` (C11, C12): audit rows, refusals, seals, integrity check.
- `core/referentials.md` (C3, C4, C5): chart of accounts, customers and suppliers, journals, fiscal years. Codes: `SYNC-REF`.
- `core/rules-engine.md` (C6): posting templates and how amounts become draft lines. Codes: `SYNC-RULE`.
- `core/drafts.md` (C7, C17): writing, submitting and discarding drafts; uploaded files. Codes: `SYNC-DOC`.
- `core/ledger.md` (C8, C9, C10): anything that posts, numbers, reverses, closes or reopens. Codes: `SYNC-ECR`, `SYNC-PER`.
- `core/read-models.md` (C13, C15): balances, core views, `upto_seal`, export stamps. Codes: `SYNC-EXP`.

### Platform

- `platform/services.md` (P1, P2): Compose, Caddy, PostgREST and Postgres settings, repository layout.
- `platform/migrations.md` (P3): writing a migration or reference data.
- `platform/tests-ci.md` (P4): test tools, demo steps, CI jobs.
- `platform/operations.md` (P5, P6): backups, restore test, scheduled jobs, log ingest.
- `platform/demo-data.md` (C14): `make reset`, the `june` and `yearend` scenarios.
- `platform/frontend.md` (P7, P8, P9): the screens identical to the mockup, `web/` layout, tokens, components, moments.

### Features

- `features/shell.md` (F1): navigation, sign-in pages, settings, users, audit viewer.
- `features/inbox.md` (F2): incoming documents. Codes: `SYNC-INB`.
- `features/journal.md` (F3): entries, drafts and validation screens.
- `features/invoices.md` (F4): sales, purchases, credit notes, payments, aged balance. Codes: `SYNC-INV`.
- `features/bank.md` (F5): statement import, bank matching, reconciliation. Codes: `SYNC-BNK`.
- `features/tva.md` (F6): TVA settings, returns, locks, filing, deadlines. Codes: `SYNC-TVA`.
- `features/reports.md` (F7): trial balance, general ledger, CPC, bilan. Codes: `SYNC-REP`.
- `features/close.md` (F8): close checklist, annual close, opening entries. Codes: `SYNC-CLO`.
- `features/home.md` (F9): key figures, to-do lists, cash projection.
- `features/command-bar.md` (F10): search and typed commands. Codes: `SYNC-CMD`.
- `features/exports.md` (F11): PDF, Excel and CSV files, export matrix.
