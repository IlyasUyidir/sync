# Month and year close

Touches: `features/bank.md`, `features/tva.md`, `features/reports.md`

SQL: `close` (to write)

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
- F8.20: `close.v_month_track(period_id)` and `close.v_year_track(year_id)`: one row per core blocker, plugin blocker and checklist item, with its state and a link.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
close.checklist_item
  code    text pk
  label   text not null
  scope   text not null check (scope in ('month','year'))
  active  bool not null default true

close.tick                                          -- append-only
  id              bigint generated always as identity pk
  item_code       text → close.checklist_item not null
  period_id       int → core.period null
  fiscal_year_id  int → core.fiscal_year null
  state           bool not null
  note            text null
  check ((period_id is null) <> (fiscal_year_id is null))
```

## Error codes

Code · HTTP · message.

- SYNC-CLO-01 · 409 · Year can't close: …
- SYNC-CLO-02 · 409 · Opening entries are not posted yet

## Tests

- [F8-1] each blocker is listed with its link, and the database refuses the close while any remains.
- [F8-2] tick, untick, tick → three rows; the state is the latest.
- [F8-3] annual close with an open month or a missing TVA return → refused.
- [F8-4] AN lines equal the closing balances of classes 1–5: per account, and per party on collective accounts (no account-level line there); the result is on 1181.
- [F8-5] a failure during the annual close leaves both years unchanged.
- [F8-6] after AN is posted, the new year's opening trial balance equals the closed year's closing bilan accounts.
- [F8-7] the aged balance is the same before and after the annual close.
- [F8-8] the new year's first month cannot close before AN is posted.
- [F8-9] a loss year → the 1181 line is on the debit side.
- [F8-10] a party whose lines net to 0 at year end gets no AN line; its open items still show through their original lines.
- [F8-11] `core.draft_create_system` builds a submitted AN draft with its lines; two calls at the same moment for the same year → one draft, the other is refused as already existing.
