# Month and year close

Touches: `features/bank.md`, `features/tva.md`, `features/reports.md`, `features/invoices.md`, `core/ledger.md`, `core/drafts.md`, `core/referentials.md`, `core/audit.md`, `platform/frontend.md`

SQL: `close`, `core_year_close`, `close_fixes`, `close_screen`, `close_settings`, `close_opening`

## F8 Close

- F8.1: Month checklist: no live drafts dated in the period (core); earlier periods closed (core); bank covered and matched (F5.26); TVA return validated when due (F6.50); manual items.
- F8.2: Manual items are rows of `close.checklist_item (code, label, scope month|year, active)`, created and edited in place by `finance_manager` with `close.item_set(code, label, scope, active)`, audited before and after, a refusal recorded as for any rule change (C11.13); an item with ticks keeps its scope (`SYNC-CLO-03`); an edit applies to open months and years only, a closed one's result being final (F8.18, F8.27).
- F8.3: Seeded items: "Cash counted", "Payroll booked" (month); "Stock counted", "Depreciation booked", "Corporate tax booked" (year).
- F8.4: `accountant` or `finance_manager` ticks or unticks an item with `close.tick_set(item_code, target_id, state, note)`, `target_id` being the period of a month item or the fiscal year of a year item; each call adds a `close.tick` row with the target of the item's scope only; audited (actor, target, state, note).
- F8.5: Close check `checklist`: every active month item's latest tick for the period (greatest tick id for that item and period) is true; an item with no tick, or whose latest is false, blocks. A closed period has no `checklist` blocker: its result was final when it closed.
- F8.6: Each blocker links to the screen that fixes it (F8.20).
- F8.7: Annual close (`close.year_close(year_id)`, `finance_manager`) is allowed only when every period of the year is closed, no live draft is dated in the year, every close check passes again for every period of the year (so a bank line unmatched or a TVA return made due after its month closed blocks), the bilan balances (no account outside classes 1–7 has a closing balance, and, once `rep` exists, `rep.bilan_balanced(year_id)`), every active year item's latest tick for the year is true, and the opening entries can be built and validated (F8.22–F8.24); otherwise `SYNC-CLO-01`, listing the blockers of the first stage that fails: open months and drafts together, then the checks, the bilan and the year items together, then the opening entries.
- F8.8: Annual close, one transaction, step 1: `core.year_rollover(year_id)` locks the year row as period close and reopen do (C10.10), checks its periods and drafts under that lock, and closes the year; every other check of F8.7 runs after it, under that lock, and the audit rows of the close come last, once every check holds its locks.
- F8.9: Step 2: the same function creates and opens the next year (F8.21) with its periods (C5.18, C5.20), and returns its id.
- F8.10: Step 3: `core.draft_create_system(year_id)` builds and submits the AN draft as `system`: journal `AN`, dated the new year's first day; a `close.rollover` row records the two years and the number of AN lines.
- F8.11: AN lines: from the closed year's posted lines, grouped by exact account (classes 1–5) and, on collective accounts, by party, the zero groups left out; one line per group; collective accounts never get an account-level line. `rep.trial_balance` is for comparison only.
- F8.12: AN result line: classes 6–7 result on 1181 "Résultats nets en instance d'affectation" (debit side for a loss), always a line of its own, even when 1181 already has a balance; no line for a zero result.
- F8.13: `core.draft_create_system` takes no lines from any caller, builds only from the closed year, journal `AN` only, at most one live AN draft per year and none once an AN entry is posted, checked again after waiting for a live AN draft; caller `sync_close` only.
- F8.14: `finance_manager` validates the AN draft (maker = `system`).
- F8.15: A rejected AN draft is rebuilt by `close.an_rebuild(year_id)` (`finance_manager`, `year_id` = the closed year): refused unless the successor has a rejected AN draft (`SYNC-ECR-10`, also for a year that has no annual close); `core.draft_create_system` discards it and builds a new one in one transaction, so a failure leaves it rejected; a rebuild that would make no line is refused (`SYNC-ECR-02`).
- F8.16: Before the year closes, drafts dated in the next year can be saved; they are submitted once that year is open (`SYNC-ECR-07` until then, for a date on or before today; a later date gets `SYNC-ECR-08` first). A reversal requested then is such a draft.
- F8.17: Close check `an_posted`: the first period of a year opened by `close.year_close` cannot close before its AN entry is posted, unless its AN had no line (blocker message code `SYNC-CLO-02`). While the AN draft is live, core's `SYNC-PER-01` comes first; the check's message reaches `core.period_close` as `SYNC-PER-05`.
- F8.18: A closed year never reopens.
- F8.19: Result allocation after the shareholders' meeting is an ordinary accountant draft (1181 → reserves, retained earnings, dividends); the successor's year tracker shows a reminder while 1181 has a balance, which blocks nothing.
- F8.20: `close.month_track(period_id)` and `close.year_track(year_id)`: caller books readers; one row per core condition, per close check message (one passing row for a check with none) and per applicable checklist item, with its check code, state, message and a link derived from the code; a failed item shows once, as an item row; a closed month or year shows no item rows, its checklist being final; a check's null message reads as its label.
- F8.21: The next year starts the day after the closed year ends and ends the same day a year later, a month's last day staying its month's last day (a year ending 28/02/2023 → the next ends 29/02/2024); its label is the start's year when it starts on 1 January, else `YYYY/YY` of its start and end years, with `-2`, `-3`… added while the label is taken.
- F8.22: An account that has become a parent carries its balance onto its lowest-numbered postable sub-account (rolled up by prefix, C3.11, the figures are the same); the result line likewise when 1181 has sub-accounts. Groups carried onto one account and party add up, and a sum of 0 carries nothing. A group with no postable account to carry it refuses.
- F8.23: When every AN group, the result included, is zero, no AN draft is made; `an_posted` is then satisfied.
- F8.24: Before the AN draft is kept, the builder runs on it the core checks of validation that do not depend on the date (C8.9, C8.10) and the line limit (C7.7, naming the number of lines needed); any failure refuses the year close or the rebuild with its own message.
- F8.25: Ticks only on an active item (`SYNC-CLO-04`) of an open target: an open period of an open year, or an open year (`SYNC-CLO-04`).
- F8.26: Concurrency: a tick or untick takes the item list shared, then a transaction lock on its target; the `checklist` check and the year item check take it too, after a shared lock on the item list, which `close.item_set` takes exclusive. A tick that waited reads its target again.
- F8.27: A reopened period keeps its ticks: the latest tick still decides.
- F8.28: The Close screen, for the books readers: the months of one fiscal year on a line, the closed ones joined, then the year itself; the oldest open month is opened first, any other month or the year on a click. `close.screen(period_id, year_id)`: callers books readers, with their own rights; the month (or the year, `year_id` given), its rows of F8.20 grouped by check with their messages, the opening entries of a closed year; no such period or year → not found. "Month has ended", "Earlier months closed" and "Opening entries posted" show only while they fail. The count is of the checks shown.
- F8.29: What a check compares, for a month (`close.month_figures(starts_on, ends_on)`): the debits written in it, live drafts included, and those stamped; the bank statements on its last day (today while it runs) and the books with what is on its way to the bank (F5.25); the TVA of the return whose period ends in it, less a new credit, and what of it is declared (validated or later). A return not prepared yet shows its deadline and the days left, orange from 7 days before.
- F8.30: The actions: a row leads to the screen that settles it, the oldest month still open included; an item is ticked or unticked in place (F8.4) by the roles it allows, and says who ticked it. "Close" (`core.period_close`), for a `finance_manager`, once every check shown passes; then the shutter comes down and the month stays in view; "Reopen" (`core.period_reopen`) with its reason. "Close" on the year asks again before `close.year_close`: a year never reopens (F8.18).
- F8.31: A closed year shows its opening entries (F8.10): waiting for their stamp, posted (the Journal then opens the entry), or sent back with the reason and "Build them again" (F8.15) for a `finance_manager`; none when every balance is zero (F8.23).
- F8.32: `close.settings()`: caller `finance_manager`; the checklist items, those not asked any more last. A new item takes its code from its name.

## Error codes

Code · HTTP · message.

- SYNC-CLO-01 · 409 · Year can't close: …
- SYNC-CLO-02 · 409 · Opening entries are not posted yet
- SYNC-CLO-03 · 409 · An item with ticks keeps its scope
- SYNC-CLO-04 · 409 · Tick only an active item of an open month or year

## Tests

- [F8-1] each blocker is listed with its link, and the database refuses the close while any remains: a bank line unmatched after December closed, a year item not ticked.
- [F8-2] tick, untick, tick → three rows, the state is the latest; one audit row each with actor, target, state and note; an auditor's tick and an accountant's item change are refused; a manager's item change is audited.
- [F8-3] annual close with an open month, or a draft saved in a closed month → refused; a year of January and February 2023, both closed before the first return, January then prepared as a nil return → refused naming February; February prepared nil → accepted, the next year ending 29/02/2024.
- [F8-4] AN lines equal the closing balances of classes 1–5: per account, and per party on collective accounts (no account-level line there); with D 5161 70, C 1181 100 and D 6111 30 the lines are exactly D 5161 70, C 1181 100, D 1181 30, totals 100 and 100; a zero result gives no result line.
- [F8-5] a refusal after the AN is built leaves years, periods, drafts and lines unchanged, returns `SYNC-CLO-01`, writes one refusal row and no other audit row.
- [F8-6] the posted AN lines equal the final balances of classes 1–5 plus the result on 1181, and their debits equal their credits.
- [F8-7] the aged balance at 01/01/2026 is the same before the annual close and after the AN is validated, the invoice counted once.
- [F8-8] the new year's first month cannot close while its AN draft is live (`SYNC-PER-01`); its tracker shows the `an_posted` row with `SYNC-CLO-02`.
- [F8-9] a loss year → the 1181 line is on the debit side.
- [F8-10] a party whose lines on one account net to 0 gets no AN line there; a party with D 3421 120 and C 4421 120 gets both lines; two parties with D 120 and C 120 on 3421 get both.
- [F8-11] `core.draft_create_system` builds a submitted AN draft with its lines; two calls at the same moment for the same year → one draft, the other is refused as already existing.
- [F8-12] a rejected AN draft rebuilt → the original kept as discarded, one submitted replacement with the same lines; a second rebuild while it is submitted, and one after it is posted → refused.
- [F8-13] a year ending 14/03/2025, today 20/03/2025: a draft dated 15/03 → submit `SYNC-ECR-07` before the close, accepted after; the next year runs 15/03/2025–14/03/2026 with 13 periods, its AN is dated 15/03; the old year's last month cannot reopen (`SYNC-PER-03`).
- [F8-14] a year whose balances are all zero closes with no AN draft, and the next year's first month then closes.
- [F8-15] a carried account that became a parent is carried onto its lowest postable sub-account; a balance on a class 8 account, or a carried party made inactive → refused (`SYNC-CLO-01`).
- [F8-16] a reopen and an annual close of its year at the same moment → whichever starts first wins; never a closed year with an open month.
- [F8-17] a rebuild waiting for the approval of the replacement AN draft → refused; one AN entry.
- [F8-18] a tick on a closed month, on an inactive item, and a scope change of a ticked item → refused; an untick committed while the month closes → the close waits and is refused, or the untick waits and is refused.
- [F8-19] a TVA return prepared while its year closes → whichever starts first wins: the prepare then gets `SYNC-ECR-07`, or the year close is refused; the committed years, returns and locks match.
- [F8-20] two rebuilds of one rejected AN draft at the same moment → one replacement, the other `SYNC-ECR-10`.
- [F8-21] an annual close waiting for a TVA return or the item list holds no audit lock meanwhile.
- [F8-22] two groups carried onto one sub-account add up; a rebuild that would come to nothing is refused and leaves the draft rejected.
- [F8-23] on 29/06/2025 with January to April closed → May opened; its entries of 120,00 and a draft of 50,00 → 170,00 written, 120,00 stamped; a statement 30,00 ahead of the books and a cheque of 20,00 on its way → 30,00 apart; June → "Month has ended" and "Earlier months closed" shown; no such period → not found; the system administrator → `42501`.
- [F8-24] an item ticked, unticked and ticked → its last tick and by whom; a year → its own items, its months still open; a year closed → its opening entries submitted, then sent back with the reason.
- [F8-25] the browser: May's return prepared → what is due against 0,00, validated → the same on both sides, its two items ticked by Aya, closed by Ilyas → the shutter, June next; reopened with a reason; June leads back to May while it is open; Omar has no action, Aya no "Close".
- [F8-26] the browser: a year with every month closed → "Close" asks again, then its opening entries wait; sent back, built again.
- [F8-27] the opening entries wait → their draft; posted → the entry they became.
