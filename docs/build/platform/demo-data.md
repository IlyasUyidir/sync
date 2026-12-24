# Rebuild and demo data

Touches: `core/auth.md`, `core/referentials.md`, `features/tva.md`, `features/close.md`

SQL: `core_demo`

## C14 Rebuild and demo data

- C14.1: `make reset`: remove volumes, start services, apply migrations, load the scenario, run the database tests; under 90 seconds.
- C14.2: Demo data goes only through the calls users make (functions, and the rows their role writes directly: parties, draft entries and lines), as the demo users' sessions: drafts by the demo accountant, validated by the demo finance manager; invoices, payments, statements, TVA returns and closes included.
- C14.3: No raw insert into ledger, plugin or audit tables by the demo loader.
- C14.4: Scenarios: `june` (default) and `yearend` (demo step 9).
- C14.5: `db/demo/load.sh` connects as `authenticator`, never as an owner.
- C14.6: Each demo user signs in once with `core.login(email, password)` from the loader's address `10.77.0.1`; each request then (one call, as one PostgREST request), in its own transaction, sets `request.jwt.claims` from that user's token, runs `SET LOCAL ROLE` to the token's role and calls `core.check_request()`, as PostgREST does.
- C14.7: The loader's only extra power is `core.demo_set_today(date)`, owned by `sync_owner`, called through the `migrate`-time connection, refused unless the company is in demo mode, and refused for a date before the demo date already set: matches, payments and filings are read as they are now, so the date never moves back past them. A scenario moves the date forward as its steps need (TVA settings from 01/01/2025, F6.1; each month's return paid on time) and ends on its demo date; starting it again is `make reset`.
- C14.8: Fictional names only (no real brands): Marjane → Al Baraka Market; ONEE → Énergie du Souss; Acme, Atlas Trading, Hôtel Medina, Imprimerie Nour kept.
- C14.9: `june`: company "Sync Demo SARL", demo mode, `demo_today = 2025-06-29`, full profile with fictional ICE, IF, RC.
- C14.10: `june` users: Aya (`accountant`), Ilyas (`finance_manager`), Omar (`auditor`), Sync Admin (`sysadmin`); demo passwords in README. Sync Admin is added with `core.sysadmin_bootstrap` (C2.18) and adds the others with `core.user_create`; each then sets the README password with `core.change_password`, so `must_change_password` ends false through the functions.
- C14.11: `june` TVA settings from 2025-01-01: `encaissements`, `monthly`.
- C14.12: `june`: fiscal year 2025 open; January–April closed with every close check met (statements imported and matched, TVA returns validated and paid, checklist ticked); May ended and open, its statements imported and matched, its return not yet prepared, so demo steps 5 and 7 prepare, validate and lock it and close it; June open.
- C14.13: `june`: the opening balances on 1 January as an ordinary `OD` entry by the accountant (journal `AN` is the system's, C5.12, and a first year has none, F8.13): 2340 60 000 · 3111 14 000 · 5141 24 000 · 5161 2 000 · 1111 −100 000. Then January–May sales and purchases as invoices, paid by bank transfer, so customers and suppliers owe only what invoices say; one Acme invoice of March stays unpaid and overdue.
- C14.14: `june`: May's result is 30 670,00 (sales 38 200,00 less purchases 7 530,00) and its TVA due about 7 000,00.
- C14.15: `june`: the mockup's validated June entries, invoices, payments and bank lines; inbox documents (fictional PDFs drawn for the demo, each with its supplier's ICE, its number, its date and its totals: an invoice, a cash ticket, a quote, and the paper of the electricity draft, with its piece reference); 3 drafts: Énergie du Souss electricity, Acme sale invoice, Imprimerie Nour without piece ref.
- C14.16: `june`: one locked-out sign-in on Ilyas's email from `192.0.2.66`, an IPv4 address that is neither the loader's nor the demo's and shares no key with them (C1.50) (the lock holds for that IP only, C1.7), loaded after Ilyas's last step (demo step 1).
- C14.17: `june`: everything made by Aya and validated by Ilyas through the real functions.
- C14.18: `yearend`: same company; January–November closed; December with its last entries posted, its statements imported and matched, its TVA return validated, its month checklist ticked, no drafts, so December closes on its own; the year checklist ready except one item; `demo_today = 2026-01-05`. The open item is the corporate tax, booked and left to tick; the stock and the depreciation are booked and ticked. The loader refuses to end if December has a blocker or the year waits for anything else.
- C14.19: `make demo` first sets, over the `migrate` connection as `sync_owner`, the company `mode = 'demo'` and the scenario's first demo date (C5.4), then runs the steps. It can stop after any demo step and keep the result as a template database `sync_<scenario>_<step>` (`sync_june_0` before any demo step); the identity test starts each state from a copy of one.
- C14.20: `make switch SCENARIO=…` puts a fresh copy of a scenario's checkpoint 0 in place of `sync`, with the API stopped, then starts the app again: June for demo steps 1 to 8, `yearend` for step 9, either one again for a rehearsal. A checkpoint that does not exist yet is made first, in a database beside `sync`. Refused when the company is not in demo mode; the scenario has no default.

## Tests

- [C14-1] reset from an empty machine ends with all tests green.
- [C14-2] in the demo data, no entry has maker = checker and every entry has a seal.
- [C14-3] every audit row caused by the loader has a session id, except its failed sign-ins (C14.16) and the rows the system user writes over the `migrate` connection (seeds, demo start and date, the demo sysadmin).
- [C14-4] `make demo` on a fresh database in `live` mode ends in demo mode with exactly the four users of C14.10, each with its role, signed in once each, none with `must_change_password`, and entries loaded; on a database that has a sysadmin it changes nothing; `sync_june_5` holds May's validated return and nothing of demo step 6.
- [C14-5] `make switch` stops the API, runs `db/demo/switch.sh` and starts the app; without a scenario it is refused before anything stops; a failure starts again the API that ran.
- [C14-6] the browser, demo step 9 on `yearend`: December closed, the corporate tax ticked, 2025 closed for good; its opening entries of 300 827,63, the result of 113 955,29 on 1181 among them, validated from Home; January 2026 opens on the same bilan.
