# TVA returns

Touches: `features/invoices.md`, `features/exports.md`

SQL: `tva` (to write)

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
- F6.58: `tva.v_return`: figures by section and code, credit carried in, TVA due or new credit, status, deadline, `late`.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
tva.setting                                        -- append-only
  valid_from   date pk check (extract(day from valid_from) = 1)
  regime       text not null check (regime in ('encaissements','debits'))
  periodicity  text not null check (periodicity in ('monthly','quarterly'))
  option_declared_on date null                     -- date the débits option was declared to the DGI
  check (regime = 'encaissements' or option_declared_on is not null)

tva.deadline_rule                                  -- append-only
  valid_from    date pk
  months_after  smallint not null default 1
  day_of_month  smallint null                      -- null = last day of that month

tva.cash_limit                                     -- append-only, CGI art. 106-II
  valid_from  date pk
  per_day     numeric(14,2) not null               -- 5 000,00 TTC per supplier
  per_month   numeric(14,2) not null               -- 50 000,00 TTC per supplier
  over_limit  text not null default 'whole' check (over_limit in ('whole','excess'))
                                                   -- whole: all TVA of an over-limit payment is lost
                                                   -- excess: only the share above the limit

tva.nondeductible_prefix                           -- CGI art. 106-I exclusions, data
  account_prefix  text pk                          -- e.g. 6143 (missions, réceptions)
  valid_from      date not null
  label           text not null

tva.account_role
  account_no  text pk → core.account
  role        text not null check (role in
              ('collected','deductible_goods','deductible_assets','due','credit'))

tva.return
  id                  uuid pk default gen_random_uuid()
  period_from         date not null
  period_to           date not null
  draft_id            uuid → core.draft_entry not null unique   -- the settlement draft

tva.return_item                                    -- append-only, written at validation
  id             bigint generated always as identity pk
  return_id      uuid → tva.return not null
  source         text not null check (source in ('line','allocation'))
  entry_line_id  bigint → core.entry_line null
  allocation_id  bigint → inv.allocation null
  section        text not null check (section in
                 ('collected','exempt_with_deduction','exempt_without_deduction','export',
                  'suspension','deductible_goods','deductible_assets'))
                 -- out_of_scope codes make no item
  tax_code       text not null
  item_date      date not null
  base           numeric(14,2) not null
  tax            numeric(14,2) not null
  refused_tax    numeric(14,2) not null default 0  -- over the cash limit
  late           bool not null default false
  check ((source = 'line') = (entry_line_id is not null and allocation_id is null))
unique index on (entry_line_id, section) where entry_line_id is not null
unique index on (allocation_id, section, tax_code) where allocation_id is not null

tva.lock                                           -- append-only
  return_id    uuid pk → tva.return
  period_from  date not null
  period_to    date not null

tva.filing                                         -- append-only: the return as filed with the DGI
  return_id    uuid pk → tva.return
  filed_on     date not null
  receipt_ref  text not null                       -- SIMPL acknowledgement number
  check (filed_on <= core.today())
```

## Error codes

Code · HTTP · message.

- SYNC-TVA-01 · 409 · TVA for period x is filed; date it in the current period
- SYNC-TVA-02 · 422 · TVA line needs a TVA code
- SYNC-TVA-03 · 409 · TVA figures changed since prepared; refresh the return
- SYNC-TVA-04 · 409 · A return for this period already exists (x)
- SYNC-TVA-05 · 422 · Setting changes apply from a future month start (periodicity: a year start)
- SYNC-TVA-06 · 422 · Sales reached 1 000 000 MAD last year: returns must be monthly
- SYNC-TVA-07 · 409 · Record the filing first (date and receipt)

## Tests

- [F6-1] `debits`: June tax lines on 4455 make the June collected figure, by code.
- [F6-2] encaissements: a June invoice paid on 3 July is in the July return, pro-rata.
- [F6-3] deduction falls in the month of payment, in both regimes.
- [F6-4] a supplier without ICE gives no deduction.
- [F6-5] cash payments of 7 000 MAD TTC in a day to one supplier, `over_limit = whole` → all their TVA lost and listed, `TVA_NONDED` proposed.
- [F6-6] a carried credit reduces the TVA due; a negative net becomes a new credit.
- [F6-7] after validation, a TVA line dated in the period → refused.
- [F6-8] an item in a validated return is never offered again.
- [F6-9] a June payment matched in July after June is validated → in July's return, labelled `late`.
- [F6-10] figures changed between prepare and validate → validation refused.
- [F6-11] advance 12 000 TTC at T20 in May, invoice 30 000 TTC in June, balance paid in July → May tax 2 000, July tax 3 000, total 5 000; nothing counted twice.
- [F6-12] the deadline is the last day of the month after the period; `late` if not filed by it.
- [F6-13] the month close is blocked until the period's return is validated; filing is not required to close.
- [F6-14] the settlement entry balances and its 4456 line equals the TVA due.
- [F6-15] a deductible item more than 12 months after its payment month → `expired`, not counted.
- [F6-16] after a regime change no invoice's TVA is counted twice.
- [F6-17] quarterly periodicity with last year's sales ≥ 1 000 000 MAD → refused.
- [F6-18] an item on an account excluded by 106-I gives no deduction.
- [F6-19] preparing the current month before it ends → refused.
- [F6-20] an unmatched customer payment in the period is listed as a warning when preparing.
- [F6-21] the return export includes the relevé des déductions, one row per deductible item.
- [F6-22] export, exempt-with-deduction and suspension sales appear in their own sections.
- [F6-23] a deductible item paid by an entry with no payment record is `no_evidence` and not counted; after `payment_evidence_add` it counts in the next return.
- [F6-24] a match undone after its return was validated → a negative item in the next return.
- [F6-25] `debits`: a June invoice posted in July (June closed) → in the July return.
- [F6-26] the 7 000 MAD cash case with `over_limit = excess` → lost tax = tax × 2 000 / 7 000.
