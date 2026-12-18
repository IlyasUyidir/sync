# Rebuild and demo data

Touches: `core/auth.md`, `core/referentials.md`, `features/tva.md`, `features/close.md`

## C14 Rebuild and demo data

- C14.1: `make reset`: remove volumes, start services, apply migrations, load the scenario, run the database tests; under 90 seconds.
- C14.2: Demo data goes only through the calls users make (functions, and the draft lines an accountant writes directly), as the demo users' sessions: drafts by the demo accountant, validated by the demo finance manager; invoices, payments, statements, TVA returns and closes included.
- C14.3: No raw insert into ledger, plugin or audit tables by the demo loader.
- C14.4: Scenarios: `june` (default) and `yearend` (demo step 9).
- C14.5: `db/demo/load.sh` connects as `authenticator`, never as an owner.
- C14.6: Per step the loader calls `core.login(email, password)` for the demo user, then in the same transaction as the step sets `request.jwt.claims` from the token's claims, runs `SET LOCAL ROLE` to the token's role and calls `core.check_request()`.
- C14.7: The loader's only extra power is `core.demo_set_today(date)`, owned by `sync_owner`, called through the `migrate`-time connection, refused unless the company is in demo mode, and refused for a date before the demo date already set: matches, payments and filings are read as they are now, so the date never moves back past them. A scenario moves the date forward as its steps need (TVA settings from 01/01/2025, F6.1; each month's return paid on time) and ends on its demo date; starting it again is `make reset`.
- C14.8: Fictional names only (no real brands): Marjane → Al Baraka Market; ONEE → Énergie du Souss; Acme, Atlas Trading, Hôtel Medina, Imprimerie Nour kept.
- C14.9: `june`: company "Sync Demo SARL", demo mode, `demo_today = 2025-06-29`, full profile with fictional ICE, IF, RC.
- C14.10: `june` users: Salma (`accountant`), Kenza (`finance_manager`), Omar (`auditor`), Ilyas (`sysadmin`); demo passwords in README. Ilyas is added with `core.sysadmin_bootstrap` (C2.18) and adds the others with `core.user_create`; each then sets the README password with `core.change_password`, so `must_change_password` ends false through the functions.
- C14.11: `june` TVA settings from 2025-01-01: `encaissements`, `monthly`.
- C14.12: `june`: fiscal year 2025 open; January–April closed with every close check met (statements imported and matched, TVA returns validated and paid, checklist ticked); May ended and open, its statements imported and matched, its return not yet prepared, so demo steps 5 and 7 prepare, validate and lock it and close it; June open.
- C14.13: `june`: the opening balances on 1 January as an ordinary `OD` entry by the accountant (journal `AN` is the system's, C5.12, and a first year has none, F8.13), customers and suppliers per party, then January–May activity, so balances on 31 May are: 2340 60 000 · 3111 14 000 · 3421 16 200 (Acme 7 200, Atlas Trading 4 800, Hôtel Medina 4 200) · 5141 31 000 · 5161 2 000 · 1111 −100 000 · 4411 −23 200.
- C14.14: `june`: May tuned to give result ≈ 30 670 and TVA due ≈ 6 930.
- C14.15: `june`: the mockup's validated June entries, invoices, payments and bank lines; inbox documents (fictional PDFs generated for the demo); 3 drafts: Énergie du Souss electricity, Acme sale invoice, Imprimerie Nour without piece ref.
- C14.16: `june`: one locked-out sign-in on Kenza's email from `192.0.2.66`, an IPv4 address that is neither the loader's nor the demo's and shares no key with them (C1.50) (the lock holds for that IP only, C1.7), loaded after Kenza's last step (demo step 1).
- C14.17: `june`: everything made by Salma and validated by Kenza through the real functions.
- C14.18: `yearend`: same company; January–November closed; December with its last entries posted, its statements imported and matched, its TVA return validated, its month checklist ticked, no drafts, so December closes on its own; the year checklist ready except one item; `demo_today = 2026-01-05`.
- C14.19: `make demo` first sets, over the `migrate` connection as `sync_owner`, the company `mode = 'demo'` and the scenario's first demo date (C5.4), then runs the steps. It can stop after any demo step and keep the result as a template database `sync_<scenario>_<step>` (`sync_june_0` before any demo step); the identity test starts each state from a copy of one.

## Tests

- [C14-1] reset from an empty machine ends with all tests green.
- [C14-2] in the demo data, no entry has maker = checker and every entry has a seal.
- [C14-3] every audit row caused by the loader has a session id, except its failed sign-ins (C14.16), which come before any session.
- [C14-4] `make demo` on a fresh database in `live` mode ends in demo mode with the four users signed in once each, none with `must_change_password`; `sync_june_5` holds May's validated return and nothing of demo step 6.
