# Reports

Touches: `core/read-models.md`, `core/ledger.md`, `features/close.md`

SQL: `rep`, `rep_fixes`, `rep_layout_rules`

## F7 Reports

- F7.1: Reports use C13; official = validated entries only. "Preview with drafts" adds the live drafts (draft, submitted, rejected, the AN draft included), is labelled "Preview — not official" and is never exported; its totals may differ from the official ones.
- F7.2: One fiscal year at a time: a `year_id` alone (the whole year), or `date_from` and `date_to` together inside one year (inside the `year_id` when one is named), bounds inclusive, `date_from ≤ date_to`; one bound alone, a date outside the year named, reversed bounds, or a range across two years → `SYNC-REP-01`; an unknown year → not found (G6.1). The bilan and the mapping gaps take a `year_id` and an `as_of` inside it instead (F7.20, F7.21).
- F7.3: Trial balance: level class, 2, 3 or 4 digits, or full; full = the exact accounts with lines in the year up to `date_to` (old parents and inactive accounts included); a shorter level groups those exact rows by number prefix, each counted once; opening (from the year's start), debit, credit, closing; one total row.
- F7.4: General ledger: the exact accounts from `account_from` to `account_to` inclusive, sub-accounts of `account_to` included; per account a running balance that starts from its balance in that year before `date_from` and adds debit − credit in (entry date, entry id, line number) order; each line carries its entry id and ref.
- F7.5: Journal report: one journal, a date range; the entries dated in it in number order with their own numbers; totals. Over a whole year the numbers have no gap (C8.22).
- F7.6: Livre d'inventaire (`inventory_book`): for a closed year only, the closing balance of every account with a line in the year, the bilan and the CPC, all read at one seal at or after the year's last sealed entry.
- F7.7: CPC and bilan use the CGNC normal-model layouts in `rep.layout`, `rep.layout_line`, `rep.layout_map`, seeded by migration; the app has no write grant on them. A layout version applies from its `valid_from`; each column uses the latest version valid on its own date (greatest `valid_from`, then version): N at its date, N−1 at its year end.
- F7.8: An account maps by its longest prefix in `rep.layout_map`; a sub-account inherits its parent's rubric. A map row names the line for a debit balance and the line for a credit balance (the same for most accounts) and the column: `gross`, `amort` or `net`. Both lines are rubrics of the row's own layout version, never totals; the database refuses a row that names a total and a mapped rubric turned into a total. Prefixes are CGNC accounts only: an account the CGNC does not have (3945) has no rubric and is a gap (F7.13).
- F7.9: Balances are placed by sign per exact account, and per party on collective accounts (`needs_party`), before any netting: a customer in credit goes to customer advances in liabilities; a supplier account of 341 in credit goes to suppliers in liabilities, like 441; a bank account in credit goes to treasury liabilities.
- F7.10: Bilan assets show gross, amort (depreciation and provisions, a credit balance counted as a positive deduction) and net = gross − amort. Amounts on an asset line or a charge are debit − credit; on a liability line or a product, credit − debit.
- F7.11: The bilan's "Résultat net de l'exercice" = the classes 6–7 credit − debit from the year's start through the bilan's date, at the same seal; at the year end it equals the CPC result, before and after the year closes (the result reaches 1181 only through the next year's AN, F8.12). The N−1 column likewise.
- F7.12: N−1 column: the closed year that ends the day before N starts, at its year end, at the same seal; null for a first year; lines matched by code, a line only in N−1's version kept.
- F7.13: A bilan is valid when both grand totals exist and agree and no balance group is unmapped: an exact account, or account and party (F7.9), with a balance and no rubric, classes 8 and 9 and 1191/1199 included (F7.24). An invalid bilan gives a blocking alert listing the gaps, then the grand totals its layout lacks, or else the difference between them when there is no gap (never a difference computed without a total), and its export is refused (`SYNC-REP-02`) with the same list or difference, every amount in full (F7.26).
- F7.14: While opening entries are pending (F7.25): banner "Opening entries not posted yet"; figures shown as posted; exports allowed, with the same banner.
- F7.15: `with_drafts` is for screens only: with a seal → `SYNC-REP-05`; `core.export_log` refuses any parameter set with drafts (`SYNC-EXP-02`).
- F7.16: `rep.trial_balance(year_id, date_from, date_to, level, with_drafts, upto_seal)`: caller books readers.
- F7.17: `rep.general_ledger(account_from, account_to, date_from, date_to, upto_seal)`: caller books readers.
- F7.18: `rep.journal_report(journal, date_from, date_to, upto_seal)`: caller books readers.
- F7.19: `rep.cpc(year_id, upto_seal)`: caller books readers; lines, N and N−1, over whole years, with totals XIV (products I + IV + VIII), XV (charges II + V + IX + XII) and XVI (XIV − XV, equal to XIII). N is the year's total; its split into the year's own operations and those of earlier years is not shown (the entries do not record it).
- F7.20: `rep.bilan(year_id, as_of, upto_seal)`: caller books readers; lines (gross, amort, net), N and N−1; with the valid flag (F7.13) and the pending flag (F7.25), read in one snapshot with the amounts.
- F7.21: `rep.mapping_gaps(year_id, as_of, upto_seal)` (as_of defaults to the year end): caller books readers; the unmapped balance groups (account, party, balance).
- F7.22: `rep.bilan_balanced(year_id)` → boolean: F7.13's validity at the year's last day, official figures, no seal, whatever the year's status: caller books readers and `sync_close`, which calls it in the annual close (F8.7); it runs as `sync_rep`.
- F7.23: Export check (stud 8, C16.20) of `cpc`, `bilan` and `inventory_book`, at the stamp's seal and period (C15.12): a layout valid on the period's last day (`SYNC-REP-03`); a valid bilan on that day (`SYNC-REP-02`); for `inventory_book` a closed year with no entry sealed above the stamp's seal (`SYNC-REP-04`).
- F7.24: 1191 and 1199 have no rubric: the computed result line is the bilan's only result.
- F7.25: Opening entries are pending for a year at a seal when no AN entry of that year is visible at that seal and either a live AN draft is dated the year's first day or an AN entry is sealed above it. A year that never needed one (a first year, or nothing to carry) is never pending.
- F7.26: Report amounts are numeric with 2 decimals; totals are not bounded by the line amount limit (G1.1).
- F7.27: The bilan's liabilities show "Capital appelé" (capital less the uncalled part) and "dont versé" (called capital less the called unpaid part on 3462), outside the equity total; its conversion differences show their details: assets 271 "Diminution des créances immobilisées", 272 "Augmentation des dettes de financement"; liabilities 171 "Augmentation des créances immobilisées", 172 "Diminution des dettes de financement". Provisions on financial fixed assets reduce their own line: 2941 loans, 2948 other receivables, 2951 participations, 2958 other securities.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
rep.layout
  code        text not null check (code in ('cpc','bilan'))
  version     int  not null
  valid_from  date not null
  pk (code, version)

rep.layout_line
  layout_code, layout_version, line_code text
  side         text not null check (side in ('actif','passif','charge','produit','result'))
  label        text not null                       -- official French
  sort_order   int not null
  kind         text not null check (kind in ('rubric','total'))
  formula      text null                           -- totals: '+A +B -C' over line codes
  pk (layout_code, layout_version, line_code)

rep.layout_map
  layout_code, layout_version
  account_prefix  text not null
  debit_line      text not null                    -- where a debit balance goes
  credit_line     text not null                    -- where a credit balance goes
  column_kind     text not null default 'net' check (column_kind in ('gross','amort','net'))
  line_kind       text not null generated always as ('rubric') stored   -- both lines → (line_code, kind) of layout_line
  pk (layout_code, layout_version, account_prefix)
```

## Error codes

Code · HTTP · message.

- SYNC-REP-01 · 422 · One fiscal year at a time
- SYNC-REP-02 · 409 · Bilan doesn't balance; see the mapping gaps
- SYNC-REP-03 · 409 · Choose a period with a statement layout
- SYNC-REP-04 · 409 · Close the year before exporting the inventory book
- SYNC-REP-05 · 422 · Remove the seal cutoff to preview live drafts

## Tests

- [F7-1] trial balance: February 5161 gives (100, 0, 30, 70), one total row, debits = credits; levels group exact rows once; two 600 000 000 000,00 entries total 1 200 000 000 000,00.
- [F7-2] every seeded postable account of classes 1–7 but 1191/1199 maps to exactly one rubric, its debit line and credit line on the side their signs belong to; every layout has both grand totals and its formulas name lines of their own layout; 3945 has no rubric; a map row naming a total, or a mapped rubric turned into a total, is refused.
- [F7-3] the bilan of a small year gives exact figures and balances; its result line equals the CPC result at the year end, and the result through June at a June date; the CPC's XIV, XV and XVI are 100, 60 and 40.
- [F7-4] on 3421, customer A D 120 and customer B C 70 → 120 in assets and 70 in liabilities; a supplier in debit → assets; an overdrawn bank → liabilities; 3411 in credit 70 → suppliers 70, other creditors 0.
- [F7-5] a preview with a draft shows its amounts and is labelled; with a seal → `SYNC-REP-05`; its export → `SYNC-EXP-02`.
- [F7-6] the journal report over a year has no gap; January alone gives its own numbers 1 and 3 in order, totals 40.
- [F7-7] the N−1 column equals the closed year's own figures at its year end; a first year has none.
- [F7-8] a range across two years, a date outside the year named, reversed dates, or one bound alone with or without a year → `SYNC-REP-01`; a year alone gives the whole year; an unknown year → not found.
- [F7-9] the livre d'inventaire of a closed year equals its closing trial balance (old parent included), bilan and CPC at one seal.
- [F7-10] a class 8 balance, and an unmapped 3421 with D 120 and C 120 on two customers → both listed as gaps though totals agree; bilan export → `SYNC-REP-02`, one refusal row, no export row.
- [F7-11] the pending flag: none for a first year or after a rollover with nothing to carry; set while the AN draft is live and at a seal below its posting; cleared once posted.
- [F7-12] a closed year's bilan still shows its result and balances; an annual close of a year with an unmapped balance → `SYNC-CLO-01`, nothing rolled.
- [F7-13] buildings D 1000 with depreciation C 200 → (1000, 200, 800); a receivable of 120 with a provision of 20 from 6196 → (120, 20, 100); provisions from 6392 on the seeded 2941, 2948, 2951 and 2958 each reduce their own line.
- [F7-14] the general ledger of 5161 from 100: C 30 then D 10 on one day → 70 then 80, in entry id order; another account starts from its own balance.
- [F7-15] at seal 0, 40 and 41 the trial balance, ledger, journal, bilan and CPC show only the entries sealed at or below it.
- [F7-16] exports: an inventory book of an open year → `SYNC-REP-04`; a CPC before a CPC layout, the bilan's still valid → `SYNC-REP-03`; a CPC with an unmapped charge → `SYNC-REP-02`; of all roles, `rep.bilan_balanced` runs for `sync_close` and the books readers only.
- [F7-17] a change committed while a live bilan is read between its valid flag and its lines: the flag and the totals come from one snapshot.
- [F7-18] an entry sealed in the year and the year closed between an inventory book's stamp and its check → `SYNC-REP-04`, no export row.
- [F7-19] a bilan layout without P_TG → the export refusal names it and no difference; without both → not valid, not exported, both named; totals that differ with no gap → the export refusal names the difference.
- [F7-20] a gap of 1 200 000 000 000,00 → the export refusal shows it in full.
- [F7-21] capital 1 000 with 300 uncalled and 100 called unpaid → capital appelé 700, dont versé 600, equity 700; conversion differences on the seeded 2710, 2720, 1710 and 1720 each on their own line.
