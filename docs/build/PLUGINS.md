# Plugin contract

SQL: `core_plugins`, `core_plugin_grants`, `core_cmd_grants`

## C16 Plugin contract (studs)

- C16.1: Each plugin owns one schema through its own owner role and reaches core only through studs 1–8 (a stud function may call an inner `_put` function of core, so that one is granted too; `core.draft_create_system`, `core.year_rollover`, `core.close_check_messages`: non-stud entries of `sync_close`, F8).
- C16.2: Stud 1, read: SELECT on core views and on the core tables listed in its migration, each with one `<role>_select` policy written there, and EXECUTE on `core.today()` and the core read functions its rules call.
- C16.3: Stud 2, create drafts: EXECUTE `core.draft_from_template`, `core.draft_regenerate`, `core.draft_create_lines`, `core.template_preview`, and `core.draft_discard` to replace a draft it made; drafts are made and discarded as the calling user (`core.me()`).
- C16.4: Stud 3, attach data: EXECUTE `core.draft_set_meta`, writing only `meta -> <its meta key>`; meta is copied to the entry at validation.
- C16.5: Stud 4, react: a deferred constraint trigger `AFTER INSERT ON core.entry` named `m_<nn>_<plugin>`, reading `NEW.meta`; its function is `SECURITY DEFINER` owned by the plugin; it runs after all lines exist and may use line ids. It writes no audit row (C12.10).
- C16.6: Reaction order: `m_10_inv`, `m_20_bank`, `m_30_tva`; `core.plugin.reaction_order` holds the number; a catalog test checks each trigger name against it. GUARD: deferred triggers fire in name order; TVA reads the matches the invoice reaction creates.
- C16.7: Stud 5, refuse: a `BEFORE INSERT` trigger on `core.entry_line` or `core.entry` raising a `SYNC-…` code.
- C16.8: Stud 6, check a draft: a row in `core.draft_check (code, plugin, fn)`; `fn(draft_id uuid, mode text) returns table(severity text, message text)`; mode `submit`, `approve` or `reverse`; severity `block` or `warn`.
- C16.9: Stud 7, block a close: a row in `core.close_check (code, plugin, fn, label)`; `fn(period_id int) returns setof text` (blocker messages).
- C16.10: `core.plugin (code, db_role, meta_key, reaction_order)` registers each plugin.
- C16.11: A plugin never adds columns to core tables, never writes core rows directly, never stores a total computable from `core.entry_line` (a record its rules freeze, such as `tva.return_item`, is not a total), never writes another plugin's schema.
- C16.12: Allowed reads and calls between plugins (all others refused): `inbox` → `inv` (calls `inv.invoice_create`; finds that invoice's draft in core by `meta.inv.invoice_id`); `inv` → `tva` (`tva.first_unlocked_day()`, `tva.is_filed(d)`, `tva.cash_limit`, the advisory lock `tva` shared (F6.39), only once `tva` exists); `bank` → `inv` (`inv.v_invoice`, open invoices for suggestions; the Bank screen calls `inv.payment_draft` as the user, F5.46, P8.2); `tva` → `inv` (invoices, matches, payment evidence, open payments); `close` → `tva`, `bank` (only through `core.close_check_messages`), `rep` (`rep.bilan_balanced`, once it exists), and, for its screen, with the caller's rights, `bank.account`, `bank.reconciliation`, `tva.returns()`, `tva.next_deadline()` (F8.29); `home` → `inv.v_invoice`, `inv.v_open_item`, `inv.reminder`, `tva.v_return`, `tva.v_next_deadline`, `tva.next_deadline()`, `tva.returns()`, `bank.account`, `bank.reconciliation`, `inbox.v_item`, `close.month_track` (the board, F9.14), read by `sync_home`; the Home screen calls `inv.remind` as the user (F9.23, P8.2); `cmd` → `inv.v_invoice` (search in every status; payment candidates, F10.10), core search views; no write and no call into `inv` (F10.2).
- C16.13: A plugin's tables in G7.4 are append-only like core records; its others change in place, audited.
- C16.14: Core migrations alone build a working database, whose grants are the full build's less those the plugin migrations add.
- C16.15: A plugin's migration grants EXECUTE on its `core.draft_check` and `core.close_check` functions to `sync_engine`, which calls them.
- C16.16: A plugin's migration grants EXECUTE on the stud 2 functions it calls (`core.draft_from_template`, `core.draft_regenerate`, `core.template_preview`, `core.draft_discard`) to its own role; `core.draft_create_lines`, `core.draft_set_meta`, `core.audit`, `core.refusal` and the proof stay only with plugins that call them.
- C16.17: The `tva` migration also grants SELECT on `tva.nondeductible_prefix` to `sync_engine` (C6.39).
- C16.18: `core.draft_create_lines` and `core.draft_set_meta` find the calling plugin from its proof: the row of `core.plugin_secret` that only its role can read (the backup role's dump, P5.3, is the exception, as in R.44).
- C16.19: `core.close_check_messages(period_id)`: `core.period_blockers` with each message's check code and label; caller `sync_close`.
- C16.20: Stud 8, check an export: a row in `core.export_check (code, plugin, fn)`; `fn(kind text, params jsonb, upto_seal bigint)` raises a `SYNC-…` code to refuse; `params` hold the caller's parameters with the stamp's `year_id`, `date_from` and `date_to`; `core.export_log` runs every check after taking the stamp's seal.

## Tests

- [C16-1] no plugin role has INSERT, UPDATE, DELETE or TRUNCATE on any core table (catalog test).
- [C16-2] a plugin writing `meta` under another plugin's key → refused.
- [C16-3] core migrations alone build a working database: `make test-core` runs the C and G test files (`c*.sql`, `races.sql`, `g_shared.sql`) on a database of the core migrations only, and all pass, each books reader reading the Journal's month among them; on both builds no core function, table, view or constraint depends on a plugin's object. C tests that need a plugin live in that plugin's file (C9-8 in `f06_tva.sql`).
- [C16-4] no function in an app schema is executable by `PUBLIC`; each function's grants equal the callers its rule names, those a plugin's migration adds counted only when that plugin is installed (same test on both builds).
- [C16-5] plugin reactions run in their declared order (invoice, bank, then TVA), whatever their names; on the full build their names are exactly `m_10_inv m_20_bank m_30_tva` (core alone: none).
