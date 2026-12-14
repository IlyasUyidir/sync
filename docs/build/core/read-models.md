# Read models and export log

Touches: `features/exports.md`, `features/reports.md`, `core/audit.md`

SQL: `core_read_models`, `core_views`, `core_export_checks`

## C13 Read models

- C13.1: `core.v_ledger_line`: validated lines with entry ref, date, journal, label, party name, tax code, maker, checker, `is_reversed`, `is_reversal`, `entry_id`, `seal_id`.
- C13.2: `core.v_entry`: entries with totals, status (`validated` or `reversed`), `reversed_by_ref`, sealed flag.
- C13.3: `core.v_draft`: drafts with totals, difference, maker name, `problems[]` (core checks only).
- C13.4: `core.v_account_tree`: accounts with parent, `is_postable`, `has_lines`.
- C13.5: `core.v_period_status`: periods with live drafts count and close-check blockers.
- C13.6: Balances by account and by (account, party) for a date range; opening balance from the start of the fiscal year.
- C13.7: Trial balance for a date range: per account opening, debit, credit, closing; totals.
- C13.8: Every report function takes an optional `upto_seal`: only entries whose seal id ≤ it count (a close predicate such as `rep.bilan_balanced` reads live figures). GUARD: pin by seal id, not entry id; seal order = commit order, entry ids are not.
- C13.9: Official figures use validated entries only; "Preview with drafts" exists, is always labelled and is never exported.
- C13.10: Trial balance for a fiscal year of 50 000 lines returns in under 1 second on the M1 laptop.
- C13.11: `core.trial_balance(date_from, date_to, with_drafts, upto_seal)`: caller books readers.
- C13.12: `core.account_balance(account_no, date_from, date_to, upto_seal)`: caller books readers; it rolls the account up with its sub-accounts by number prefix.
- C13.13: `core.party_balance(party_id, as_of, upto_seal)`: caller books readers; one row per collective account.
- C13.14: Indexes: `core.entry_line (account_no)`, `(party_id)`, `(entry_id)`; `core.entry (entry_date)`, `(journal_code)`, `(fiscal_year_id, entry_date)`.

## C15 Export log and stamp

- C15.1: Before any file leaves, the browser calls `core.export_log(kind, params jsonb)`.
- C15.2: `core.export_log` checks the role against `core.export_role (kind, role)` (`SYNC-EXP-01`).
- C15.3: `core.export_log` checks the parameters: a period inside one fiscal year (`SYNC-REP-01`; not asked of `invoice`, `party_data`, `audit_extract`, `security_log`): a `year_id` (an unknown one → not found), dates `date_from ≤ date_to`, or an `as_of`; dates given with a `year_id` must lie in it, and an `as_of` ends the period before the year end does; no drafts (`SYNC-EXP-02`); an `invoice` export names its `invoice_id` (`SYNC-EXP-04`); then the plugins' export checks (C15.12).
- C15.4: `core.export_log` writes one `export` audit row and one `core.export_log` row, and returns the stamp.
- C15.5: Stamp: export id, generated at (real time), user name and role, kind, period, `upto_seal` (last seal id now, 0 when no entry is sealed yet) and its hash, chain head.
- C15.6: The file is built only from data read with the stamp's `upto_seal` (C13.8).
- C15.7: The audit row stays even if no file is saved.
- C15.8: `core.export_log.copy_no`: 1 for the first export of an invoice, 2+ after; 2+ prints "Copy". The invoice id is compared trimmed and in lower case.
- C15.9: Export kinds: `trial_balance`, `general_ledger`, `journal`, `cpc`, `bilan`, `tva_return`, `aged_balance`, `bank_reconciliation`, `invoice`, `ledger_csv`, `inventory_book`, `party_data`, `audit_extract`, `security_log`.
- C15.10: `core.export_role` is seeded and read-only.
- C15.11: `core.export_log(kind, params jsonb)`: caller per `core.export_role`; returns the stamp.
- C15.12: Once the stamp's seal is taken, `core.export_log` runs every export check (stud 8, C16.20) with the kind, the parameters and that seal, before writing; a refusal leaves one refusal row and no export row (C11.13).

## Error codes

Code · HTTP · message.

- SYNC-EXP-01 · 403 · Your role can't export this
- SYNC-EXP-02 · 422 · Exports use official figures only (no drafts)
- SYNC-EXP-03 · 422 · Too many lines for PDF; use Excel or CSV
- SYNC-EXP-04 · 422 · Name the invoice to export

## Tests

- [C13-1] on demo data, total debit = total credit.
- [C13-2] C13.10 is met: trial balance for a fiscal year of 50 000 lines in under 1 second.
- [C13-3] a report with `upto_seal = N` ignores entries sealed above N, including an entry with a lower id that committed after the pin.
- [C13-4] the views: an entry and its reversal show as `reversed` / `is_reversal` with the refs and names of maker and checker; a draft shows its totals, difference and core problems; an account with a sub-account is not postable; an open month shows its live drafts and plugin blockers; the Sysadmin reads none of them.
- [C15-1] each export kind is refused for every role outside its row of the export matrix (F11.11–F11.22).
- [C15-2] the stamp's chain head equals the integrity check's head at that moment.
- [C15-3] one export call writes exactly one audit row with its parameters, whether or not a file is built.
- [C15-4] `trial_balance` with no dates, or only one date, → refused (`SYNC-REP-01`); an `invoice` export without `invoice_id` → refused (`SYNC-EXP-04`).
- [C15-5] the same invoice exported twice → copy 1, then 2; even when two sessions work on old snapshots, no two rows share a copy number.
- [C15-6] an export made before any entry is sealed stamps `upto_seal` 0; regenerating it after later validations shows no entries.
- [C15-7] one invoice exported with its id in lower case, in capitals, then with spaces → copies 1, 2, 3.
- [C15-8] an export whose dates lie outside its `year_id`, or reversed, → `SYNC-REP-01`; an `as_of` in June gives a period ending in June; an unknown `year_id` → not found.
- [C15-9] an export check that refuses → its code, one refusal row, no export row; it receives the seal written in the stamp.
