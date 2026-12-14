# Reports

Touches: `core/read-models.md`, `features/close.md`

SQL: `rep` (to write)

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
- F7.11: The bilan's "Résultat net de l'exercice" = the CPC result of that year, before and after it closes (its result reaches 1181 only through the next year's AN, F8.12); the N−1 column likewise.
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
- F7.22: `rep.bilan_balanced(year_id)` → boolean, the balanced flag of F7.20 at the year's last day, official figures: caller books readers and `sync_close`, which calls it in the annual close (F8.7).

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
rep.layout
  code        text not null check (code in ('cpc','bilan_actif','bilan_passif'))
  version     int  not null
  valid_from  date not null
  pk (code, version)

rep.layout_line
  layout_code, layout_version, line_code text
  label        text not null                       -- official French
  parent_code  text null
  sort_order   int not null
  kind         text not null check (kind in ('heading','rubric','total'))
  formula      text null                           -- totals: '+A +B -C' over line codes
  pk (layout_code, layout_version, line_code)

rep.layout_map
  layout_code, layout_version
  account_prefix  text not null
  line_code       text not null
  column_kind     text not null default 'net' check (column_kind in ('gross','amort','net'))
  sign_rule       text not null default 'any' check (sign_rule in ('any','debit','credit','by_party'))
  alt_line_code   text null                        -- where an opposite-sign balance goes
  pk (layout_code, layout_version, account_prefix, column_kind)
```

## Error codes

Code · HTTP · message.

- SYNC-REP-01 · 422 · One fiscal year at a time
- SYNC-REP-02 · 409 · Bilan doesn't balance; see the unmapped accounts

## Tests

- [F7-1] trial balance: total debit = total credit, and closing debits = closing credits.
- [F7-2] every seeded postable account maps to exactly one rubric.
- [F7-3] the demo bilan balances, and its result line equals the CPC result.
- [F7-4] a customer with a credit balance appears in liabilities, not netted.
- [F7-5] a preview with drafts is labelled and its export is refused.
- [F7-6] the journal report lists entries in number order with no gap.
- [F7-7] the N−1 column equals the closed year's own figures.
- [F7-8] a range across two fiscal years → refused.
- [F7-9] the livre d'inventaire of a closed year equals its closing trial balance, bilan and CPC.
- [F7-10] a balance on a class 8 account → blocking alert naming the account; export → `SYNC-REP-02`.
- [F7-11] reports of a year whose opening entries are pending show the banner.
- [F7-12] a closed year's bilan still shows its result and balances; an annual close of a year whose bilan doesn't balance → `SYNC-CLO-01`.
