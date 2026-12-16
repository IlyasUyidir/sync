# Migrations and seeds

Touches: `core/referentials.md`, `core/rules-engine.md`, `features/tva.md`, `features/reports.md`, `features/close.md`, `features/command-bar.md`, `features/exports.md`

SQL: `ref_cgnc`, `ref_rules`, `ref_fixes`, `ref_report_accounts`

## P3 Migrations

- P3.1: dbmate, files `db/migrations/<timestamp>_<name>.sql`, forward only, one transaction each; a fix is a new migration; down sections stay empty. One exception: a core migration may get a guard that skips a statement on an object a plugin creates later, when the statement would fail on core alone (C16.14) and a later migration cannot run before it; the guard changes nothing in a full build (`ref_fixes`, its TVA seed row).
- P3.2: Migration order: `roles_extensions` (roles, pgcrypto, btree_gist, pg_trgm), `core_base`, `core_auth`, `core_users`, `core_audit`, `core_referentials`, `core_rules`, `core_documents`, `core_drafts`, `core_engine`, `core_ledger`, `core_integrity`, `core_read_models`, `core_plugins`, `core_views`, `ops`, `ref_cgnc`, `ref_rules`, then fixes to core in date order (`core_engine_dates`), then `inv`, `inbox` (after `inv`, which it calls), `bank`, `tva`, `rep`, `close`, `home`, `cmd`. A database is built in timestamp order from either all the migrations or the core ones only (`roles_extensions`, `core_*`, `ops`, `ref_*`, C16-3); plugins added later to a core-only database are not supported. `ref_rules` seeds core tables only; each plugin migration seeds its own tables (TVA account roles, deadline rule, cash limits and 106-I prefixes in `tva`; layouts in `rep`; checklist items in `close`; command words in `cmd`).
- P3.3: The first migration runs as superuser and creates roles and extensions; every other object is owned by `sync_owner` or a plugin owner role.
- P3.4: Reference data are migrations: CGNC accounts, journals, TVA codes and rates, templates, statement layouts, command words, TVA settings, checklist items. Demo data never is.
- P3.5: Seeded CGNC subset, classes 1–7: every account the templates, layouts, demo and statements need, plus the main 4-digit accounts of each class, with official French labels; includes 1181, 3455, 3456, 34551, 34552, 4421, 4455, 4456, 4481, 6147, the accounts of the statement lines of F7.27 (1710, 1720, 2710, 2720, 2941, 2948, 2951, 2958, 3462) and the provision charges 6196 and 6392; `needs_party` on 3421, 4411, 4421, 4481.
- P3.6: Seeded TVA rates: `valid_from 2020-01-01`, plus the LF 2024–2026 steps for the seeded codes that changed.
- P3.7: Other seeds: the `system` user (in `ref_cgnc`, the first seed, as it signs P3.10), journals (C5.7), templates (C6.19–C6.31), `core.plugin`, `core.export_role` (F11.10–F11.22), TVA account roles (F6.7), default deadline rule (F6.4), cash limits 5 000 / 50 000 with `over_limit = whole` (F6.5), dated 2000-01-01 like the deadline rule and the 106-I prefix (a start before every supported year), 106-I prefixes (F6.6), CPC and bilan layouts (F7.7), command words (F10.3), default checklist items (F8.3). Core seed migrations run as `sync_owner`, which holds an INSERT policy on each seeded table (row security stays forced); a plugin's migration seeds its own tables as its owner role (P3.2).
- P3.8: After migrating, `db/schema.sql` is dumped and committed; CI checks it matches a fresh migrate.
- P3.9: Lint refuses a migration that DROPs, UPDATEs, DELETEs or TRUNCATEs an append-only table (G7.4).
- P3.10: A seed migration turns row audit off while it inserts, then writes one audit row as the `system` user: action `seed`, object the migration's name, `after` the row counts. No seeded row has its own audit row. A plugin's seeded defaults get theirs too (`tva`, written by `ref_fixes`).

## Tests

- [P3-1] on a fresh database, migrate then status → nothing pending.
- [P3-2] the committed `schema.sql` equals the dump of a fresh migrate.
- [P3-3] a migration with a DELETE on `core.entry_line` fails the lint.
- [P3-4] after the migrations, `sync_backup` and the four user roles cannot execute any function of schema `ext`; the owner roles can.
- [P3-5] after the migrations the audit trail starts with exactly one `seed` row per seed migration, by the `system` user, and holds no row per seeded row.
- [P3-6] every seeded template, republished unchanged by a Finance manager, is accepted; a preview of each gives balanced lines.
- [P3-7] the seeded journals and TVA rates are exactly those of C5.7 and P3.6; an accountant's draft in `AN` is refused.
- [P3-8] after the migrations 2832 and 2833 have their CGNC labels, a 2025 purchase at `T14_TR` gives 12 %, and `TVA_NONDED` is retired.
