# Read models and export log

Touches: `features/exports.md`, `features/reports.md`, `core/audit.md`

SQL: `core_read_models`, `core_views`, `core_export_checks`, `core_export_dates`, `core_read_fixes`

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
- C13.11: `core.trial_balance(date_from, date_to, with_drafts, upto_seal)`: caller books readers; both dates in one fiscal year (`SYNC-REP-01`); drafts with a seal → `SYNC-REP-05`.
- C13.12: `core.account_balance(account_no, date_from, date_to, upto_seal)`: caller books readers; it rolls the account up with its sub-accounts by number prefix.
- C13.13: `core.party_balance(party_id, as_of, upto_seal)`: caller books readers; one row per collective account.
- C13.14: Indexes: `core.entry_line (account_no)`, `(party_id)`, `(entry_id)`; `core.entry (entry_date)`, `(journal_code)`, `(fiscal_year_id, entry_date)`.

## C15 Export log and stamp

- C15.1: Before any file leaves, the browser calls `core.export_log(kind, params jsonb)`.
- C15.2: `core.export_log` checks the role against `core.export_role (kind, role)` (`SYNC-EXP-01`).
- C15.3: `core.export_log` checks the parameters: first, for every kind, a `date_from` after a `date_to` → `SYNC-REP-01`, before any fiscal year is read; then a period inside one fiscal year (`SYNC-REP-01`) in one of three forms: a `year_id` alone (the whole year; an unknown one → not found), `date_from` and `date_to` together with `date_from ≤ date_to`, or an `as_of` (from its year's start); a `year_id` given with dates or an `as_of` must hold them. One bound alone, or an `as_of` with a bound → `SYNC-REP-01`. `cpc` and `inventory_book` cover their whole year and a `bilan` starts on its year's first day; any other bound → `SYNC-REP-01`. `invoice`, `party_data`, `audit_extract` and `security_log` need no period (an `invoice` period, when given, is checked as above); `party_data`, `audit_extract` and `security_log` take no `year_id` and no `as_of` (`SYNC-REP-01`, decided before any fiscal year is read) and their dates are stamped as given (one alone, or both in order). No drafts (`SYNC-EXP-02`); an `invoice` export names its `invoice_id`, not blank once trimmed (`SYNC-EXP-04`); then the plugins' export checks (C15.12).
- C15.4: `core.export_log` writes one `export` audit row and one `core.export_log` row, and returns the stamp.
- C15.5: Stamp: export id, generated at (real time), user name and role, kind, period, `upto_seal` (last seal id now, 0 when no entry is sealed yet) and its hash, chain head.
- C15.6: The file is built only from data read with the stamp's `upto_seal` (C13.8), over the stamp's period.
- C15.7: The audit row stays even if no file is saved.
- C15.8: `core.export_log.copy_no`: 1 for the first export of an invoice, 2+ after; 2+ prints "Copy". The invoice id is compared trimmed and in lower case.
- C15.9: Export kinds: `trial_balance`, `general_ledger`, `journal`, `cpc`, `bilan`, `tva_return`, `aged_balance`, `bank_reconciliation`, `invoice`, `ledger_csv`, `inventory_book`, `party_data`, `audit_extract`, `security_log`.
- C15.10: `core.export_role` is seeded and read-only.
- C15.11: `core.export_log(kind, params jsonb)`: caller per `core.export_role`; returns the stamp.
- C15.12: Once the stamp's seal is taken, `core.export_log` runs every export check (stud 8, C16.20) with the kind, the parameters completed with the stamp's period (`year_id`, `date_from`, `date_to`) and that seal, before writing; a refusal leaves one refusal row and no export row (C11.13); a registered check whose function no longer exists stops the export with an error and nothing written.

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
- [C13-5] `core.trial_balance` with drafts and a seal → `SYNC-REP-05`; with one date missing → `SYNC-REP-01`.
- [C15-1] each export kind is refused for every role outside its row of the export matrix (F11.11–F11.22), and passes the role check for every role in it.
- [C15-2] the stamp's chain head equals the integrity check's head at that moment.
- [C15-3] one export call writes exactly one audit row with its parameters, whether or not a file is built.
- [C15-4] `trial_balance` with no dates, only one date (with or without a `year_id`), or an `as_of` with a `date_to` → refused (`SYNC-REP-01`); an `invoice` export without `invoice_id`, or with only spaces → refused (`SYNC-EXP-04`); a `security_log` with a `year_id`, known or unknown → the same `SYNC-REP-01`.
- [C15-5] the same invoice exported twice → copy 1, then 2; even when two sessions work on old snapshots, no two rows share a copy number.
- [C15-6] an export made before any entry is sealed stamps `upto_seal` 0; regenerating it after later validations shows no entries.
- [C15-7] one invoice exported with its id in lower case, in capitals, then with spaces → copies 1, 2, 3.
- [C15-8] an export whose dates or `as_of` lie outside its `year_id`, or reversed, → `SYNC-REP-01`; reversed dates on `party_data`, `audit_extract` and `security_log` → the same, one refusal row, no export row; an `as_of` in June gives a period ending in June; a `cpc` to June, an `inventory_book` of one quarter, or a `bilan` from April → `SYNC-REP-01`; an unknown `year_id` → not found.
- [C15-9] an export check that refuses → its code, one refusal row, no export row; it runs before the export row exists and receives the seal and period written in the stamp; a registered check whose function was dropped → an error and no export row.
- [C15-10] an entry sealed between the stamp's seal and the export check: the check still receives the stamp's seal, below the live head.
