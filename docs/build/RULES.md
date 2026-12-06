# Sync — Rules

One rule per line. Rule id = `<section>.<n>`. Test ids (`[C8-3]`) live in TESTS.md and are numbered on their own.

## G0 Contract

- G0.1: Build only what this file lists.
- G0.2: Table and column definitions: docs/DATA-MODEL.md §3, §8, §9, until the SQL migrations replace them. Where DATA-MODEL.md and this file differ, this file wins.
- G0.3: The mockup is a visual reference only. Where it differs from this file (account numbers, who may reverse, validate or reopen, draft numbers, labels), this file wins.
- G0.4: A `GUARD` tag marks a rule that must stay exactly as written, even if a simpler form looks equivalent.

## N Names

- N.1: Database roles of users: `accountant`, `finance_manager`, `auditor`, `sysadmin`, and `system` (a non-login user).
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
- G3.6: While a demo date is set, every screen shows the badge "Demo date dd/mm/yyyy" with that date.
- G4.1: UI text is English.
- G4.2: CGNC account labels and statement rubrics are in official French.
- G5.1: Every rule is enforced in PostgreSQL; UI checks are comfort only.
- G5.2: A call to the API made by hand gets the same refusals as the UI.
- G5.3: Every app table has `ENABLE ROW LEVEL SECURITY` and `FORCE ROW LEVEL SECURITY`. GUARD: `SECURITY DEFINER` functions run as the table owner, which bypasses policies that are not forced.
- G5.4: Every `SECURITY DEFINER` function checks its caller itself with `core.me()`.
- G5.5: A catalog test checks every table in an app schema has row security enabled and forced.
- G6.1: Every refusal has a code (`SYNC-ECR-01`) and one plain English sentence saying what to do (codes: section E).
- G6.2: The UI shows the sentence as is and the code in small text.
- G6.3: Refusals are raised with `RAISE EXCEPTION USING ERRCODE = 'PT' || <HTTP status of the code>, MESSAGE = <sentence>, HINT = <code>`.
- G7.1: Accounts, parties, users, journals and templates are never deleted: they are deactivated or retired.
- G7.2: A validated entry is corrected only by a reversal (C9).
- G7.3: A discarded draft is kept, with status `discarded`.
- G7.4: Append-only tables: `core.entry`, `core.entry_line`, `core.entry_seal`, `core.audit_log`, `core.export_log`, `core.document`, `core.tva_rate`, `inbox.item_event`, `inv.invoice_number`, `inv.invoice_snapshot`, `inv.payment`, `inv.allocation`, `bank.statement_line`, `bank.match_group`, `bank.match_member`, `bank.unmatch`, `tva.setting`, `tva.deadline_rule`, `tva.cash_limit`, `tva.return_item`, `tva.lock`, `tva.filing`, `close.tick`.
- G7.5: On every append-only table no runtime role has UPDATE, DELETE or TRUNCATE; only the owning function role has INSERT.
- G7.6: On every append-only table a `BEFORE UPDATE OR DELETE` row trigger and a `BEFORE TRUNCATE` statement trigger raise `SYNC-ECR-00`.
- G7.7: Only `core.draft_line` and `inv.invoice_item` rows are ever deleted, and only while their draft is `draft` or `rejected`.
- G8.1: Accounting records are kept at least 10 years.
- G8.2: No role has a delete path to accounting records.
- G8.3: Never store a national ID (CIN), a birth date or free notes about an individual.
- G8.4: A request to erase personal data is refused while the 10-year retention runs; the message says so.
- G9.1: Fonts: IBM Plex Sans and IBM Plex Mono, self-hosted.
- G9.2: Dark ink on a light paper background.
- G9.3: Orange only for problems (blockers, overdue, broken).
- G9.4: State is never shown by colour alone: always an icon or a word too.
- G9.5: Amounts are right-aligned, with tabular figures.
- G9.6: Contrast meets WCAG AA.
- G10.1: Each test id in TESTS.md is exactly one test whose name starts with that id.
- G10.2: CI fails if a test id has no test, or a test names an unknown id.
- G10.3: A rule with no test id of its own is covered by a test of its section.

## R Roles and access

- R.1: Each user has exactly one role.
- R.2: A role is refused by the database for every capability not listed for it in R.3–R.18.
- R.3: Read books: `accountant`, `finance_manager`, `auditor`.
- R.4: Write drafts, invoices, inbox items, TVA returns: `accountant`, own only.
- R.5: Submit, withdraw, discard drafts: `accountant`, own only (exception: C2.10).
- R.6: Validate, reject drafts: `finance_manager`, never own.
- R.7: Request a reversal, issue a credit note: `accountant`.
- R.8: Match payments, import statements, match bank: `accountant`.
- R.9: Parties, sub-accounts: `accountant`, `finance_manager`.
- R.10: Rules (TVA rates, templates, TVA settings, bank rules, close checklist items): `finance_manager`.
- R.11: Company profile, journals, bank accounts: `finance_manager`.
- R.12: Open the first fiscal year, close and reopen a month, close a year: `finance_manager`.
- R.13: Tick close checklist items: `accountant`, `finance_manager`.
- R.14: Export books: `accountant`, `finance_manager`, `auditor`.
- R.15: Audit trail, read and export: `auditor` all rows; `sysadmin` only categories `security` and `admin`.
- R.16: Integrity check: `auditor` runs it; `sysadmin` sees only ok/broken and the time.
- R.17: Users, sessions: `sysadmin`.
- R.18: Technical logs, job status: `sysadmin`.
- R.19: Database role `sync_owner`: no login; runs migrations; owns core and ops objects.
- R.20: Database role `sync_engine`: no login; owns core write functions; INSERT and SELECT on ledger tables, `core.audit_log`, `core.export_log`, `core.document`; UPDATE on drafts, periods, fiscal years, counters, users, sessions.
- R.21: Database roles `sync_inbox`, `sync_inv`, `sync_bank`, `sync_tva`, `sync_rep`, `sync_close`, `sync_home`, `sync_cmd`: no login; each owns its plugin schema; studs only (C16).
- R.22: Database role `authenticator`: login; used by PostgREST; can switch to `anon`, `accountant`, `finance_manager`, `auditor`, `sysadmin`.
- R.23: Database role `anon`: no login; may call only `core.login`, `core.refresh`, `core.logout`.
- R.24: Database role `sync_ops`: login; used by the jobs service; INSERT on `ops` tables, EXECUTE `ops.purge()` and `core.verify_integrity()` (P6).
- R.25: Database role `sync_backup`: login; used by the jobs service; `pg_read_all_data`, `BYPASSRLS`, `CREATEDB`; no write grant (P5).
- R.26: Every write function is `SECURITY DEFINER`, owned by `sync_engine` (core) or the plugin's owner role, with `SET search_path = <schema>, pg_temp`, and starts with `core.me()`.
- R.27: `core.me()` returns the user id and role from the token, checked against the database.
- R.28: The first migration runs `ALTER DEFAULT PRIVILEGES FOR ROLE <r> REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC` for `sync_owner`, `sync_engine` and every plugin owner role.
- R.29: After each schema's migration: `REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA <s> FROM PUBLIC`.
- R.30: Each function is granted EXECUTE to exactly the roles in its caller list in this file.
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
- R.42: Each row-security grant is one named policy per role and command, written in that table's migration.
- R.43: Views that must respect row security are created `with (security_invoker = true)`.
- R.44: Only `sync_engine` reads `password_hash`, `refresh_hash`, `prev_refresh_hash` and every other `*_hash` column of `core.app_user` and `core.session`.

## C1 Sign-in and sessions

- C1.1: Passwords are stored as `crypt(password, gen_salt('bf', 12))` (pgcrypto bcrypt, cost 12).
- C1.2: A password is 12 to 72 bytes of UTF-8; over 72 is refused, never truncated (`SYNC-AUTH-06`).
- C1.3: A password must differ from the email (`SYNC-AUTH-06`).
- C1.4: Unknown email and wrong password return the same code and message: `SYNC-AUTH-01`.
- C1.5: Failure counters live in `core.login_guard`: one row per (lower(email), IP) and one per email with IP `0.0.0.0`; each failure counts in both.
- C1.6: Lock when the (email, IP) row reaches 5 failures within 15 minutes, or the email row reaches 20 failures within 15 minutes.
- C1.7: A lock locks the email for 15 minutes from the last counted failure; refusal `SYNC-AUTH-02`, whose message gives the end time.
- C1.8: Attempts during a lock are refused and change no counter.
- C1.9: Locks are decided from `core.login_guard` only, never by counting `core.audit_log` rows.
- C1.10: Only `core.login` writes `core.login_guard`.
- C1.11: A successful sign-in deletes that email's `core.login_guard` rows.
- C1.12: `core.login` never raises on failure: it writes the audit row, sets `response.status` to 401 and returns null normally. GUARD: a raised error rolls back the function's own audit row.
- C1.13: On success, if the request's `__Host-sync_rt` cookie matches an active session, that session is revoked with reason `superseded` before the new session is created; a cookie that matches nothing is ignored.
- C1.14: On success `core.login` creates a `core.session` row, returns the access token in the body and sets the refresh cookie.
- C1.15: Access token: HS256 JWT, claims `role`, `sub` (user id), `sid` (session id), `exp`; valid 10 minutes.
- C1.16: The access token is signed in SQL by `core.jwt_sign(claims)` with pgcrypto `hmac`.
- C1.17: Refresh token: 32 random bytes in cookie `__Host-sync_rt`, `HttpOnly; Secure; SameSite=Strict; Path=/`; only its SHA-256 is stored, in `core.session.refresh_hash`.
- C1.18: The cookie is set with `set_config('response.headers', '[{"Set-Cookie": "__Host-sync_rt=…; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=…"}]', true)` and read with `current_setting('request.cookies', true)::json ->> '__Host-sync_rt'`.
- C1.19: The JWT secret is the single row of `core.jwt_key (id = 1, secret)`, readable only by `sync_engine`, row security forced, written by `migrate` from the Docker secret file; PostgREST reads the same file. GUARD: never a database setting, because any role can read a setting with `current_setting()` and sign itself a token.
- C1.20: Active session = `revoked_at is null and expires_at > now() and last_refresh_at > now() - interval '30 minutes'`.
- C1.21: `core.session.expires_at` = `created_at` + 10 hours.
- C1.22: `core.refresh` requires request header `Sync-Client: web` (read from `request.headers`); without it → refused (`SYNC-AUTH-04`).
- C1.23: `core.refresh` reads the cookie and succeeds only while the session is active.
- C1.24: `core.refresh` loads the session row `FOR UPDATE`.
- C1.25: On success `core.refresh` rotates the refresh token: the old hash moves to `prev_refresh_hash`, `rotated_at` = now, new hash in `refresh_hash`, new cookie set, `last_refresh_at` = now, new access token returned.
- C1.26: Grace: a token equal to `prev_refresh_hash` within 10 seconds of `rotated_at` gets a new access token for the same session, with no rotation and no cookie.
- C1.27: A token equal to `prev_refresh_hash` after the grace revokes the whole session (`refresh_reuse`) and returns 401 (`SYNC-AUTH-04`).
- C1.28: Any other refresh refusal (expired, idle, unknown) returns 401 (`SYNC-AUTH-04`).
- C1.29: `core.check_request()` runs before every request (PostgREST pre-request).
- C1.30: `core.check_request` step 1: no token → allow only `login`, `refresh`, `logout` (path from `request.path`).
- C1.31: `core.check_request` step 2: read `request.jwt.claims`; load the session by `sid`; require session active, user active, user role = claim role; else `SYNC-AUTH-03`.
- C1.32: `core.check_request` step 3: session `must_change_password` → allow only `change_password` and `logout`; else `SYNC-AUTH-05`.
- C1.33: `core.check_request` step 4: set `application_name` to `u:<user id>` for the transaction.
- C1.34: Revocation reason `logout`: `core.logout` revokes the current session.
- C1.35: Revocation reason `password_change`: a password change revokes the user's other sessions.
- C1.36: Revocation reason `password_reset`: a reset by the sysadmin revokes all the user's sessions.
- C1.37: Revocation reason `role_change`: a role change revokes all the user's sessions.
- C1.38: Revocation reason `deactivated`: a deactivation revokes all the user's sessions.
- C1.39: Revocation reason `admin`: the sysadmin revokes one session.
- C1.40: Revocation reasons `refresh_reuse` (C1.27) and `superseded` (C1.13).
- C1.41: A new user, or a user whose password the sysadmin reset, has `must_change_password = true`; the session copies the flag.
- C1.42: `core.change_password(old, new)` requires the old password; the new one must differ from the old one.
- C1.43: Audited in category `security`: sign-in success, sign-in failure, lock, logout, password change, session revoked, refresh reuse.
- C1.44: Routine refreshes are not audited; `core.session.last_refresh_at` records them.
- C1.45: `core.login(email, password)`: caller `anon`; returns `{access_token, expires_in, user}` or 401.
- C1.46: `core.refresh()`: caller `anon` (cookie); returns `{access_token, expires_in}` or 401.
- C1.47: `core.logout()`: caller `anon` (cookie) or any signed-in user; returns nothing.
- C1.48: `core.change_password(old, new)`: caller any signed-in user; returns nothing.
- C1.49: `core.whoami()`: caller any signed-in user; returns user, role, today, demo flag.

## C2 Users and roles

- C2.1: No user is ever deleted.
- C2.2: The sysadmin creates users with a temporary password, sets one role, deactivates and reactivates, resets passwords, lists and revokes sessions, reads the security log.
- C2.3: A role change and a deactivation need a reason (audited) and revoke all the user's sessions.
- C2.4: The sysadmin cannot change their own role or deactivate themselves (`SYNC-USR-01`).
- C2.5: At least one active sysadmin always exists (`SYNC-USR-02`).
- C2.6: The `system` user cannot sign in (`password_hash = '!'`), cannot be edited (`SYNC-USR-03`), and writes only AN drafts (F8).
- C2.7: Two accounts held by one person are allowed; each user change is audited.
- C2.8: Security log = audit rows in categories `security` and `admin` plus permission denials from `ops.tech_log`, exposed as `core.v_security_log` with a suspicious flag.
- C2.9: Suspicious = 3 or more sign-in failures within 15 minutes for one email or one IP; any refresh reuse; any permission denial.
- C2.10: The drafts of a deactivated maker stay; another accountant may discard them (audited); while the maker is active, nobody else may.
- C2.11: `core.user_create(email, full_name, role, temp_password)`: caller `sysadmin`; returns uuid.
- C2.12: `core.user_set_role(id, role, reason)`: caller `sysadmin`.
- C2.13: `core.user_set_active(id, active, reason)`: caller `sysadmin`.
- C2.14: `core.user_reset_password(id, temp_password)`: caller `sysadmin`.
- C2.15: `core.session_list(user_id)` and `core.session_revoke(id)`: caller `sysadmin`.
- C2.16: `core.app_user.email` is unique on `lower(email)`.

## C3 Chart of accounts

- C3.1: The CGNC chart is seeded (P3.5).
- C3.2: `accountant` and `finance_manager` add sub-accounts, edit labels (audited) and deactivate accounts.
- C3.3: An account number matches `^[1-8][0-9]{3,7}$` and is unique (`SYNC-REF-01`, `SYNC-REF-02`).
- C3.4: An account number never changes.
- C3.5: `parent` is set by trigger: the longest existing account number that is a prefix of the new one.
- C3.6: A number longer than 4 digits needs an existing parent.
- C3.7: A sub-account inherits `needs_party` from its parent.
- C3.8: `core.is_postable(number)` = active and has no sub-account.
- C3.9: Only postable accounts take lines (`SYNC-ECR-03`).
- C3.10: Every line on a collective account names a party (`SYNC-ECR-04`).
- C3.11: Reports roll accounts up by number prefix.
- C3.12: Deactivation is refused while the account has a non-zero balance in the open fiscal year, or is used by an active template line, a journal default or an active bank account (`SYNC-REF-04`).

## C4 Parties

- C4.1: Party fields: kind (`customer`, `supplier`, `both`), name, professional yes/no, ICE, IF, RC, address, city, contact name, email, phone, payment terms in days, sector decree ref, active.
- C4.2: `core.ice_ok(ice)` = null, or 15 digits with `ice::numeric % 97 = 0`; used by `core.company` and `core.party`.
- C4.3: ICE with a wrong key → `SYNC-REF-09`.
- C4.4: A professional party needs an ICE (`SYNC-REF-03`).
- C4.5: ICE is unique among active parties; a duplicate is refused with a message naming the existing party.
- C4.6: A party without ICE is non-professional; its purchases give no TVA deduction (C6.39, F6.24); the UI shows a badge.
- C4.7: Payment terms default 60 days; 0–120 allowed; 121–180 only with `sector_decree_ref` set (`SYNC-REF-06`).
- C4.8: Deactivation is refused while `core.party_balance(party_id, core.today())` is non-zero on any collective account (`SYNC-REF-05`).
- C4.9: Every party edit is audited with before and after values.
- C4.10: For individuals, store only the fields invoicing needs.

## C5 Company, journals, fiscal years, periods

- C5.1: `core.company` has exactly one row (`id = 1`).
- C5.2: Company fields: name, legal form, address, city, ICE, IF, RC, TP, CNSS, capital, phone, email, `mode` (`live` or `demo`), `demo_today`.
- C5.3: `finance_manager` edits the company through `core.company_update(fields jsonb)` (audited), except `mode` and `demo_today`.
- C5.4: Only `sync_owner` writes `mode` and `demo_today` (column grants).
- C5.5: `demo_today` is set only when `mode = 'demo'` (`SYNC-REF-08`).
- C5.6: `core.company_ready_for_sales()` returns the missing company fields among ICE, IF, RC, address.
- C5.7: Seeded journals: `ACH` Purchases, `VTE` Sales, `BQ` Bank, `CAI` Cash, `OD` General, `AN` Opening (`system_only`).
- C5.8: Journal kinds: `purchases`, `sales`, `bank`, `cash`, `general`, `opening`.
- C5.9: `finance_manager` creates journals (code matches `^[A-Z]{2,4}$`, never changes) and edits labels.
- C5.10: A journal of kind `bank` or `cash` has a default account; other kinds have none.
- C5.11: An entry in a bank or cash journal has at least one line on that journal's account or one of its sub-accounts (`SYNC-ECR-13`).
- C5.12: Only the `system` user writes drafts in journal `AN`.
- C5.13: `finance_manager` opens only the first fiscal year, with `core.fiscal_year_open(label, starts_on, ends_on)`; refused when any fiscal year exists.
- C5.14: Every later fiscal year is created by `close.year_close` (F8).
- C5.15: A fiscal year lasts 1 to 24 months.
- C5.16: Fiscal years never overlap; a new year starts the day after the latest year ends (`SYNC-REF-07`).
- C5.17: At most one fiscal year is `open`.
- C5.18: Periods are calendar months cut at the fiscal year's edges (a year from 15/03 starts with 15/03–31/03 and ends with 01/03–14/03).
- C5.19: Periods of a year never overlap, lie inside the year and tile it with no gap (constraint trigger).
- C5.20: Opening a fiscal year creates all its periods, `open`.
- C5.21: `core.fiscal_year_open`: caller `finance_manager`; returns the year id.
- C5.22: `core.journal_create(code, label, kind, account_no)` and `core.journal_update(code, label, active)`: caller `finance_manager`.
- C5.23: `core.company_update(fields jsonb)`: caller `finance_manager`.

## C6 TVA codes, rates, templates, engine

- C6.1: TVA codes are rows of `core.tva_code`, added by `finance_manager`.
- C6.2: Treatments: `taxable`, `exempt_with_deduction`, `exempt_without_deduction`, `export`, `suspension`, `out_of_scope`.
- C6.3: Only `taxable` codes have a rate above 0.
- C6.4: Seeded codes: `T20`, `T10` (taxable), `T14`, `T7` (taxable, history for old periods), `EXO_D` (exempt with deduction), `EXO` (exempt without deduction), `EXPORT`, `SUSP` (suspension), `HC` (out of scope).
- C6.5: Rates are rows of `core.tva_rate (code, rate, valid_from, label)`, unique per (code, valid_from).
- C6.6: Rate for a date = the code's row with the latest `valid_from` on or before that date.
- C6.7: The document date picks the rate, never the typing date.
- C6.8: No rate for the code and date → `SYNC-RULE-01` naming the code and the date.
- C6.9: A rate row is never edited; a change is a new row.
- C6.10: A new rate's `valid_from` must be after `ends_on` of the latest closed period (`SYNC-RULE-03`); future dates are allowed.
- C6.11: Every rule change writes one audit row in category `rule`.
- C6.12: A template has code, version, label, journal and lines; the caller may use another journal of the same kind.
- C6.13: Template line: side `D` or `C`; account source `fixed` (an account), `journal` (the journal's account) or `param` (chosen by the user under `allowed_prefix`); amount kind `ht`, `tva`, `ttc` or `amount`; `with_party` yes/no.
- C6.14: Publishing creates version n+1 and retires version n; only `core.template.active` ever changes on a template row; one active version per code.
- C6.15: Drafts keep the template version they used and still validate after it is retired.
- C6.16: At publish the template balances by construction: debit kinds match credit kinds under `ttc = ht + tva`, and `amount` appears on both sides (`SYNC-RULE-04`).
- C6.17: At publish every fixed account is postable and every allowed prefix exists.
- C6.18: Seeded templates, notation `{x:p}` = account chosen under prefix p, `{journal}` = the journal's account:
- C6.19: `PUR_EXP` ACH: D {expense:6} ht · D 34552 tva · C 4411 ttc party.
- C6.20: `PUR_ASSET` ACH: D {asset:2} ht · D 34551 tva · C 4481 ttc party.
- C6.21: `PUR_CASH` CAI: D {expense:6} ht · D 34552 tva · C {journal} ttc.
- C6.22: `PUR_CREDIT` ACH: D 4411 ttc party · C {expense:6} ht · C 34552 tva.
- C6.23: `SALE` VTE: D 3421 ttc party · C {revenue:71} ht · C 4455 tva.
- C6.24: `SALE_CREDIT` VTE: D {revenue:71} ht · D 4455 tva · C 3421 ttc party.
- C6.25: `CUST_PAY` BQ: D {journal} amount · C 3421 amount party. `CUST_PAY_CASH` CAI: same lines.
- C6.26: `SUPP_PAY` BQ: D 4411 amount party · C {journal} amount. `SUPP_PAY_CASH` CAI: same lines.
- C6.27: `BANK_FEE` BQ: D 6147 ht · D 34552 tva · C {journal} ttc.
- C6.28: `TVA_PAY` BQ: D 4456 amount · C {journal} amount.
- C6.29: `TVA_NONDED` OD: D {expense:6} amount · C 34552 amount.
- C6.30: `CUST_ADVANCE` BQ: D {journal} amount · C 4421 amount party, the 4421 line carrying the TVA code.
- C6.31: `ADVANCE_APPLY` OD: D 4421 amount party · C 3421 amount party.
- C6.32: Engine = `core.engine_lines(template, version, params) returns setof draft line`.
- C6.33: Engine input: template, date, party, label, piece ref, document, and either `items` (HT, TVA code, chosen accounts) or one `amount`.
- C6.34: Engine step 1: load the template version; every chosen account is postable and under its prefix (`SYNC-RULE-02`).
- C6.35: Engine step 2: per item, HT ≥ 0,01; rate for (code, date) or `SYNC-RULE-01`.
- C6.36: Engine step 3: `ht` lines: one line per (resolved account, TVA code), HT summed over items, carrying the code.
- C6.37: Engine step 4: `tva` lines: one per code with rate > 0: `round(sum_ht × rate, 2)` once per code, carrying the code.
- C6.38: Purchases may replace a code's computed tax with the supplier's printed amount if within ±0,01 × number of items of that code; else `SYNC-RULE-05`.
- C6.39: Engine step 5, not deductible (supplier without ICE, or `params.deductible = false`, or an item account starting with a prefix in `tva.nondeductible_prefix`; purchase templates only): the code's tax goes into its base lines and no `tva` line is made for it.
- C6.40: Split of non-deductible tax over several base lines: `round(tax × line_ht / code_ht, 2)`; the remaining cent goes to the largest line, the first by line order on a tie.
- C6.41: Engine step 6: `ttc` = Σ `ht` lines + Σ `tva` lines, never rounded on its own; `amount` = `params.amount`.
- C6.42: Engine step 7: drop zero lines (a 0 % code makes no tax line; its base line stays); number lines in template order.
- C6.43: The engine never writes to the ledger.
- C6.44: `core.template_preview` writes nothing.
- C6.45: `core.tva_rate_add(code, rate, valid_from, label)`: caller `finance_manager`; returns id.
- C6.46: `core.template_publish(code, label, journal, lines jsonb)` returns the version; `core.template_retire(code)`: caller `finance_manager`.
- C6.47: `core.template_preview(code, params jsonb)`: caller `accountant`; returns lines.

## C7 Drafts

- C7.1: Transitions: `draft` →submit→ `submitted`; `submitted` →withdraw→ `draft`; `submitted` →validate→ `posted`; `submitted` →reject (reason)→ `rejected`; `rejected` →edit and submit→ `submitted`; `draft` or `rejected` →discard→ `discarded`. No other transition.
- C7.2: Draft sources: by hand, from a template, from a plugin (invoice, bank line, TVA return), as a reversal (C9).
- C7.3: Only the maker edits a draft, only in `draft` or `rejected`.
- C7.4: `accountant` writes directly only `core.draft_entry` columns `journal_code`, `entry_date`, `label`, `piece_ref`, `document_id`, and `core.draft_line` rows, of own drafts in `draft` or `rejected`.
- C7.5: `status`, `version`, `meta`, `posted_entry_id`, `reject_*`, `discarded_*` are written by functions only.
- C7.6: A trigger adds 1 to `version` on every edit of the draft or its lines.
- C7.7: A draft has at most 500 lines (`SYNC-ECR-14`).
- C7.8: Draft lines: one of debit or credit is above 0, the other is 0.
- C7.9: An unbalanced draft can be saved, not submitted (`SYNC-ECR-01`); the UI shows the difference.
- C7.10: Submit runs checks C8.9–C8.13 and every plugin draft check in mode `submit`, and lists all problems.
- C7.11: At submit, blockers refuse and warnings are returned and kept.
- C7.12: Piece ref is required to submit (`SYNC-ECR-05`).
- C7.13: A draft may carry one document (C17).
- C7.14: Same party and same piece ref already posted or in another live draft → warning "possible duplicate".
- C7.15: Drafts never count in official reports.
- C7.16: `core.draft_problems(id)` returns core problems plus every plugin draft check (mode `submit`) for one draft; called when a draft opens, never per row of a list.
- C7.17: `core.draft_from_template(code, params jsonb)`: caller `accountant`; returns uuid.
- C7.18: `core.draft_regenerate(id, version, params jsonb)`: caller `accountant` (maker); returns the new version.
- C7.19: `core.draft_submit(id)`: caller `accountant` (maker); returns warnings.
- C7.20: `core.draft_withdraw(id)`: caller `accountant` (maker).
- C7.21: `core.draft_discard(id, reason)`: caller `accountant` (maker; any accountant when the maker is inactive).
- C7.22: `core.draft_create_lines(journal, date, label, piece_ref, document_id, lines jsonb, meta jsonb)`: plugin only; returns uuid.
- C7.23: `core.draft_set_meta(draft_id, value jsonb)`: plugin only; writes only the caller plugin's meta key.

## C8 Validation and posting

- C8.1: `finance_manager` validates, or rejects with a reason of at least 10 characters.
- C8.2: The validation request carries the draft version the manager saw.
- C8.3: Validation copies the draft into the ledger in one transaction.
- C8.4: Validation checks, in this order, refusing on the first failure. GUARD: stop at the first failed check; validation records one refusal code.
- C8.5: Check 1: caller is `finance_manager` (`SYNC-PERM-01`).
- C8.6: Check 2: draft is `submitted` (`SYNC-ECR-10`).
- C8.7: Check 3: version matches (`SYNC-ECR-09`).
- C8.8: Check 4: caller ≠ maker, compared by user id (`SYNC-PERM-02`).
- C8.9: Check 5: at least 2 lines (`SYNC-ECR-02`); total debit = total credit (`SYNC-ECR-01`).
- C8.10: Check 6: every account postable and active (`SYNC-ECR-03`); party on collective accounts (`SYNC-ECR-04`); bank and cash journals touch their account (`SYNC-ECR-13`).
- C8.11: Check 7: piece ref present (`SYNC-ECR-05`).
- C8.12: Check 8: date ≤ today (`SYNC-ECR-08`), inside an open period (`SYNC-ECR-06`, naming the first open period) of the open fiscal year (`SYNC-ECR-07`).
- C8.13: Check 9, reversals: target not already reversed (`SYNC-ECR-11`), not a reversal and not an opening entry (`SYNC-ECR-12`).
- C8.14: Check 10: every plugin draft check in mode `approve`, stopping on the first `block` (`SYNC-ECR-15`); then plugin walls at insert (C16).
- C8.15: `core.draft_approve` step 1: lock the draft row `FOR UPDATE` and its period row `FOR SHARE`.
- C8.16: Step 2: run checks C8.5–C8.14.
- C8.17: Step 3: `UPDATE core.journal_counter SET last_number = last_number + 1 … RETURNING last_number` for (fiscal year, journal).
- C8.18: Step 4: insert `core.entry` with `validated_at = clock_timestamp()`, then its lines copied from the draft in line order.
- C8.19: Step 5: `SET CONSTRAINTS ALL IMMEDIATE`, so `a_balance`, plugin reactions `m_*` and `z_seal` run before the function returns.
- C8.20: Step 6: set `sync.audited`, set the draft to `posted` with `posted_entry_id`.
- C8.21: Step 7: `core.audit('ledger', 'entry_validate', …)` with the entry and its lines as `after`.
- C8.22: Entry numbers run per journal and fiscal year, from 1, with no gap, given at validation; shown as `ref` = `ACH-0004` (`journal_code || '-' || lpad(number, 4, '0')`).
- C8.23: Numbering uses a counter row in `core.journal_counter`. GUARD: counter row, not a sequence; a sequence keeps numbers of rolled-back transactions.
- C8.24: `core.entry.created_by` (maker) ≠ `core.entry.validated_by` (checker) by check constraint.
- C8.25: The UI "Validate selected" calls `core.draft_approve` once per draft; own, stale and blocked drafts are skipped and reported.
- C8.26: `core.draft_approve(id, version)`: caller `finance_manager`; returns the entry id.
- C8.27: `core.draft_reject(id, version, reason)`: caller `finance_manager`.
- C8.28: Ledger trigger `BEFORE INSERT ON core.entry`: date ≤ today, period open, fiscal year open (`SYNC-ECR-08`, `SYNC-ECR-06`, `SYNC-ECR-07`).
- C8.29: Ledger trigger `BEFORE INSERT ON core.entry_line`: account postable; party present when `needs_party`.
- C8.30: Deferred constraint trigger `a_balance` (`AFTER INSERT ON core.entry DEFERRABLE INITIALLY DEFERRED`): ≥ 2 lines, debit = credit, bank or cash journal touches its account.

## C9 Reversal

- C9.1: `accountant` requests the reversal of a validated entry with `core.entry_reverse(entry_id)`; Sync creates a reversal draft that goes through C7 and C8.
- C9.2: The reversal draft: same journal, same lines with debit and credit swapped, same TVA codes, label "Reversal of <ref>", `reverses_entry_id` = the original.
- C9.3: The reversal draft is dated today.
- C9.4: `core.entry_reverse` runs every plugin draft check in mode `reverse`; if one returns `block`, no draft is created.
- C9.5: The original entry never changes.
- C9.6: "Reversed" is never stored: an entry is reversed when a `core.entry` row has `reverses_entry_id` = its id.
- C9.7: `core.entry.reverses_entry_id` is unique: at most one reversal per entry.
- C9.8: Refused: target already reversed or with a reversal in a live draft (`SYNC-ECR-11`).
- C9.9: Refused: target is a reversal or an opening entry (`SYNC-ECR-12`).
- C9.10: Refused: a line of the target is in an active invoice match or bank match group (`SYNC-INV-10`, naming the match).
- C9.11: Refused: target is a `sale` or `sale_credit` invoice entry (`SYNC-INV-04`).
- C9.12: `core.entry_reverse(entry_id)`: caller `accountant`; returns the reversal draft uuid.

## C10 Period lock and reopen

- C10.1: `finance_manager` closes a month with `core.period_close(period_id)`.
- C10.2: Close is refused unless the period has ended: `ends_on < core.today()` (`SYNC-PER-06`). GUARD: today then always falls in an open period, so a reversal dated today can always post.
- C10.3: Close is refused while a live draft is dated in the period (`SYNC-PER-01`, listing the drafts).
- C10.4: Close is refused while an earlier period of the year is open (`SYNC-PER-02`).
- C10.5: Close is refused while any close check reports a blocker (`SYNC-PER-05`, listing the blockers).
- C10.6: A closed period takes no new entry, whatever the caller (`SYNC-ECR-06`).
- C10.7: Reopen with `core.period_reopen(period_id, reason)`: reason required (`SYNC-PER-04`), only the most recently closed period (`SYNC-PER-03`), never inside a closed fiscal year; audited.
- C10.8: A reopened period keeps its TVA lock; TVA corrections go into a later return as `late` items.
- C10.9: Close and validation on the same period take row locks; whichever starts first wins.
- C10.10: `core.period_close(period_id)` and `core.period_reopen(period_id, reason)`: caller `finance_manager`.

## C11 Audit trail

- C11.1: One `core.audit_log` row per sensitive action: time, user, role, session, IP, action, object, before, after, reason.
- C11.2: Audited actions: sign-in events (C1.43); user and session changes; account, party, journal, company, rate, template, TVA setting, bank rule, checklist changes; draft create, edit, submit, withdraw, reject, discard; validate; reversal request; fiscal year open and close; period close and reopen; plugin actions (matching, statement import and void, TVA preparation, inbox dismiss); exports; refusals.
- C11.3: Only `core.audit(category, action, object_type, object_id, before, after, reason)` inserts audit rows.
- C11.4: The generic trigger `core.audit_row()` on referential, rule, user, fiscal year, period and draft tables calls `core.audit` with `to_jsonb(OLD)` and `to_jsonb(NEW)` minus every `*_hash` column.
- C11.5: One action writes one row: a function that writes its own audit row sets `sync.audited = on` for the transaction before touching the draft, and `core.audit_row()` skips while it is set.
- C11.6: Password and token hashes never appear in `before` or `after`.
- C11.7: `user_id` is null only for a failed sign-in on an unknown email; `user_email` then holds the email typed.
- C11.8: `ip` = the first `X-Forwarded-For` address, set by Caddy (P1.6).
- C11.9: `reason` holds the user's reason, or the error code and message for a refusal.
- C11.10: `core.audit_log` is append-only and chained (C12).
- C11.11: Read access: R.15, R.36. The auditor filters by user, date, category, action, object.
- C11.12: Sensitive functions: validate, reject, reverse, period close, period reopen, year close, rule changes, user and session admin, exports, TVA preparation.
- C11.13: A sensitive function refused by a business rule writes one `refusal` row (function, object, code and message), undoes its own work, returns the error body `{code, message, hint}` with the code's HTTP status, and returns normally so the row commits.
- C11.14: Refusal shape: `begin <checks and work> exception when others then` if `sqlstate` is a Sync code (`PT4xx`): `core.audit('refusal', …)`, `set_config('response.status', <status>, true)`, return the error body; else `raise`.
- C11.15: Errors that are not Sync codes re-raise, roll back and stay HTTP 500.
- C11.16: Calls by roles without the EXECUTE grant are stopped by PostgreSQL; they appear in the technical logs (P6) and the security log (C2.8).
- C11.17: Field errors while editing a draft are not refusals and are not recorded.
- C11.18: Every refusal row stays; flooding is capped by the edge rate limits (P1.11).

## C12 Integrity check (hash chains)

- C12.1: Two chains: one `core.entry_seal` row per ledger entry; one link per `core.audit_log` row.
- C12.2: Link hash = `sha256(coalesce(prev_hash, ''::bytea) || <canonical content>)`. GUARD: keep the coalesce; `NULL || x` is NULL in SQL.
- C12.3: `prev_hash` is null only for the first seal and the first audit row.
- C12.4: The seal is written by deferred constraint trigger `z_seal` on `AFTER INSERT ON core.entry`, after all the entry's lines exist and after `a_balance`; it runs last by name order.
- C12.5: `z_seal` takes the seal lock, reads the last seal and inserts `core.entry_seal` with its hash per C12.2 over `core.entry_canonical(entry_id)`.
- C12.6: `core.entry_canonical(entry_id) returns bytea`: one text built with `format()` from ref, fiscal year label, date, label, piece ref, document SHA-256, reversed entry ref, draft id, template, `meta::text`, maker, checker, `validated_at` as UTC epoch microseconds, then the lines ordered by `line_no` (account, party, label, tax code, debit and credit as `to_char(…, 'FM999999999990.00')`).
- C12.7: `core.entry_canonical` and `core.audit_canonical` are the only canonical builders; the writer and `core.verify_integrity` both use them; their output never depends on session settings.
- C12.8: `core.audit` takes the audit lock first, so audit ids follow chain order, then writes the hash per C12.2 over `core.audit_canonical(row)`.
- C12.9: Chain writes are serialised by transaction-level advisory locks (`pg_advisory_xact_lock`).
- C12.10: Lock order: seal, then audit; no function takes the seal lock while holding the audit lock; a lint test greps the functions for the order. GUARD: validation seals then audits; one fixed order means no deadlock.
- C12.11: Gaps are found by broken `prev_hash` links, never by id order (a rolled-back validation skips an id).
- C12.12: Chain head = last seal id and its hash; `core.chain_head()` returns `(seal_id, hash)`.
- C12.13: The chain head is printed on every export stamp (C15) and in every backup manifest (P5).
- C12.14: `core.verify_integrity()` returns `(chain, ok, first_bad_id, head_id, head_hash)` per chain.
- C12.15: The auditor runs the check on demand; the sysadmin sees only ok/broken and the time, through `core.v_chain_status`.
- C12.16: The nightly integrity job stores both chain heads in `ops.job_run.detail`; the next run checks each previous head's id still holds the same hash, and fails if not.
- C12.17: `core.verify_integrity()`: caller `auditor`, `sync_ops`. `core.chain_head()`: caller `auditor` and every export caller.

## C13 Read models

- C13.1: `core.v_ledger_line`: validated lines with entry ref, date, journal, label, party name, tax code, maker, checker, `is_reversed`, `is_reversal`, `entry_id`, `seal_id`.
- C13.2: `core.v_entry`: entries with totals, status (`validated` or `reversed`), `reversed_by_ref`, sealed flag.
- C13.3: `core.v_draft`: drafts with totals, difference, maker name, `problems[]` (core checks only).
- C13.4: `core.v_account_tree`: accounts with parent, `is_postable`, `has_lines`.
- C13.5: `core.v_period_status`: periods with live drafts count and close-check blockers.
- C13.6: Balances by account and by (account, party) for a date range; opening balance from the start of the fiscal year.
- C13.7: Trial balance for a date range: per account opening, debit, credit, closing; totals.
- C13.8: Every report function takes an optional `upto_seal`: only entries whose seal id ≤ it count. GUARD: pin by seal id, not entry id; seal order = commit order, entry ids are not.
- C13.9: Official figures use validated entries only; "Preview with drafts" exists, is always labelled and is never exported.
- C13.10: Trial balance for a fiscal year of 50 000 lines returns in under 1 second on the M1 laptop.
- C13.11: `core.trial_balance(date_from, date_to, with_drafts, upto_seal)`: caller books readers.
- C13.12: `core.account_balance(account_no, date_from, date_to, upto_seal)`: caller books readers.
- C13.13: `core.party_balance(party_id, as_of, upto_seal)`: caller books readers; one row per collective account.
- C13.14: Indexes: `core.entry_line (account_no)`, `(party_id)`, `(entry_id)`; `core.entry (entry_date)`, `(journal_code)`, `(fiscal_year_id, entry_date)`.

## C14 Rebuild and demo data

- C14.1: `make reset`: remove volumes, start services, apply migrations, load the scenario, run the database tests; under 90 seconds.
- C14.2: Demo data goes only through the functions users call, as the demo users' sessions: drafts by the demo accountant, validated by the demo finance manager; invoices, payments, statements, TVA returns and closes included.
- C14.3: No raw insert into ledger, plugin or audit tables by the demo loader.
- C14.4: Scenarios: `june` (default) and `yearend` (demo step 9).
- C14.5: `db/demo/load.sh` connects as `authenticator`, never as an owner.
- C14.6: Per step the loader calls `core.login(email, password)` for the demo user, then in the same transaction as the step sets `request.jwt.claims` from the token's claims, runs `SET LOCAL ROLE` to the token's role and calls `core.check_request()`.
- C14.7: The loader's only extra power is `core.demo_set_today(date)`, owned by `sync_owner`, called through the `migrate`-time connection, refused unless the company is in demo mode.
- C14.8: Fictional names only (no real brands): Marjane → Al Baraka Market; ONEE → Énergie du Souss; Acme, Atlas Trading, Hôtel Medina, Imprimerie Nour kept.
- C14.9: `june`: company "Sync Demo SARL", demo mode, `demo_today = 2025-06-29`, full profile with fictional ICE, IF, RC.
- C14.10: `june` users: Salma (`accountant`), Kenza (`finance_manager`), Omar (`auditor`), Ilyas (`sysadmin`); demo passwords in README; `must_change_password = false` for them only.
- C14.11: `june` TVA settings from 2025-01-01: `encaissements`, `monthly`.
- C14.12: `june`: fiscal year 2025 open; January–May closed with every close check met (statements imported and matched, TVA returns validated and paid, checklist ticked); June open.
- C14.13: `june`: AN entry on 1 January, then January–May activity, so balances on 31 May are: 2340 60 000 · 3111 14 000 · 3421 16 200 (Acme 7 200, Atlas Trading 4 800, Hôtel Medina 4 200) · 5141 31 000 · 5161 2 000 · 1111 −100 000 · 4411 −23 200.
- C14.14: `june`: May tuned to give result ≈ 30 670 and TVA due ≈ 6 930.
- C14.15: `june`: the mockup's validated June entries, invoices, payments and bank lines; inbox documents (fictional PDFs generated for the demo); 3 drafts: Énergie du Souss electricity, Acme sale invoice, Imprimerie Nour without piece ref.
- C14.16: `june`: one locked-out sign-in on Kenza's email (demo step 1).
- C14.17: `june`: everything made by Salma and validated by Kenza through the real functions.
- C14.18: `yearend`: same company; January–November closed; December with its last entries posted, its TVA return validated, no drafts, year checklist ready except one item; `demo_today = 2026-01-05`.

## C15 Export log and stamp

- C15.1: Before any file leaves, the browser calls `core.export_log(kind, params jsonb)`.
- C15.2: `core.export_log` checks the role against `core.export_role (kind, role)` (`SYNC-EXP-01`).
- C15.3: `core.export_log` checks the parameters: period inside a known fiscal year, layout exists, no drafts (`SYNC-EXP-02`).
- C15.4: `core.export_log` writes one `export` audit row and one `core.export_log` row, and returns the stamp.
- C15.5: Stamp: export id, generated at (real time), user name and role, kind, period, `upto_seal` (last seal id now) and its hash, chain head.
- C15.6: The file is built only from data read with the stamp's `upto_seal` (C13.8).
- C15.7: The audit row stays even if no file is saved.
- C15.8: `core.export_log.copy_no`: 1 for the first export of an invoice, 2+ after; 2+ prints "Copy".
- C15.9: Export kinds: `trial_balance`, `general_ledger`, `journal`, `cpc`, `bilan`, `tva_return`, `aged_balance`, `bank_reconciliation`, `invoice`, `ledger_csv`, `inventory_book`, `party_data`, `audit_extract`, `security_log`.
- C15.10: `core.export_role` is seeded and read-only.
- C15.11: `core.export_log(kind, params jsonb)`: caller per `core.export_role`; returns the stamp.

## C16 Plugin contract (studs)

- C16.1: Each plugin owns one schema through its own owner role and reaches core only through studs 1–7.
- C16.2: Stud 1, read: SELECT on core views and on the core tables listed in its migration.
- C16.3: Stud 2, create drafts: EXECUTE `core.draft_from_template`, `core.draft_regenerate`, `core.draft_create_lines`, `core.template_preview`; drafts are made as the calling user (`core.me()`).
- C16.4: Stud 3, attach data: EXECUTE `core.draft_set_meta`, writing only `meta -> <its meta key>`; meta is copied to the entry at validation.
- C16.5: Stud 4, react: a deferred constraint trigger `AFTER INSERT ON core.entry` named `m_<nn>_<plugin>`, reading `NEW.meta`; its function is `SECURITY DEFINER` owned by the plugin; it runs after all lines exist and may use line ids.
- C16.6: Reaction order: `m_10_inv`, `m_20_bank`, `m_30_tva`; `core.plugin.reaction_order` holds the number; a catalog test checks each trigger name against it. GUARD: deferred triggers fire in name order; TVA reads the matches the invoice reaction creates.
- C16.7: Stud 5, refuse: a `BEFORE INSERT` trigger on `core.entry_line` or `core.entry` raising a `SYNC-…` code.
- C16.8: Stud 6, check a draft: a row in `core.draft_check (code, plugin, fn)`; `fn(draft_id uuid, mode text) returns table(severity text, message text)`; mode `submit`, `approve` or `reverse`; severity `block` or `warn`.
- C16.9: Stud 7, block a close: a row in `core.close_check (code, plugin, fn, label)`; `fn(period_id int) returns setof text` (blocker messages).
- C16.10: `core.plugin (code, db_role, meta_key, reaction_order)` registers each plugin.
- C16.11: A plugin never adds columns to core tables, never writes core rows directly, never stores a total computable from `core.entry_line`, never writes another plugin's schema.
- C16.12: Allowed reads and calls between plugins (all others refused): `inbox` → `inv` (calls `inv.invoice_create`); `bank` → `inv` (open invoices for suggestions); `tva` → `inv` (invoices, matches); `close` → `tva`, `bank` (only through `core.close_check`), `rep` (bilan check); `home` → views of `inv`, `tva`, `bank`, `rep`; `cmd` → `inv` (open invoices), core search views.
- C16.13: A plugin's records are append-only like core records (G7.4).
- C16.14: Core migrations alone build a working database.

## C17 Documents

- C17.1: `core.document` holds files: PDF, JPEG or PNG, 1 byte to 5 242 880 bytes (`SYNC-DOC-01`, `SYNC-DOC-02`).
- C17.2: `mime` is set from the first bytes (`%PDF-` → `application/pdf`, `FF D8 FF` → `image/jpeg`, `89 50 4E 47 0D 0A 1A 0A` → `image/png`), never from the name or the client.
- C17.3: `sha256` is unique: the same file twice returns the existing document id.
- C17.4: `core.document_upload()` takes the raw body (`Content-Type: application/octet-stream`) and the file name from header `Sync-Filename` (URL-encoded); caller `accountant`; returns uuid.
- C17.5: `core.document_file(id)` returns the bytes with `Content-Type` from `mime`, `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff`, set through `response.headers`; caller books readers.

## P1 Edge: Caddy

- P1.1: Only Caddy publishes ports: 443, and 80 redirecting to 443.
- P1.2: Postgres, PostgREST and jobs sit on an internal network with no host port.
- P1.3: TLS: Caddy's internal CA on the laptop; a real certificate on a domain; HSTS one year.
- P1.4: Route `/api/*` → PostgREST with the prefix stripped.
- P1.5: Every other route → the built UI; hashed assets cached one year; `index.html` never cached.
- P1.6: Caddy sets `X-Forwarded-For`, replacing any client value.
- P1.7: Header on every response: `Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; font-src 'self'; connect-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'`.
- P1.8: Add `'wasm-unsafe-eval'` to `script-src` only if the PDF engine needs WebAssembly, and nothing else; never `'unsafe-inline'` or `'unsafe-eval'`.
- P1.9: Headers on every response: `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Permissions-Policy: camera=(), microphone=(), geolocation=()`, `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Resource-Policy: same-origin`.
- P1.10: Body limit 256 KB on `/api`; 6 MB on `/api/rpc/document_upload` only; over → 413.
- P1.11: Rate limits per IP: 10 logins per minute, 30 refreshes per minute, 600 API calls per minute; over → 429.
- P1.12: Caddy is built with its rate-limit module (`caddy/Dockerfile`).

## P2 Services, configuration, secrets

- P2.1: Compose services: `db` (PostgreSQL 16), `api` (PostgREST), `web` (Caddy + built UI), `jobs` (scheduler), one-shot `migrate`.
- P2.2: Every image is pinned by digest.
- P2.3: Every service has a healthcheck; `api` waits for `db`, `web` waits for `api`.
- P2.4: Secrets (JWT secret of at least 32 random bytes, database passwords) are Docker secret files under `secrets/`; never in images or git.
- P2.5: `.env.example` lists names only.
- P2.6: PostgREST: `db-schemas = core,inbox,inv,bank,tva,rep,close,home,cmd,ops`, `db-anon-role = anon`, `db-pre-request = core.check_request`, `db-max-rows = 5000`, `openapi-mode = follow-privileges`, `db-plan-enabled = false`, `jwt-secret` from the secret file.
- P2.7: Exports read more than 5 000 rows by paging.
- P2.8: Functions are called as `POST /api/rpc/<name>`; plugin-only functions are not callable by user roles (R.31).
- P2.9: Statement timeouts: user roles 15 s; `sync_ops` and `sync_backup` 60 s; `pg_dump` sets its own session timeout to 0.
- P2.10: Postgres: `password_encryption = scram-sha-256`, `logging_collector = on`, `log_destination = jsonlog`, `log_directory` on the shared `logs` volume, `log_min_error_statement = panic`, `log_parameter_max_length_on_error = 0`, `log_connections = on`, `shared_buffers = 512MB`.
- P2.11: Run order: `migrate` applies every migration on a fresh volume, then `api` and `web` start; `make demo SCENARIO=june` loads data; `jobs` starts its schedule.
- P2.12: Makefile targets: `reset`, `demo`, `test`, `e2e`, `backup`, `restore`, `restore-test`, `psql`, `logs`.
- P2.13: Repository layout: `compose.yaml`; `.env.example`; `Makefile`; `caddy/` (`Dockerfile`, `Caddyfile`); `jobs/` (`Dockerfile` with postgres client, dbmate, cron; `crontab`, `backup.sh`, `restore_test.sh`, `integrity.sh`, `ingest_logs.sh`, `purge.sh`); `db/migrations/`; `db/schema.sql`; `db/demo/` (`load.sh`, `june.sql`, `yearend.sql`, `documents/`); `db/tests/`; `web/src/core/`; `web/src/plugins/<name>/`; `e2e/`; `scripts/trace.sh`; `.github/workflows/ci.yml`.

## P3 Migrations

- P3.1: dbmate, files `db/migrations/<timestamp>_<name>.sql`, forward only, one transaction each; a fix is a new migration; down sections stay empty.
- P3.2: Migration order: `roles_extensions` (roles, pgcrypto, btree_gist, pg_trgm), `core_tables`, `core_walls`, `core_functions`, `core_views`, `ops`, `ref_cgnc`, `ref_rules`, `ref_layouts`, `ref_words`, `ref_checklist`, `inbox`, `inv`, `bank`, `tva`, `rep`, `close`, `home`, `cmd`.
- P3.3: The first migration runs as superuser and creates roles and extensions; every other object is owned by `sync_owner` or a plugin owner role.
- P3.4: Reference data are migrations: CGNC accounts, journals, TVA codes and rates, templates, statement layouts, command words, TVA settings, checklist items. Demo data never is.
- P3.5: Seeded CGNC subset, classes 1–7: every account the templates, layouts, demo and statements need, plus the main 4-digit accounts of each class, with official French labels; includes 1181, 3455, 3456, 34551, 34552, 4421, 4455, 4456, 4481, 6147; `needs_party` on 3421, 4411, 4421, 4481.
- P3.6: Seeded TVA rates: `valid_from 2020-01-01`, plus the LF 2024–2026 steps for the seeded codes that changed.
- P3.7: Other seeds: journals (C5.7), templates (C6.19–C6.31), `system` user, `core.plugin`, `core.export_role` (F11.10–F11.22), TVA account roles (F6.7), default deadline rule (F6.4), cash limits 5 000 / 50 000 from 2020-01-01 with `over_limit = whole` (F6.5), 106-I prefixes (F6.6), CPC and bilan layouts (F7.7), command words (F10.3), default checklist items (F8.3).
- P3.8: After migrating, `db/schema.sql` is dumped and committed; CI checks it matches a fresh migrate.
- P3.9: Lint refuses a migration that DROPs, UPDATEs, DELETEs or TRUNCATEs an append-only table (G7.4).

## P4 Tests and CI

- P4.1: Database tests: pgTAP, one file per feature in `db/tests/` (`c01_auth.sql` … `c16_studs.sql`, `f02_inbox.sql` … `f11_exports.sql`, `p03_migrations.sql` …); test names start with their test id.
- P4.2: UI logic tests: Vitest (G2 parsing, formatting, refresh coordinator, CSV mapping, export builders, command parser).
- P4.3: End-to-end tests: Playwright against the full stack with demo data: `e2e/demo-step-1.spec.ts` … `e2e/demo-step-9.spec.ts` and `e2e/roles.spec.ts` (role-matrix smoke test).
- P4.4: Demo step 1: sysadmin: security log, a suspicious lock, technical logs, backup status (C1, C2, C11, F1, P5, P6).
- P4.5: Demo step 2: supplier invoice from the Inbox; accountant submits, finance manager validates (F2, F4, C6, C7, C8).
- P4.6: Demo step 3: a mistake fixed by reversal (C9, F3).
- P4.7: Demo step 4: customer invoice, payment matched, aged balance (F4).
- P4.8: Demo step 5: TVA return prepared, validated, locked (F6).
- P4.9: Demo step 6: CPC → bilan, exported to PDF with its stamp (F7, F11, C15).
- P4.10: Demo step 7: month closed from its checklist (C10, F8, F5).
- P4.11: Demo step 8: auditor: read-only, audit trail, integrity check, audit extract (C11, C12, F1, F11).
- P4.12: Demo step 9: annual close and opening entries, scenario `yearend` (F8).
- P4.13: `scripts/trace.sh`: every test id in docs/build/TESTS.md ↔ every test name.
- P4.14: GitHub Actions on every pull request: lint and type check, schema check (P3.8), database tests, UI tests, end-to-end tests, image build, dependency audit (high and above fails), secret scan.
- P4.15: Branch protection on `main` requires every CI job.

## P5 Backups and restore test

- P5.1: Daily at 01:30: custom-format dump by `sync_backup`, with `--exclude-table-data=core.jwt_key`, plus a manifest: time, size, SHA-256, both chain heads, entry count, trial-balance digest.
- P5.2: On restore, `migrate` writes `core.jwt_key` back from the secret file.
- P5.3: `sync_backup` has `pg_read_all_data` and `BYPASSRLS`, and no write grant. GUARD: row security is forced on every table and `pg_read_all_data` does not bypass it; `pg_dump` fails on tables whose policies hide rows.
- P5.4: Retention: 14 daily, 8 weekly, 24 monthly.
- P5.5: After each annual close, a year-end backup is kept at least 10 years; pruning never removes it.
- P5.6: Weekly restore test: restore the latest dump into a scratch database, run `core.verify_integrity()` there, compare chain heads, counts and digest with the manifest; the result is one `ops.job_run` row.
- P5.7: `make backup`; `make restore FILE=…` refuses a non-empty database without `FORCE=1`.
- P5.8: Backups on their own volume, files mode 0600.
- P5.9: Off-site copies and encryption are not built.

## P6 Jobs and technical logs

- P6.1: The `jobs` service runs: backup and restore test (P5), nightly integrity check (C12.16), log ingest every minute, purge.
- P6.2: Each job run writes one `ops.job_run` row: job (`backup`, `restore_test`, `integrity`, `log_ingest`, `purge`), start, end, status (`running`, `ok`, `failed`), detail (sizes, counts, heads; never book data).
- P6.3: Ingested into `ops.tech_log`: Caddy access and error log (JSON), Postgres log (JSON, user id from `application_name` `u:<uuid>`), the jobs' own output.
- P6.4: Redaction at ingest: path without query string; no header except user agent.
- P6.5: Redaction at ingest for Postgres: only time, severity, SQL state, message, role, user id; never statement text or parameters.
- P6.6: `ops.log_cursor (file, inode, offset)` tracks ingest position.
- P6.7: PostgREST's process log stays on its standard output (`docker compose logs api`).
- P6.8: `ops.purge()` deletes `ops.tech_log` rows older than 90 days, revoked or expired sessions older than 90 days, and `core.login_guard` rows whose window and lock both ended more than 1 day ago; nothing else.
- P6.9: Audit rows are never purged.
- P6.10: `sync_ops`: INSERT on `ops.tech_log` and `ops.job_run`; UPDATE on `ops.log_cursor` and on `ops.job_run` columns `finished_at`, `status`, `detail`; EXECUTE `ops.purge()`.
- P6.11: `sysadmin` reads `ops.v_tech_log` and `ops.v_job_last`; nobody writes technical logs or job runs through the API.

## F1 Shell, settings, admin and audit screens

- F1.1: Pages: sign-in; must-change-password; signed-out page stating why (idle, revoked, role changed, signed in as someone else).
- F1.2: The access token lives in memory only; never in localStorage or sessionStorage.
- F1.3: On page load the UI calls `core.refresh` to get an access token.
- F1.4: The UI refreshes about 1 minute before expiry, only if the user acted in the last 30 minutes.
- F1.5: One tab refreshes at a time (Web Locks); the new token goes to the other tabs (BroadcastChannel).
- F1.6: Rail `accountant`: Home, Inbox, Journal, Invoices, Bank, TVA, Reports, Close, Settings (parties, accounts).
- F1.7: Rail `finance_manager`: Home, Inbox, Journal (To validate), Invoices, Bank, TVA, Reports, Close, Settings.
- F1.8: Rail `auditor`: Home, Journal, Invoices, Bank, TVA, Reports, Close, Audit, Integrity.
- F1.9: Rail `sysadmin`: Home, Users, Security, Technical logs.
- F1.10: Menus hide what a role cannot use; direct navigation to another role's page shows "not allowed".
- F1.11: Every page shows the demo date badge (G3.6) and the command bar (F10).
- F1.12: Amount inputs follow G2 with a live preview.
- F1.13: Errors: the database sentence as is, code in small text; 401 → sign-in page; 403 → the sentence, no retry.
- F1.14: Settings for `accountant`: parties (C4), sub-accounts (C3).
- F1.15: Settings for `finance_manager`: parties, sub-accounts, company (C5), journals, bank accounts (F5), TVA rates and settings (C6, F6), templates, bank rules (F5), checklist items (F8).
- F1.16: Each setting shows who changed what and when.
- F1.17: Users screen (`sysadmin`): list with role, active, last sign-in, open sessions; create, change role (reason), deactivate or reactivate (reason), reset password, list and revoke sessions.
- F1.18: Security log screen (`sysadmin`): filters user, email, IP, date, event; suspicious rows flagged (C2.9); export (F11).
- F1.19: Audit viewer (`auditor`; `sysadmin` limited to `security` and `admin`): filters user, date range, category, action, object type and id; detail shows before/after field by field with a link to the object; export of the filtered extract.
- F1.20: Integrity screen (`auditor`): "Check integrity" runs `core.verify_integrity()`; shows both chains ok or the first broken row with a link; shows the current chain head to copy.
- F1.21: Technical logs screen (`sysadmin`): filters source, level, time range, text; read-only.
- F1.22: Jobs panel (`sysadmin`): last backup, restore test, integrity check, each with time and status.
- F1.23: Sysadmin pages never call a books endpoint.

## F2 Inbox

- F2.1: Upload PDF, JPG or PNG, at most 5 MB, through `core.document_upload` (C17); the UI also refuses larger files before upload.
- F2.2: Same file twice (same SHA-256) → the existing document and item, with when and by whom it came in.
- F2.3: `inbox.item` has one row per document (`document_id` unique).
- F2.4: Item state: `dismissed` if the last `inbox.item_event` is a dismiss; else `posted` if a posted entry has `meta.inbox.item_id`; else `drafted` if a live draft has it; else `new`.
- F2.5: Only dismiss and restore are stored (`inbox.item_event`); the other states are computed in `inbox.v_item`.
- F2.6: Dismiss needs a reason of at least 3 characters (`SYNC-INB-01`); a dismissed item can be restored.
- F2.7: A dismissed item stays dismissed whatever happens to its drafts.
- F2.8: From an item the accountant picks or creates the party (search by name or ICE).
- F2.9: Suggestion = the template used most in the party's last 3 posted entries, with the account last used; shown as "Same template as your last 3 from this supplier".
- F2.10: The accountant fills amounts and sees the line preview (`core.template_preview`).
- F2.11: From an item the accountant creates a supplier invoice (F4, any purchase on credit) with `inbox.make_invoice`, or a plain draft (cash purchase, fee note…) with `inbox.make_draft`.
- F2.12: The document is attached to the draft; the item is linked through `meta.inbox = {item_id}`.
- F2.13: One document may back several drafts; the item lists them all.
- F2.14: Viewer: images from a blob; PDFs drawn to a canvas with pdf.js; a file that cannot be drawn shows "Can't preview this file".
- F2.15: Files are never served inline as pages (C17.5).
- F2.16: No OCR.
- F2.17: `inbox.add(document_id)`: caller `accountant`; returns the item (existing one for a known document).
- F2.18: `inbox.dismiss(item_id, reason)` and `inbox.restore(item_id)`: caller `accountant`.
- F2.19: `inbox.suggest(party_id)`: caller `accountant`; returns `(template_code, account_no, based_on)`.
- F2.20: `inbox.make_draft(item_id, template_code, params)`: caller `accountant`; calls `core.draft_from_template` and sets `meta.inbox`.
- F2.21: `inbox.make_invoice(item_id, invoice jsonb)`: caller `accountant`; calls `inv.invoice_create` and sets `meta.inbox`.

## F3 Journal

- F3.1: Tabs: Entries (validated), Drafts (mine / all), To validate (`finance_manager`).
- F3.2: Filters: journal, period or date range, account (number or prefix), party, status, amount range, text (label, piece ref, entry ref).
- F3.3: Pages of 50 rows, keyset pagination, indexed.
- F3.4: First page of a filter over 50 000 lines in under 1 second.
- F3.5: Entry panel: lines with TVA codes, maker and checker with times, piece viewer, seal status, reversal links, plugin links (invoice, bank match, TVA return), audit history (`auditor`).
- F3.6: T-account panel: one account over a period; opening, debits, credits, closing.
- F3.7: Draft editor (maker, own drafts): header, line grid, balance bar ("Difference 120,00", orange), live problems list, "From template", attach document, submit / withdraw / discard.
- F3.8: Drafts show "Number given at validation".
- F3.9: Validation panel (`finance_manager`): opens the draft at its current version; Validate, or Reject with a reason of at least 10 characters.
- F3.10: "Validate selected" reports skipped drafts with the reason: own, changed, blocked.
- F3.11: A refused validation reloads the draft.
- F3.12: Reverse (`accountant`): shows the mirror lines before confirming; plugin refusals shown as returned.
- F3.13: The `auditor` reads everything and writes nothing.

## F4 Invoices, payments, matching

- F4.1: Invoice kinds: `sale`, `sale_credit` (credit note we issue), `purchase`, `purchase_credit`.
- F4.2: Header: party; invoice date (the document's date); due date; posting date (the entry date); supplier number; notes.
- F4.3: Due date default = invoice date + the party's payment terms; editable 0–120 days after the invoice date, up to 180 with the party's `sector_decree_ref`.
- F4.4: Posting date default = invoice date; if that date is in a closed period or a locked TVA period: the first day that is in an open period and on or after `tva.first_unlocked_day()`.
- F4.5: Supplier number: required for `purchase` and `purchase_credit`, absent otherwise; unique per supplier among invoices not `cancelled` (`SYNC-INV-02`), checked under an advisory lock on the party.
- F4.6: Items: description, quantity (> 0, 3 decimals), unit price (≥ 0), discount % (0–100), TVA code, account (sales under `71`, purchases under `6`).
- F4.7: Item HT = `round(quantity × unit_price × (1 − discount_pct / 100), 2)` per item.
- F4.8: Invoice total must be above 0 (`SYNC-INV-11`).
- F4.9: Asset purchases: a `PUR_ASSET` draft (4481 with the party) from the Inbox, matched like any party line.
- F4.10: A document mixing supplies and an asset gives a purchase invoice plus a `PUR_ASSET` draft; the duplicate-piece warning is expected.
- F4.11: Writing or changing an invoice regenerates its draft with the engine: journal `VTE` or `ACH`, base line per (account, code), tax line per code, one TTC line on 3421 or 4411 with the party; `meta.inv`.
- F4.12: Invoice draft lines edited by hand → submit refused (`SYNC-INV-05`).
- F4.13: Purchases: a code's tax may be the printed amount (`inv.tax_override`, purchase kinds only, C6.38).
- F4.14: Supplier without ICE → not deductible: TTC on the expense, no 34552 line, badge.
- F4.15: A purchase or purchase credit has a `deductible` flag (default true; always true on sales); false → not deductible as F4.14.
- F4.16: An invoice and its items cannot change once its draft is submitted (`SYNC-INV-01`); editable again only after reject or withdraw.
- F4.17: A sale validates only if `core.company_ready_for_sales()` returns nothing (`SYNC-INV-06`) and a professional customer has an ICE (`SYNC-INV-07`).
- F4.18: An individual customer needs no ICE; none is printed.
- F4.19: Sale numbering: `FAC-2025-0006`; credit notes `AV-2025-0001`; per series and fiscal year, gapless, given at validation from `inv.number_counter`.
- F4.20: A sale or credit note dated before the last numbered one of its series → warning `inv_date_order` at submit, never a refusal.
- F4.21: At numbering, seller and customer details are snapshotted in `inv.invoice_snapshot`; reprints use the snapshot.
- F4.22: A credit note references one posted invoice of the same party; items copied and may be reduced; total credited never exceeds the invoice TTC (`SYNC-INV-03`, with the remaining amount).
- F4.23: A sale or credit note entry is never reversed: it is cancelled by a credit note (`SYNC-INV-04`).
- F4.24: A purchase invoice entry can be reversed; the invoice becomes `cancelled`.
- F4.25: "Record payment" from one or more invoices of one party: `CUST_PAY` / `SUPP_PAY` (bank) or `CUST_PAY_CASH` / `SUPP_PAY_CASH`; amount defaults to the open amount; planned allocation in `meta.inv.allocate`; matches created when the payment entry is validated.
- F4.26: Payment evidence: method `transfer`, `cheque`, `card`, `bill`, `compensation` or `cash`, stored in `inv.payment`.
- F4.27: Proof: cheque number, transfer reference or bill number in `reference`; `compensation` needs the signed agreement attached (`offset_doc_id`).
- F4.28: `cash` only on a cash journal; bank journals need a non-cash method.
- F4.29: TVA reads the payment method from `inv.payment`, never from the journal.
- F4.30: A payment posted by hand gets its record through `inv.payment_evidence_add` (same checks as `inv_payment_evidence`; audited, category `plugin`; refused if a row exists).
- F4.31: Manual matching: a debit line and a credit line of the same party on the same collective account, with an amount (`SYNC-INV-08`).
- F4.32: Partial matching is allowed; never beyond a line's remaining amount (`SYNC-INV-09`), checked under an advisory lock on the party.
- F4.33: Unmatching adds an `unmatch` row pointing at the match, with a reason; nothing is edited.
- F4.34: Matching writes no ledger line and never changes a balance.
- F4.35: Not matchable: lines in journal `AN`, lines of reversed entries, lines of reversals.
- F4.36: An allocation's date = the later `entry_date` of its two lines.
- F4.37: Advance: "Record advance" posts `CUST_ADVANCE` (bank → 4421, full amount, with its TVA code).
- F4.38: When the invoice exists, "Apply advance" posts `ADVANCE_APPLY` (4421 → 3421, same party); that line is matched to the invoice like a payment.
- F4.39: Cash to one supplier above the `tva.cash_limit` per day or per month → warning on the payment draft that TVA above the limit will not be deductible.
- F4.40: An overpayment stays unapplied on the party, shows in the aged balance and can be matched later.
- F4.41: Statuses are computed, never stored: before posting from the draft (`draft`, `submitted`, `rejected`, `discarded`); after posting `open`, `partly_paid`, `paid`, `overdue`, `credited`, `cancelled`.
- F4.42: `overdue` = open and due date before `core.today()`, with days late.
- F4.43: Aged balance as of a date, customers (3421) or suppliers (4411, 4481), per party: not due, 1–30, 31–60, 61–90, 91–120, over 120 days past due, plus unapplied payments or credits.
- F4.44: Each party's aged-balance total = its balance on the collective account at that date.
- F4.45: Open items live across fiscal years; AN lines never take part.
- F4.46: Party history: invoices, payments, open amount, average days to pay over 12 months, templates used.
- F4.47: Reaction `m_10_inv`: `meta.inv.invoice_id` on a `sale` or `sale_credit` → next number, `inv.invoice_number` row, `inv.invoice_snapshot` row.
- F4.48: Reaction `m_10_inv`: `meta.inv.payment` → one `inv.payment` row; the method is `cash` exactly when the entry's journal kind is `cash`.
- F4.49: Reaction `m_10_inv`: `meta.inv.allocate` → `inv.allocation` rows (source `payment`) from the entry's collective line to each planned invoice line.
- F4.50: `inv.allocation` BEFORE INSERT for a match: both lines on the same collective account and party; debit line has a debit, credit line a credit; neither in journal `AN`; neither entry reversed nor a reversal; amount ≤ what remains on each line.
- F4.51: `inv.allocation` BEFORE INSERT for an unmatch: target is an active match; same lines and amount; reason required.
- F4.52: Draft check `inv_consistency` (block): invoice draft lines equal `core.engine_lines` for its items; credit note total ≤ remaining; sale needs `core.company_ready_for_sales()` and a professional customer's ICE; supplier number free.
- F4.53: Draft check `inv_payment_evidence` (block): payment draft on a bank journal needs a non-cash method and its reference; `compensation` needs the signed agreement; `cash` only on a cash journal.
- F4.54: Draft check `inv_cash_limit` (warn): F4.39.
- F4.55: Draft check `inv_reverse` (block, mode `reverse`): target entry belongs to a `sale` or `sale_credit`, or a line of it is in an active match.
- F4.56: `inv.v_allocation_active`: match rows with no unmatch row.
- F4.57: `inv.v_invoice`: invoice with number, HT, TVA, TTC (from draft or entry lines), open amount, status, `days_late`.
- F4.58: `inv.v_open_item`: lines on collective accounts across all years, excluding journal `AN`, reversed entries and reversals; with matched amount, open amount, due date (the invoice's, else entry date + party terms).
- F4.59: `inv.invoice_create(invoice jsonb)`: caller `accountant`; invoice, items and draft.
- F4.60: `inv.invoice_update(id, draft_version, invoice jsonb)`: caller `accountant` (maker); replaces items and calls `core.draft_regenerate`.
- F4.61: `inv.credit_note_create(invoice_id, items jsonb)`: caller `accountant`.
- F4.62: `inv.payment_draft(party_id, allocate jsonb, method, reference, instrument_date, offset_doc_id, date, journal)`: caller `accountant`.
- F4.63: `inv.payment_evidence_add(entry_id, method, reference, instrument_date, offset_doc_id)`: caller `accountant`.
- F4.64: `inv.allocate(debit_line_id, credit_line_id, amount)` and `inv.unmatch(allocation_id, reason)`: caller `accountant`.
- F4.65: `inv.aged_balance(as_of, side, upto_seal)` and `inv.party_history(party_id)`: caller books readers.

## F5 Bank

- F5.1: Bank account (`finance_manager`): account 5141 or a postable sub-account of it, its journal (one bank account per journal), bank name, RIB.
- F5.2: RIB: 24 digits; `bank.rib_key_ok(rib)`: last 2 digits = 97 − ((first 22 digits × 100) mod 97) (`SYNC-BNK-01`).
- F5.3: CSV import uses a saved profile per bank account: delimiter (`,` `;` tab), encoding (`utf-8`, `windows-1252`), date format (`dd/mm/yyyy`, `yyyy-mm-dd`, `dd-mm-yyyy`), decimal separator, header rows, columns date, label, reference, and either one signed amount or both debit and credit.
- F5.4: A profile with a debit column needs a credit column, and has no amount column when it has them.
- F5.5: The CSV is parsed in the browser (G2 amount rules, preview before import); every row is checked again in the database.
- F5.6: At most 1 000 lines per import call; the UI splits a longer file into consecutive statements by date.
- F5.7: The accountant types opening and closing balances from the bank's document.
- F5.8: Import refused if opening + Σ lines ≠ closing (`SYNC-BNK-02`).
- F5.9: Import refused if dates overlap another non-voided statement of the account (`SYNC-BNK-03`).
- F5.10: Import refused if opening ≠ the previous statement's closing, unless first (`SYNC-BNK-04`).
- F5.11: Import refused if a line date is outside `date_from..date_to`, or the profile belongs to another account.
- F5.12: Statement line amount ≠ 0: + money in, − money out.
- F5.13: Statement lines never change; a wrong import is voided whole with a reason (only `voided_at`, `voided_by`, `void_reason` ever change on `bank.statement`); voided lines are kept and ignored.
- F5.14: Void refused while any line of the statement is matched (`SYNC-BNK-07`).
- F5.15: A match group joins statement lines and ledger lines on that bank account with equal sums: Σ statement amounts = Σ (debit − credit) of the entry lines (`SYNC-BNK-05`); one-to-one, one-to-many, many-to-one.
- F5.16: A line is in at most one active group (`SYNC-BNK-06`).
- F5.17: `bank.match` runs under an advisory lock on the account; statement lines must not be voided; entry lines must be on the account.
- F5.18: Unmatching adds a `bank.unmatch` row with a reason.
- F5.19: A group with no statement line must be an entry and its reversal, summing 0.
- F5.20: Suggestions: same amount within ±5 days first, then bank rules.
- F5.21: Bank rule (`finance_manager`): case-insensitive substring of the label → template and account, with a priority.
- F5.22: Bank rules are tried by `priority` ascending (lowest first), then by `id` ascending; the first active match wins.
- F5.23: An unmatched statement line can become a draft prefilled from bank rules (template, date, amount); `meta.bank.statement_line_id` carries the line.
- F5.24: Reaction `m_20_bank`: `meta.bank.statement_line_id` → a match group with that line and the entry's line on the bank account.
- F5.25: Reconciliation as of a date: statement balance, ledger balance, unmatched ledger lines, unmatched statement lines; ledger balance + unmatched statement lines − unmatched ledger lines = statement balance, shown and required.
- F5.26: Close check `bank_matched`: each active bank account has a statement reaching the period end and no unmatched statement line dated in or before the period.
- F5.27: Unmatched ledger lines (uncashed cheques) do not block a close; they are listed.
- F5.28: Draft check `bank_reverse` (block, mode `reverse`): a line of the target entry is in an active group.
- F5.29: `bank.statement_import(account_no, profile_id, filename, sha256, opening, closing, lines jsonb)`: caller `accountant`.
- F5.30: `bank.statement_void(id, reason)`: caller `accountant`.
- F5.31: `bank.match(statement_line_ids[], entry_line_ids[], note)` and `bank.unmatch(group_id, reason)`: caller `accountant`.
- F5.32: `bank.suggest(statement_line_id)`: caller `accountant`; returns candidate ledger lines and rule.
- F5.33: `bank.draft_from_line(statement_line_id, template_code, params)`: caller `accountant`.
- F5.34: `bank.reconciliation(account_no, as_of, upto_seal)`: caller books readers.

## F6 TVA

- F6.1: Settings are rows of `tva.setting (valid_from, regime, periodicity, option_declared_on)`, `valid_from` on a month's first day, in the future (`SYNC-TVA-05`).
- F6.2: Regime `encaissements` (default) or `debits`; `debits` requires `option_declared_on`.
- F6.3: Periodicity `monthly` or `quarterly`; a change applies only from a fiscal year start (`SYNC-TVA-05`); `quarterly` refused when last year's taxable sales reached 1 000 000 MAD (`SYNC-TVA-06`); below that, and in the first fiscal year, the setting decides.
- F6.4: Deadline rule (`tva.deadline_rule`): filed and paid by the last day of the month after the period.
- F6.5: Cash limits (`tva.cash_limit`): 5 000 MAD TTC per day and 50 000 MAD per month, per supplier, with `valid_from`; `over_limit` `whole` (default: all the payment's TVA lost) or `excess` (only the share above the limit); the limits apply to every supplier.
- F6.6: Excluded expenses: account prefixes in `tva.nondeductible_prefix`; seeded with missions and receptions only (6143).
- F6.7: Account roles (`tva.account_role`): 4455 `collected`, 34552 `deductible_goods`, 34551 `deductible_assets`, 4456 `due`, 3456 `credit`.
- F6.8: An item = one source of TVA with date, code, base, tax: a ledger line or an `inv.allocation` row.
- F6.9: Collected under `debits`: tax lines on 4455 and their base lines, by entry date.
- F6.10: Collected under `encaissements`: payment allocations on sale invoices, by payment date; tax = matched amount × invoice tax / invoice TTC, per code, net of credit notes matched to the invoice.
- F6.11: Allocations against credit notes are not items; unmatches and refunds count negative.
- F6.12: Deductible, both regimes: payment allocations on purchase invoices, pro-rata as F6.10, by payment date.
- F6.13: An allocation item exists only when its credit side (sales) or debit side (purchases) is a payment line (entry in a bank or cash journal).
- F6.14: Advances: a 4421 line with a `tax_code` in a bank or cash journal is an item at its entry date, both regimes: `tax = amount − round(amount / (1 + rate), 2)`, `base = amount − tax`.
- F6.15: Applying an advance (`ADVANCE_APPLY`) is not an item; later bank payments on the invoice are, pro-rata; advance tax + payment tax = invoice tax, declared once.
- F6.16: Entries with tax lines and no collective account line (cash sale, cash purchase, bank fee) are items at the entry date, both regimes.
- F6.17: Only payments whose `inv.payment.method` is `cash` count toward the cash limits.
- F6.18: Cash limit exceeded → the payment's deductible tax moves to `refused_tax`, whole or above the limit per `over_limit`, listed as not deductible; Sync proposes a `TVA_NONDED` draft.
- F6.19: A deductible item whose payment entry has no `inv.payment` row → `no_evidence`, not counted until `inv.payment_evidence_add`.
- F6.20: A deductible item not declared within 12 months after its payment month → `expired`, listed, not counted.
- F6.21: An invoice's TVA is declared once; invoices whose tax was declared under one regime are skipped by the other.
- F6.22: A regime change applies to invoices dated from its start; older invoices stay under the old regime until settled.
- F6.23: Net = collected − deductible − credit carried in from the last validated return; > 0 → TVA due; < 0 → new credit.
- F6.24: Supplier without ICE → no deduction.
- F6.25: Out-of-scope codes make no item.
- F6.26: TVA periods are calendar months or quarters, whatever the fiscal year.
- F6.27: A return covers one month or quarter per the settings in force; `tva.prepare` is refused while `period_to ≥ core.today()`.
- F6.28: One return per period (`SYNC-TVA-04`).
- F6.29: Preparing lists every item not in a validated return and dated up to the period end; items dated before the period start are `late`.
- F6.30: Under `encaissements`, payments with an open amount on 3421, 4411 or 4481 dated in the period are listed as warnings (`unmatched_payments`).
- F6.31: Items are found by `tva.candidates(period_to)`; nothing is stored before validation.
- F6.32: Preparing creates `tva.return` and its settlement draft with `core.draft_create_lines`, journal `OD`, dated `period_to`.
- F6.33: Settlement lines: D 4455 collected · C 34552 deductible goods · C 34551 deductible assets · C 3456 credit carried in · then C 4456 due, or D 3456 new credit; a negative figure flips its line's side.
- F6.34: "Refresh" (`tva.refresh`) rebuilds the settlement draft lines.
- F6.35: Validation = `finance_manager` validates the settlement draft.
- F6.36: Reaction `m_30_tva`: `meta.tva.return_id` on a settlement → recompute candidates, insert `tva.return_item` rows, compare totals with the entry's lines (`SYNC-TVA-03` if different), insert `tva.lock`.
- F6.37: Wall `tva_lock_wall` (BEFORE INSERT on `core.entry_line`): a line on a TVA account or with a `tax_code`, dated inside a `tva.lock` range → `SYNC-TVA-01`; 4456 and 3456 are not walled.
- F6.38: The settlement's own lines are inserted before its reaction writes the lock, so they pass the wall.
- F6.39: The wall takes advisory lock `tva` in shared mode; the reaction takes it in exclusive mode.
- F6.40: Draft check `tva_codes` (block): a line on a TVA account without `tax_code` (`SYNC-TVA-02`), settlement drafts excepted.
- F6.41: Draft check `tva_locked` (block, modes `submit` and `approve`): a line `tva_lock_wall` would refuse.
- F6.42: `tva.first_unlocked_day()` = the day after the last locked TVA range.
- F6.43: Drill-down: figure → items → entry, invoice or allocation (`tva.v_item`).
- F6.44: Return document (F11) includes the relevé des déductions (`tva.v_releve_deductions`): per deductible item, supplier name, IF, ICE, invoice number and date, description of goods, works or services (from the invoice items, else the entry label), HT, TVA, rate, payment method, reference and date.
- F6.45: Return document sections: sales by rate, exempt sales (with and without deduction), exports, suspension, deductions on goods and services, on assets, credit carried, TVA due or credit.
- F6.46: Validating is not filing: after filing on SIMPL the accountant records the filing date and receipt number (`tva.filing`, `filed_on ≤ core.today()`); the return must be validated first.
- F6.47: "Record payment" creates a `TVA_PAY` draft linked to the return (`tva.payment_draft`); refused until the return's filing is recorded (`SYNC-TVA-07`).
- F6.48: Return status (computed, `tva.v_return`): `preparing`, `submitted`, `validated`, `filed`, `paid`; `late` when not filed or not paid by the deadline.
- F6.49: Deadline alert on Home and TVA (`tva.v_next_deadline`): next return due and days left; orange from 7 days before, and when late.
- F6.50: Close check `tva_filed`: monthly → the return covering the period's month is validated; quarterly → at the quarter's last month, the quarter's return is validated; filing not required.
- F6.51: A period that does not end on a month's last day (a stub) has no `tva_filed` check.
- F6.52: `tva.setting_add(valid_from, regime, periodicity)`: caller `finance_manager`.
- F6.53: `tva.deadline_rule_add(…)`, `tva.cash_limit_add(…)`, `tva.nondeductible_prefix_add(…)`: caller `finance_manager`.
- F6.54: `tva.prepare(period_from, period_to)` and `tva.refresh(return_id)` (maker): caller `accountant`.
- F6.55: `tva.payment_draft(return_id, journal)`: caller `accountant`; `TVA_PAY` draft with `meta.tva`.
- F6.56: `tva.nonded_draft(return_id, account_no)`: caller `accountant`; `TVA_NONDED` draft for refused tax.
- F6.57: `tva.record_filing(return_id, filed_on, receipt_ref)`: caller `accountant`.

## F7 Reports

- F7.1: Reports use C13; official = validated only; "Preview with drafts" is labelled "Preview — not official" and is not exportable.
- F7.2: One fiscal year at a time; a range across two years → `SYNC-REP-01`.
- F7.3: Trial balance: level (class, 2, 3, 4 digits, full account), date range; opening, debit, credit, closing; totals.
- F7.4: General ledger: account range and dates; running balance; each line links to its entry.
- F7.5: Journal report: one journal, date range, entries in number order, totals.
- F7.6: Livre d'inventaire: for a closed year, the closing balance of every account, the bilan and the CPC in one export (`inventory_book`).
- F7.7: CPC and bilan use the CGNC normal-model layouts in `rep.layout`, `rep.layout_line`, `rep.layout_map`, seeded by migration; the app has no write grant on them.
- F7.8: Accounts map to rubrics by longest prefix; a sub-account inherits its parent's rubric.
- F7.9: Each party's balance on a collective account is placed by its own sign (a customer in credit goes to customer advances in liabilities, never netted); a bank account in credit goes to treasury liabilities.
- F7.10: Bilan assets show gross, depreciation and provisions, net.
- F7.11: Before the year closes, the bilan's "Résultat net de l'exercice" = the CPC result.
- F7.12: N−1 column from the previous closed year; empty for a first year.
- F7.13: Assets ≠ liabilities → blocking alert naming the cause (balance on an unmapped prefix, e.g. class 8) and export refused (`SYNC-REP-02`).
- F7.14: While opening entries are pending: banner "Opening entries not posted yet"; figures shown as they are.
- F7.15: `with_drafts` is accepted only for screens; `core.export_log` refuses any parameter set with drafts.
- F7.16: `rep.trial_balance(year_id, date_from, date_to, level, with_drafts, upto_seal)`: caller books readers.
- F7.17: `rep.general_ledger(account_from, account_to, date_from, date_to, upto_seal)`: caller books readers.
- F7.18: `rep.journal_report(journal, date_from, date_to, upto_seal)`: caller books readers.
- F7.19: `rep.cpc(year_id, upto_seal)`: caller books readers; lines, N and N−1.
- F7.20: `rep.bilan(year_id, as_of, upto_seal)`: caller books readers; lines (gross, amort, net), N and N−1, balanced flag.
- F7.21: `rep.mapping_gaps(year_id)`: caller books readers; accounts with a balance and no rubric.

## F8 Close

- F8.1: Month checklist: no live drafts dated in the period (core); earlier periods closed (core); bank covered and matched (F5.26); TVA return validated when due (F6.50); manual items.
- F8.2: Manual items are rows of `close.checklist_item (code, label, scope month|year, active)`, edited by `finance_manager`.
- F8.3: Seeded items: "Cash counted", "Payroll booked" (month); "Stock counted", "Depreciation booked", "Corporate tax booked" (year).
- F8.4: `accountant` or `finance_manager` ticks or unticks an item with an optional note; each tick is a new `close.tick` row; the latest wins; audited.
- F8.5: Close check `checklist`: every active month item's latest tick for the period is true.
- F8.6: Each blocker links to the screen that fixes it (`close.v_month_track`, `close.v_year_track`).
- F8.7: Annual close (`close.year_close(year_id)`, `finance_manager`) is allowed only when every period of the year is closed, no live draft is dated in the year, the bilan balances, every TVA return of the year is validated, every year-scope item is ticked (`SYNC-CLO-01`).
- F8.8: Annual close, one transaction, step 1: the year becomes `closed`.
- F8.9: Step 2: the next year (12 months from the next day) is created and opened with its periods.
- F8.10: Step 3: `core.draft_create_system(year_id)` builds and submits the AN draft as `system`: journal `AN`, dated the new year's first day.
- F8.11: AN lines: one per balance-sheet account (classes 1–5) with a non-zero closing balance, from `rep.trial_balance`; collective accounts get one line per party with a non-zero balance instead, never an account-level line.
- F8.12: AN result line: classes 6–7 result on 1181 "Résultats nets en instance d'affectation" (debit side for a loss).
- F8.13: `core.draft_create_system` takes no lines from any caller, builds only from the closed year, journal `AN` only, at most one live AN draft per year; caller `sync_close` only.
- F8.14: `finance_manager` validates the AN draft (maker = `system`).
- F8.15: A rejected AN draft is rebuilt by `close.an_rebuild(year_id)` (`finance_manager`): discard and build again.
- F8.16: Before the year closes, drafts dated in the next year can be saved; they are submitted once that year is open.
- F8.17: Close check `an_posted`: the first period of a year opened by `close.year_close` cannot close before its AN entry is posted (`SYNC-CLO-02`).
- F8.18: A closed year never reopens.
- F8.19: Result allocation after the shareholders' meeting is an ordinary accountant draft (1181 → reserves, retained earnings, dividends); the checklist reminds it.

## F9 Home

- F9.1: All figures computed, official only, following `core.today()`.
- F9.2: `accountant` and `finance_manager`: revenue, expenses, result (month and year to date, vs last month and the same month last year); cash (class 51); receivables; payables; overdue invoices (count, amount); next TVA deadline.
- F9.3: To-do `accountant`: rejected and waiting drafts. To-do `finance_manager`: drafts to validate, periods ready to close.
- F9.4: 4-week cash projection: today's cash; per week + open customer invoices due that week (overdue ones in week 1, flagged) − open supplier invoices due that week − TVA due if its deadline falls in that week; ending cash per week; a negative week is orange; labelled "Projection from due dates — not official".
- F9.5: `auditor`: last integrity result, recent refusals, reopenings, reversals, discarded drafts.
- F9.6: `sysadmin`: failed sign-ins in 24 hours, locks, suspicious events, active sessions, last backup, restore test, integrity status; no book figure.
- F9.7: First year: comparison values are null and hidden, never 0.
- F9.8: `home.kpis(as_of)`, `home.cash_projection(as_of)` (4 rows: week, inflow, outflow, ending cash, negative flag), `home.todo()`, `home.auditor_summary()`, `home.admin_summary()` are `SECURITY INVOKER`.
- F9.9: `home.admin_summary()` reads only `core.v_security_log`, `core.v_chain_status`, `ops.v_job_last`.

## F10 Command bar

- F10.1: ⌘K / Ctrl K opens the bar on every page.
- F10.2: Search: entries by ref, invoices by number, parties by name or ICE, accounts by number or label, screens by name; results respect the caller's rights (`cmd.search(text)`, `SECURITY INVOKER`).
- F10.3: Commands (`accountant` only): `paid <supplier> <amount> [date] [cash]`, `received <customer> <amount> [date]`, `fee <amount> [date]`, `invoice <customer> <amount> [code]`; French words `payé`, `reçu`, `frais`, `facture`; words are rows of `cmd.word (word, lang, action)`.
- F10.4: Actions: `supplier_payment`, `customer_payment`, `bank_fee`, `sale_invoice`.
- F10.5: The parser is a deterministic grammar in the browser (`web/src/plugins/cmd/`), unit-tested with Vitest.
- F10.6: Amounts per G2 (`SYNC-CMD-01`); dates `today`, `yesterday`, `dd/mm`, `dd/mm/yyyy`.
- F10.7: `cmd.propose(action, party_text, amount, date, cash)` (`SECURITY INVOKER`) re-checks the amount, finds parties by trigram similarity (`pg_trgm`), writes nothing, returns `{template, party_candidates[], amount, date, cash, match_invoice}`.
- F10.8: For payments the proposal includes an open invoice of the same amount to match.
- F10.9: The proposal is shown as a preview; nothing is written until the accountant confirms; then the normal draft or invoice path runs (C7, F4).
- F10.10: Two matching parties → a short list; no match → offer to create it; unknown first word → a search.
- F10.11: `auditor`: search only.

## F11 Exports

- F11.1: Engines: ExcelJS (Excel), @react-pdf/renderer (PDF), loaded only when an export starts; IBM Plex fonts embedded; full ledger as CSV.
- F11.2: Flow: kind and parameters → `core.export_log` → stamp → read data with the stamp's `upto_seal` → build → download `sync_<kind>_<period>_<export id>.<ext>`.
- F11.3: Every PDF page footer: export id, generated at, by, period, chain head short form.
- F11.4: Every Excel file: a `Stamp` sheet and the same values in document properties.
- F11.5: Excel: amounts are numbers with a 2-decimal format; text from data is always written as text, never as a formula.
- F11.6: CSV: a cell starting with `=`, `+`, `-`, `@`, tab or carriage return is prefixed with `'`.
- F11.7: PDF limited to 5 000 lines; above, refused with the Excel/CSV suggestion (`SYNC-EXP-03`).
- F11.8: Invoice PDF carries: seller name, legal form, address, ICE, IF, RC, TP; customer name, address, ICE (professional); number and date; items with quantity, unit price, HT; TVA per rate; TTC; due date and payment terms; a credit note names the invoice it credits.
- F11.9: A second export of one invoice is marked "Copy".
- F11.10: Export matrix rows of `core.export_role` (F11.11–F11.22).
- F11.11: `trial_balance` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.12: `general_ledger` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.13: `journal` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.14: `cpc`, `bilan` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.15: `tva_return` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.16: `aged_balance` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.17: `bank_reconciliation` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.18: `invoice` (PDF): `accountant`, `finance_manager`, `auditor`.
- F11.19: `ledger_csv` (CSV): `accountant`, `finance_manager`, `auditor`.
- F11.20: `inventory_book` (PDF, Excel): `accountant`, `finance_manager`, `auditor`.
- F11.21: `party_data` (PDF): `finance_manager`; `audit_extract` (PDF, Excel): `auditor`.
- F11.22: `security_log` (Excel): `sysadmin`.

## E Error codes

Code · HTTP · message.

- SYNC-AUTH-01 · 401 · Email or password is wrong
- SYNC-AUTH-02 · 401 · Locked after failed attempts, until hh:mm
- SYNC-AUTH-03 · 401 · Session ended, sign in again
- SYNC-AUTH-04 · 401 · Refresh refused (expired, idle, reused)
- SYNC-AUTH-05 · 403 · Change your password first
- SYNC-AUTH-06 · 422 · Password must be 12 to 72 bytes and differ from the email
- SYNC-PERM-01 · 403 · Not allowed for your role
- SYNC-PERM-02 · 403 · You wrote this draft; someone else must validate it
- SYNC-ECR-00 · 403 · Validated records can't change; use a reversal
- SYNC-ECR-01 · 422 · Debit and credit differ by x
- SYNC-ECR-02 · 422 · An entry needs at least two lines
- SYNC-ECR-03 · 422 · Account x can't take entries (inactive or has sub-accounts)
- SYNC-ECR-04 · 422 · Account x needs a customer or supplier
- SYNC-ECR-05 · 422 · Add the piece reference
- SYNC-ECR-06 · 409 · Month x is closed; date it in y
- SYNC-ECR-07 · 409 · No open fiscal year for this date
- SYNC-ECR-08 · 422 · Date is after today
- SYNC-ECR-09 · 409 · This draft changed since you opened it; reload it
- SYNC-ECR-10 · 409 · Wrong state for this action (e.g. already validated)
- SYNC-ECR-11 · 409 · Already reversed, or a reversal is pending
- SYNC-ECR-12 · 422 · Reversals and opening entries can't be reversed
- SYNC-ECR-13 · 422 · A bank or cash entry must use the journal's account x
- SYNC-ECR-14 · 422 · At most 500 lines per entry
- SYNC-ECR-15 · 409 · Blocked by: … (plugin checks)
- SYNC-REF-01 · 422 · Account number must be 4–8 digits, classes 1–8
- SYNC-REF-02 · 409 · Already exists
- SYNC-REF-03 · 422 · ICE must be 15 digits for a professional party
- SYNC-REF-04 · 409 · Account still has a balance of x, or is in use by y
- SYNC-REF-05 · 409 · Party still has a balance of x
- SYNC-REF-06 · 422 · Payment terms must be 0 to 120 days, or up to 180 with a sector decree
- SYNC-REF-07 · 409 · Fiscal years must follow each other without gap
- SYNC-REF-08 · 409 · Demo date only in demo mode
- SYNC-REF-09 · 422 · ICE key is wrong
- SYNC-RULE-01 · 422 · No TVA rate x on date y
- SYNC-RULE-02 · 422 · Account x not allowed here (expects y…)
- SYNC-RULE-03 · 409 · A new rate can't start inside a closed month
- SYNC-RULE-04 · 422 · Template doesn't balance
- SYNC-RULE-05 · 422 · Printed TVA x differs from computed y by more than z
- SYNC-PER-01 · 409 · Drafts still dated in this month: …
- SYNC-PER-02 · 409 · Close earlier months first
- SYNC-PER-03 · 409 · Only the latest closed month can reopen
- SYNC-PER-04 · 422 · A reason is required
- SYNC-PER-05 · 409 · Blocked by: … (plugin close checks)
- SYNC-PER-06 · 409 · This month has not ended yet
- SYNC-USR-01 · 409 · You can't change your own role or deactivate yourself
- SYNC-USR-02 · 409 · At least one active sysadmin is required
- SYNC-USR-03 · 409 · The system user can't be changed
- SYNC-DOC-01 · 422 · Only PDF, JPEG or PNG files
- SYNC-DOC-02 · 413 · Files up to 5 MB
- SYNC-EXP-01 · 403 · Your role can't export this
- SYNC-EXP-02 · 422 · Exports use official figures only (no drafts)
- SYNC-EXP-03 · 422 · Too many lines for PDF; use Excel or CSV
- SYNC-INB-01 · 422 · A reason is required to dismiss
- SYNC-INV-01 · 409 · This invoice can't change once submitted
- SYNC-INV-02 · 409 · Supplier number x already booked for this supplier
- SYNC-INV-03 · 422 · Credit note exceeds what remains to credit (x)
- SYNC-INV-04 · 409 · An issued invoice is cancelled by a credit note, not a reversal
- SYNC-INV-05 · 409 · Lines were edited by hand; regenerate them from the invoice
- SYNC-INV-06 · 422 · Company profile is missing x
- SYNC-INV-07 · 422 · Customer x needs an ICE
- SYNC-INV-08 · 422 · Lines must belong to the same party and account
- SYNC-INV-09 · 422 · Amount is more than what remains to match (x)
- SYNC-INV-10 · 409 · Line is matched (allocation x); unmatch it first
- SYNC-INV-11 · 422 · Invoice total must be above 0
- SYNC-BNK-01 · 422 · RIB key is wrong
- SYNC-BNK-02 · 422 · Opening + lines ≠ closing (difference x)
- SYNC-BNK-03 · 409 · Statement dates overlap statement x
- SYNC-BNK-04 · 409 · Opening differs from the previous closing by x
- SYNC-BNK-05 · 422 · Group doesn't balance (difference x)
- SYNC-BNK-06 · 409 · Line already matched in group x
- SYNC-BNK-07 · 409 · Statement has matched lines; unmatch them first
- SYNC-TVA-01 · 409 · TVA for period x is filed; date it in the current period
- SYNC-TVA-02 · 422 · TVA line needs a TVA code
- SYNC-TVA-03 · 409 · TVA figures changed since prepared; refresh the return
- SYNC-TVA-04 · 409 · A return for this period already exists (x)
- SYNC-TVA-05 · 422 · Setting changes apply from a future month start (periodicity: a year start)
- SYNC-TVA-06 · 422 · Sales reached 1 000 000 MAD last year: returns must be monthly
- SYNC-TVA-07 · 409 · Record the filing first (date and receipt)
- SYNC-REP-01 · 422 · One fiscal year at a time
- SYNC-REP-02 · 409 · Bilan doesn't balance; see the unmapped accounts
- SYNC-CLO-01 · 409 · Year can't close: …
- SYNC-CLO-02 · 409 · Opening entries are not posted yet
- SYNC-CMD-01 · 422 · Couldn't read the amount (both comma and dot?)
