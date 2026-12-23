# Exports

Touches: `core/read-models.md`

## F11 Exports

- F11.1: Engines: ExcelJS (Excel), @react-pdf/renderer (PDF), loaded only when an export starts; IBM Plex fonts embedded; full ledger as CSV.
- F11.2: Flow: kind and parameters → `core.export_log` → stamp → read data with the stamp's `upto_seal` → build → download `sync_<kind>_<period>_<export id>.<ext>` (an invoice: its number in place of the period). The first file asks for its engine, never the page (W.9).
- F11.3: Every PDF page footer: export id, generated at, by, period (but for an invoice), seal, chain head short form (its first 16 characters).
- F11.4: Every Excel file: a `Stamp` sheet and the same values in document properties.
- F11.5: Excel: amounts are numbers with a 2-decimal format; text from data is always written as text, never as a formula.
- F11.6: CSV: a cell starting with `=`, `+`, `-`, `@`, tab or carriage return is prefixed with `'`; fields are separated by `;`, amounts as the database writes them (`-1200.50`).
- F11.7: PDF limited to 5 000 lines; above, refused with the Excel/CSV suggestion (`SYNC-EXP-03`).
- F11.8: Invoice PDF carries: seller name, legal form, address, ICE, IF, RC, TP; customer name, address, ICE (professional); number and date; items with quantity, unit price, HT; TVA per rate; TTC; due date and payment terms; a credit note names the invoice it credits. A name in Arabic prints in Arabic, right to left, in every PDF.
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

## Tests

- [F11-1] every export kind calls `export_log` before reading data (network assertion).
- [F11-2] two files from the same stamp have identical figures, even with entries validated in between.
- [F11-3] a label `=1+1` (or `=HYPERLINK(...)`) stays text in Excel and in CSV.
- [F11-4] the invoice PDF contains every art. 145 mention.
- [F11-5] the Sysadmin can export only the security log.
- [F11-6] a PDF over 5 000 lines (e.g. a 50 000-line general ledger) → refused with the Excel/CSV suggestion.
- [F11-7] a 50 000-line general ledger exports to Excel and to CSV.
- [F11-8] a customer named in Arabic → a PDF with those letters, from a font that has them.
