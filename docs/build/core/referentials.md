# Accounts, parties, company, periods

Touches: `core/rules-engine.md`, `core/ledger.md`, `platform/migrations.md`, `features/tva.md`, `features/close.md`, `features/bank.md`, `features/exports.md`

SQL: `core_referentials`, `core_one_opening_journal`, `core_template_accounts`, `core_party_create`, `core_company_card`, `core_settings`

## C3 Chart of accounts

- C3.1: The CGNC chart is seeded (P3.5).
- C3.2: `accountant` and `finance_manager` add sub-accounts, edit labels (audited) and deactivate accounts.
- C3.3: An account number matches `^[1-8][0-9]{3,7}$` and is unique (`SYNC-REF-01`, `SYNC-REF-02`).
- C3.4: An account number never changes.
- C3.5: `parent` is set by trigger: the longest existing account number that is a prefix of the new one. Two accounts added at the same moment are placed one after the other, so each sees the other's number.
- C3.6: A number longer than 4 digits needs an existing parent (`SYNC-REF-10`).
- C3.7: A sub-account inherits `needs_party` from its parent.
- C3.8: `core.is_postable(number)` = active and has no sub-account.
- C3.9: Only postable accounts take lines (`SYNC-ECR-03`).
- C3.10: Every line on a collective account names a party (`SYNC-ECR-04`).
- C3.11: Reports roll accounts up by number prefix.
- C3.12: Deactivation is refused while the account has a non-zero balance in the open fiscal year, or is used by an active template line, or a journal default, which covers bank accounts (F5.1) (`SYNC-REF-04`). The balance is read after any posting in flight has committed.
- C3.13: A sub-account is refused under an account that a line of an active template uses as its fixed account (`SYNC-REF-11`, naming those templates), so the template keeps a postable account; the Finance manager retires them, adds the sub-account, then publishes them on it. A template publish and such a sub-account at the same moment are placed one after the other: publish first → the sub-account is refused; sub-account first → the publish gets `SYNC-ECR-03`.
- C3.14: `core.account_list()`: caller books readers; `core.account_create(number, label)` and `core.account_update(number, label, active)` (null: unchanged): callers `accountant`, `finance_manager`, as whom they run, so C3 refuses them as direct writes.

## C4 Parties

- C4.1: Party fields: kind (`customer`, `supplier`, `both`), name, professional yes/no, ICE, IF, RC, address, city, contact name, email, phone, payment terms in days, sector decree ref, active.
- C4.2: `core.ice_ok(ice)` = null, or 15 digits with `ice::numeric % 97 = 0`; used by `core.company` and `core.party`.
- C4.3: ICE with a wrong key → `SYNC-REF-09`.
- C4.4: A professional party needs an ICE (`SYNC-REF-03`).
- C4.5: ICE is unique among active parties; a duplicate is refused with a message naming the existing party.
- C4.6: A party without ICE is non-professional; its purchases give no TVA deduction (C6.39, F6.24); the UI shows a badge.
- C4.7: Payment terms default 60 days; 0–120 allowed; 121–180 only with `sector_decree_ref` set and not blank (`SYNC-REF-06`).
- C4.8: Deactivation is refused while `core.party_balance(party_id, core.today())` is non-zero on any collective account (`SYNC-REF-05`); a posting in flight is waited for first.
- C4.9: Every party edit is audited with before and after values.
- C4.10: For individuals, store only the fields invoicing needs.
- C4.11: `core.party_create(party jsonb)`: callers `accountant`, `finance_manager`; makes one party from its fields of C4.1, all texts or null: `kind` and `name` are required, no other key is taken, spaces around a value and inside the ICE are dropped, the payment days default as C4.7; with an ICE it is professional, without one it is not (C4.6). It runs as its caller, so the checks above refuse it as a direct write. Returns its id.
- C4.12: `core.party_list(search, all_of_them)`: caller books readers; the active parties, or all, whose name, city or ICE holds what is typed (`%` and `_` as themselves), by name, the first 200, with how many there are.
- C4.13: `core.party_update(id, party jsonb)`: callers `accountant`, `finance_manager`; changes the fields given, of C4.11's and `active`, the others stay; an ICE given or taken off decides whether the party is professional (C4.6). It runs as its caller, as C4.11.

## C5 Company, journals, fiscal years, periods

- C5.1: `core.company` has exactly one row (`id = 1`). The reference data migration creates it, named "My company"; the Finance manager fills in the profile (C5.3).
- C5.2: Company fields: name, legal form, address, city, ICE, IF, RC, TP, CNSS, capital, phone, email, `mode` (`live` or `demo`), `demo_today`.
- C5.3: `finance_manager` edits the company through `core.company_update(fields jsonb)` (audited), except `mode` and `demo_today`.
- C5.4: Only `sync_owner` writes `mode` and `demo_today` (column grants).
- C5.5: `demo_today` is set only when `mode = 'demo'` (`SYNC-REF-08`).
- C5.6: `core.company_ready_for_sales()` returns the missing company fields among ICE, IF, RC, address.
- C5.7: Seeded journals: `ACH` Purchases, `VTE` Sales, `BQ` Bank, `CAI` Cash, `OD` General, `AN` Opening (`system_only`).
- C5.8: Journal kinds: `purchases`, `sales`, `bank`, `cash`, `general`, `opening`; `opening` is `AN`'s alone (N.10): a second opening journal is refused, a unique index as backstop.
- C5.9: `finance_manager` creates journals (code matches `^[A-Z]{2,4}$`, never changes) and edits labels.
- C5.10: A journal of kind `bank` or `cash` has a default account; other kinds have none.
- C5.11: An entry in a bank or cash journal has at least one line on that journal's account or one of its sub-accounts (`SYNC-ECR-13`).
- C5.12: Only the `system` user writes drafts in journal `AN`.
- C5.13: `finance_manager` opens only the first fiscal year, with `core.fiscal_year_open(label, starts_on, ends_on)`; refused when any fiscal year exists, also when two calls arrive at the same moment (the second gets `SYNC-REF-02`).
- C5.14: Every later fiscal year is created by `close.year_close`, through `core.year_rollover` (F8.8, F8.9, F8.21).
- C5.15: A fiscal year lasts 1 to 24 months.
- C5.16: Fiscal years never overlap; a new year starts the day after the latest year ends (`SYNC-REF-07`).
- C5.17: At most one fiscal year is `open`.
- C5.18: Periods are calendar months cut at the fiscal year's edges (a year from 15/03 starts with 15/03–31/03 and ends with 01/03–14/03).
- C5.19: Periods of a year never overlap, lie inside the year and tile it with no gap (constraint trigger).
- C5.20: Opening a fiscal year creates all its periods, `open`.
- C5.21: `core.fiscal_year_open`: caller `finance_manager`; returns the year id.
- C5.22: `core.journal_create(code, label, kind, account_no)` and `core.journal_update(code, label, active)`: caller `finance_manager`.
- C5.23: `core.company_update(fields jsonb)`: caller `finance_manager`.
- C5.24: `core.company_card()`: caller books readers; the company's fields (C5.2) but `mode` and `demo_today`, for the head of a file (F11).

## Error codes

Code · HTTP · message.

- SYNC-REF-01 · 422 · Account number must be 4–8 digits, classes 1–8
- SYNC-REF-02 · 409 · Already exists
- SYNC-REF-03 · 422 · ICE must be 15 digits for a professional party
- SYNC-REF-04 · 409 · Account still has a balance of x, or is in use by y
- SYNC-REF-05 · 409 · Party still has a balance of x
- SYNC-REF-06 · 422 · Payment terms must be 0 to 120 days, or up to 180 with a sector decree
- SYNC-REF-07 · 409 · Fiscal years must follow each other without gap
- SYNC-REF-08 · 409 · Demo date only in demo mode
- SYNC-REF-09 · 422 · ICE key is wrong
- SYNC-REF-10 · 422 · Add the parent account of x first
- SYNC-REF-11 · 409 · Account x is in use by template y

## Tests

- [C3-1] `9123`, `612`, `61A1` → refused.
- [C3-2] duplicate number → refused.
- [C3-3] posting to a non-postable or inactive account → refused.
- [C3-4] a line on 3421 without a party → refused at submit.
- [C3-5] deactivating an account with a balance, or used by an active template → refused.
- [C3-6] a sub-account of 4481, once its template `PUR_ASSET` is retired, needs a party.
- [C3-7] adding 61251 under 6125, which has lines → allowed; old lines stay on 6125; the prefix-6125 total is unchanged; a new line on 6125 → refused.
- [C3-8] a deactivated account still appears in reports for ranges where it has lines.
- [C3-9] two accountants add 61261 and then 612611 at the same moment → 612611 has parent 61261, and 61261 is not postable; the same number added twice at once → the second gets `SYNC-REF-02`.
- [C3-10] a posting is validated while its account is being deactivated → the deactivation is refused with `SYNC-REF-04` (or, if it came first, the posting is refused with `SYNC-ECR-03`); the account never ends inactive with a balance.
- [C3-11] a template publish and the deactivation of its fixed account at the same moment: publish first → the deactivation waits and gets `SYNC-REF-04`; deactivation first → the publish waits and gets `SYNC-ECR-03`.
- [C3-12] after a purchase, 44111 → `SYNC-REF-11` naming `PUR_CREDIT, PUR_EXP, SUPP_PAY, SUPP_PAY_CASH`, and 34211 refused too; 4411 stays postable, a new purchase validates and the older one reverses; 44551 with `SALE` retired → refused naming `SALE_CREDIT`; with both retired → added.
- [C3-13] a template publish and a sub-account of its fixed account at the same moment: publish first → the sub-account waits and gets `SYNC-REF-11`; sub-account first → the publish waits and gets `SYNC-ECR-03`.
- [C3-14] the accounts listed; a sub-account added under 6125, which then takes no entry; its name and its state changed one at a time; a number taken, out of the chart or without a name, and the auditor → refused.
- [C4-1] professional party with a 14-digit ICE → refused.
- [C4-2] editing a party writes one audit row holding the old and new values.
- [C4-3] payment terms of 181 days → refused; 150 days without a sector decree → refused.
- [C4-4] deactivating a party with a balance → refused.
- [C4-5] a 15-digit ICE with a wrong key → refused.
- [C4-6] an ICE already used by an active party → refused; the message names that party.
- [C4-7] two parties with the same ICE added at the same moment → the second gets `SYNC-REF-02` naming the first; 150 days with a blank sector decree → refused.
- [C4-8] a party made in one call: its fields, its default days, one audit row; with an ICE typed in groups; without one, not professional; an ICE of 14 or 16 digits, a wrong key, one already used, 181 days, `ten` days, no name, an unknown kind or key → refused, nothing written; the auditor may not.
- [C4-9] `core.party_update` keeps what it is not given, and refuses as C4; an ICE taken off → not professional; the list by name, city and ICE, inactive ones when asked.
- [C4-10] a form open while a colleague saves another field → both kept: only what was typed is sent.
- [C5-1] opening a 12-month year creates 12 open periods.
- [C5-2] a second open year (2026 while 2025 is open) → refused.
- [C5-3] an overlapping year → refused.
- [C5-4] an entry in `BQ` without a line on its account → refused.
- [C5-5] setting a demo date while the company is in live mode → refused.
- [C5-6] a year starting 15/03 gets a first period 15/03–31/03 and a last one ending 14/03; two overlapping periods → refused.
- [C5-7] a first year of 18 months → allowed, with calendar-month periods; 25 months → refused.
- [C5-8] `fiscal_year_open` when a fiscal year already exists → refused.
- [C5-9] after the migrations `core.company` has its one row, counted in the seed audit row; the Finance manager renames it.
- [C5-10] a second journal of kind `opening` → refused, by the function and by the index; a second general journal → accepted.
