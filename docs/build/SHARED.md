# Shared rules

SQL: `roles_extensions`, `core_base`, `core_caller_checks`, `core_integrity_caller`

## G0 Contract

- G0.1: Build only what `docs/build/` lists.
- G0.2: Table and column definitions: `db/migrations/`; for a schema with no migration yet, the `## Tables` block of its file, which is removed once the migration exists. Where a `## Tables` block and a rule differ, the rule wins.
- G0.3: The mockup `design/Sync.html` is the visual contract: the app looks exactly like it (`platform/frontend.md`). Where its content differs from `docs/build/` (account numbers, amounts and their format, dates, labels, who may reverse, validate or reopen, draft numbers), `docs/build/` wins, and the generated golden copy of the mockup records the difference.
- G0.4: A `GUARD` tag marks a rule that must stay exactly as written, even if a simpler form looks equivalent.
- G0.5: Versions, images and packages: STACK.md.
- G0.6: The text of a rule lives only in its file under `docs/build/`. The code that enforces it carries the id as a comment (`-- C8.4`, with `GUARD` after the id of a `GUARD` rule). An id is never reused.

## N Names

- N.1: Database roles of users: `accountant`, `finance_manager`, `auditor`, `sysadmin`, and `system` (a non-login user: a value of `core.app_role` and a row of `core.app_user`, not a PostgreSQL role).
- N.2: Books readers = `accountant`, `finance_manager`, `auditor`.
- N.3: Books = ledger, drafts, invoices, bank, TVA, reports.
- N.4: Ledger tables = `core.entry`, `core.entry_line`, `core.entry_seal`.
- N.5: Validate = call `core.draft_approve` on a `submitted` draft; a validated entry is a row of `core.entry`.
- N.6: Draft statuses (`core.draft_status`): `draft`, `submitted`, `rejected`, `posted`, `discarded`.
- N.7: Live draft = a draft whose status is `draft`, `submitted` or `rejected`.
- N.8: Collective accounts = 3421, 4411, 4481, 4421 and their sub-accounts.
- N.9: Today = `core.today()`.
- N.10: Opening entries = the entry in journal `AN`; AN draft = its draft.
- N.11: TVA accounts = accounts with role `collected`, `deductible_goods` or `deductible_assets` in `tva.account_role`.
- N.12: TVA regimes: `encaissements`, `debits`.
- N.13: Invoice statuses: `draft`, `submitted`, `rejected`, `discarded`, `open`, `partly_paid`, `paid`, `overdue`, `credited`, `cancelled`.
- N.14: Audit categories: `security`, `admin`, `referential`, `rule`, `draft`, `ledger`, `period`, `plugin`, `export`, `refusal`.
- N.15: Plugins (code, schema, owner role, meta key): `inbox`, `inv`, `bank`, `tva`, `rep`, `close`, `home`, `cmd`; owner role `sync_<code>`; meta key = the code.
- N.16: Period = one row of `core.period`: a calendar month cut at the fiscal year's edges.

## G Global

- G1.1: Money is `numeric(14,2)`, in MAD.
- G1.2: Never floating point for money or rates.
- G1.3: Rates are `numeric(5,4)`.
- G1.4: Rounding is half-up to 2 decimals, done once, only where a rule says so.
- G1.5: The database computes every total, balance and tax; the UI only displays them.
- G2.1: Amounts display as `2 700,00`; negatives as `−2 700,00`.
- G2.2: Amount input accepts digits, spaces, one decimal separator (comma or dot), at most 2 decimals.
- G2.3: Amount input holding both a comma and a dot → refused.
- G2.4: Amount input where a separator is followed by exactly three digits (`2,700`, `2.700`) → refused.
- G2.5: `2,70` and `2 700` are accepted.
- G2.6: The UI shows the parsed amount before saving.
- G3.1: Dates display as `29/06/2025`; date inputs take `dd/mm/yyyy`.
- G3.2: Time zone: Africa/Casablanca.
- G3.3: `core.today()` = `coalesce(core.company.demo_today, (now() at time zone 'Africa/Casablanca')::date)`.
- G3.4: Timestamps (`validated_at`, audit `at`, sessions, token expiry) always use the real clock, never `core.today()`.
- G3.5: The demo date is set only by the demo loader, only in demo mode, never through the API.
- G3.6: While a demo date is set, every screen after sign-in shows the badge "Demo date dd/mm/yyyy" with that date; the sign-in page has no session to read it from and shows none.
- G4.1: UI text is English.
- G4.2: CGNC account labels and statement rubrics are in official French.
- G5.1: Every rule is enforced in PostgreSQL; UI checks are comfort only.
- G5.2: A call to the API made by hand gets the same refusals as the UI.
- G5.3: Every app table has `ENABLE ROW LEVEL SECURITY` and `FORCE ROW LEVEL SECURITY`. GUARD: `SECURITY DEFINER` functions run as the table owner, which bypasses policies that are not forced.
- G5.4: Every `SECURITY DEFINER` function that can be called checks its caller itself with `core.me()`. Trigger functions are exempt: they cannot be called directly. So are `core.audit` and `core.refusal`: no user role holds EXECUTE on them, only the engine and the plugin owner roles whose functions call them (C16.16), from functions that already checked the caller. So is `core.today()`, which the callers of the home figures execute (F9.8): it returns only the date `core.whoami()` already gives. So are `core.login`, `core.refresh`, `core.check_request` (no caller yet), `core.me()` (the check) and `ops.purge()` (the jobs). Without a token, `core.logout` ends only its refresh cookie's session (C1.34) and `core.verify_integrity` runs only for `sync_ops` (C12.17).
- G5.5: A catalog test checks every table in an app schema has row security enabled and forced ([G5-1]).
- G6.1: Every refusal has a code (`SYNC-ECR-01`) and one plain English sentence saying what to do (codes: `## Error codes` of the file that owns the prefix). A call that names an id that does not exist raises `no_data_found` (HTTP 404) with a plain message and needs no code.
- G6.2: The UI shows the sentence as is and the code in small text.
- G6.3: Refusals are raised with `RAISE EXCEPTION USING ERRCODE = 'PT' || <HTTP status of the code>, MESSAGE = <sentence>, HINT = <code>`. A sensitive function (C11.13) returns the same body instead, and is declared `json`: its value is the JSON of what its rule says it returns.
- G7.1: Accounts, parties, users, journals and templates are never deleted: they are deactivated or retired.
- G7.2: A validated entry is corrected only by a reversal (C9).
- G7.3: A discarded draft is kept, with status `discarded`.
- G7.4: Append-only tables: `core.entry`, `core.entry_line`, `core.entry_seal`, `core.audit_log`, `core.export_log`, `core.document`, `core.tva_rate`, `inbox.item_event`, `inv.invoice_number`, `inv.invoice_snapshot`, `inv.payment`, `inv.allocation`, `inv.reminder`, `bank.statement_line`, `bank.match_group`, `bank.match_member`, `bank.unmatch`, `tva.setting`, `tva.deadline_rule`, `tva.cash_limit`, `tva.return_item`, `tva.lock`, `tva.filing`, `close.tick`, `close.rollover`.
- G7.5: On every append-only table no runtime role has UPDATE, DELETE or TRUNCATE; only the owning function role has INSERT.
- G7.6: On every append-only table a `BEFORE UPDATE OR DELETE` row trigger and a `BEFORE TRUNCATE` statement trigger raise `SYNC-ECR-00`.
- G7.7: Only `core.draft_line`, `inv.invoice_item` and `inv.tax_override` rows are ever deleted, and only while their draft is `draft` or `rejected`.
- G8.1: Accounting records are kept at least 10 years.
- G8.2: No role has a delete path to accounting records.
- G8.3: Never store a national ID (CIN), a birth date or free notes about an individual.
- G8.4: A request to erase personal data is refused while the 10-year retention runs; the message says so.
- G9.1: Fonts: screens use the mockup's Archivo and the system monospace; exported PDFs embed IBM Plex Sans and IBM Plex Mono. All self-hosted.
- G9.2: Dark ink on a light paper background.
- G9.3: Orange only for problems (blockers, overdue, broken).
- G9.4: State is never shown by colour alone: always an icon or a word too.
- G9.5: Amounts are right-aligned, with tabular figures.
- G9.6: Contrast meets WCAG AA.
- G10.1: Each test id in a `## Tests` block is exactly one test whose name starts with that id.
- G10.2: CI fails if a test id has no test, or a test names an unknown id.
- G10.3: A rule with no test id of its own is covered by a test of its section.

## R Roles and access

- R.1: Each user has exactly one role.
- R.2: A role is refused by the database for every capability not listed for it in R.3–R.18.
- R.3: Read books: `accountant`, `finance_manager`, `auditor`.
- R.4: Write drafts, invoices, inbox items, TVA returns: `accountant`, own only.
- R.5: Submit, withdraw, discard drafts: `accountant`, own only (exceptions: C2.10, F8.15).
- R.6: Validate, reject drafts: `finance_manager`, never own.
- R.7: Request a reversal, issue a credit note: `accountant`.
- R.8: Match payments, import and void statements, match and unmatch bank lines: `accountant`.
- R.9: Parties, sub-accounts: `accountant`, `finance_manager`.
- R.10: Rules (TVA rates, templates, TVA settings, bank rules, close checklist items): `finance_manager`.
- R.11: Company profile, journals, bank accounts and their import profiles: `finance_manager`.
- R.12: Open the first fiscal year, close and reopen a month, close a year: `finance_manager`.
- R.13: Tick close checklist items: `accountant`, `finance_manager`.
- R.14: Export books: `accountant`, `finance_manager`, `auditor`.
- R.15: Audit trail, read and export: `auditor` all rows; `sysadmin` only categories `security` and `admin`.
- R.16: Integrity check: `auditor` runs it and reads the last nightly result (`core.v_chain_status`); `sysadmin` sees only ok/broken and the time.
- R.17: Users, sessions: `sysadmin`.
- R.18: Technical logs, job status: `sysadmin`.
- R.19: Database role `sync_owner`: no login; runs migrations; owns core and ops objects.
- R.20: Database role `sync_engine`: no login; owns core write functions; INSERT and SELECT on ledger tables, `core.audit_log`, `core.export_log`, `core.document`; UPDATE on drafts, periods, fiscal years, users, sessions; INSERT and UPDATE on counters; SELECT on `ops.tech_log` for `core.v_security_log`; DELETE on ended sessions and old technical logs for `ops.purge()`.
- R.21: Database roles `sync_inbox`, `sync_inv`, `sync_bank`, `sync_tva`, `sync_rep`, `sync_close`, `sync_home`, `sync_cmd`: no login; each owns its plugin schema; studs only (C16).
- R.22: Database role `authenticator`: login; used by PostgREST; can switch to `anon`, `accountant`, `finance_manager`, `auditor`, `sysadmin`.
- R.23: Database role `anon`: no login; may call only `core.login`, `core.refresh`, `core.logout`.
- R.24: Database role `sync_ops`: login; used by the jobs service; INSERT on `ops` tables, EXECUTE `ops.purge()` and `core.verify_integrity()` (P6).
- R.25: Database role `sync_backup`: login; used by the jobs service; `pg_read_all_data`, `BYPASSRLS`, `CREATEDB`; no write grant (P5).
- R.26: Every write function is `SECURITY DEFINER`, owned by `sync_engine` (core) or the plugin's owner role, with `SET search_path = <schema>, pg_temp`, and starts with `core.me()`.
- R.27: `core.me()` returns the user id and role from the token, checked against the database.
- R.28: The first migration runs `ALTER DEFAULT PRIVILEGES FOR ROLE <r> REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC` for `sync_owner`, `sync_engine` and every plugin owner role.
- R.29: After each schema's migration: `REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA <s> FROM PUBLIC`.
- R.30: Each function is granted EXECUTE to exactly the roles its rule names as callers. A helper that reads no table may be granted to the callers of the function that runs it with their privileges.
- R.31: A plugin-only function is granted to the named plugin roles only, never to a user role.
- R.32: Row security on ledger, accounts, parties, journals, fiscal years, periods, rules, company: read by books readers; `sysadmin` none.
- R.33: Row security on `core.draft_entry` and `core.draft_line`: `accountant` reads all and writes own drafts in `draft` or `rejected`; `finance_manager` and `auditor` read all; `sysadmin` none.
- R.34: Row security on `core.document`: books readers read; `accountant` uploads; `sysadmin` none.
- R.35: Row security on plugin tables of books: `auditor` reads; `accountant` and `finance_manager` per their plugin's rules; `sysadmin` none.
- R.36: Row security on `core.audit_log`: `auditor` reads all; `sysadmin` reads categories `security` and `admin`; others none.
- R.37: Row security on `core.export_log`: `auditor` reads all; other roles read their own rows.
- R.38: `core.app_user` is read through `core.user_directory (id, full_name, role, active)` by every user role; `sysadmin` also through its functions.
- R.39: `core.session` is read only by `sysadmin`, through `core.session_list`.
- R.40: `core.party` and sub-accounts of `core.account`: INSERT and UPDATE by `accountant` and `finance_manager`.
- R.41: `ops` views: read by `sysadmin` only.
- R.42: Each row-security grant is one named policy per role and command, written in that table's migration; a plugin's read of a core table is written in the plugin's migration (C16.2).
- R.43: Views that must respect row security are created `with (security_invoker = true)`.
- R.44: Only `sync_engine` (and `sync_backup`, whose dump P5.3 must read every table) reads `password_hash`, `refresh_hash`, `prev_refresh_hash` and every other `*_hash` column of `core.app_user` and `core.session`.

## Error codes

Code · HTTP · message.

- SYNC-PERM-01 · 403 · Not allowed for your role
- SYNC-PERM-02 · 403 · You wrote this draft; someone else must validate it

## Tests

- [G5-1] every table of an app schema has row security enabled and forced.
- [G5-2] every `SECURITY DEFINER` function of an app schema has `search_path` = its schema, then `pg_temp`, and no superuser owns it.
- [G5-3] every `SECURITY DEFINER` function that a role other than its owner can execute (`PUBLIC` and the engine included) calls `core.me()`, comments left out (itself, through `core.me_as` or through its schema's `check_reader`), except the ones G5.4 exempts; one the engine alone executes, with `core.me()` only in a comment, is found.
- [G7-1] every append-only table of G7.4 that exists has both triggers of G7.6, and no runtime role holds UPDATE, DELETE or TRUNCATE on it.
