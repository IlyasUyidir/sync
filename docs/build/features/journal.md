# Journal screen

Touches: `core/ledger.md`

## F3 Journal

- F3.1: Tabs: Entries (validated), Drafts (mine / all), To validate (`finance_manager`).
- F3.2: Filters: journal, period or date range, account (number or prefix), party, status, amount range, text (label, piece ref, entry ref).
- F3.3: Pages of 50 rows, keyset pagination, indexed.
- F3.4: First page of a filter over 50 000 lines in under 1 second.
- F3.5: Entry panel: lines with TVA codes, maker and checker with times, piece viewer, seal status, reversal links, plugin links (invoice, bank match, TVA return), audit history (`auditor`).
- F3.6: T-account panel: one account over a period; opening, debits, credits, closing.
- F3.7: Draft editor (maker, own drafts): header, line grid, balance bar ("Difference 120,00", orange), live problems list, "From template", attach document, submit / withdraw / discard.
- F3.8: Drafts show "Number given at validation".
- F3.9: Validation panel (`finance_manager`): opens the draft at its current version; Validate, or Reject with a reason of at least 10 characters.
- F3.10: "Validate selected" reports skipped drafts with the reason: own, changed, blocked.
- F3.11: A refused validation reloads the draft.
- F3.12: Reverse (`accountant`): shows the mirror lines before confirming; plugin refusals shown as returned.
- F3.13: The `auditor` reads everything and writes nothing.

## Tests

- [F3-1] filter by account prefix `61` returns only lines on accounts starting with 61.
- [F3-2] the T-account closing balance equals the trial balance for that account and range.
- [F3-3] "Validate selected" reports own and changed drafts as skipped, with the reason.
- [F3-4] reject without a reason → refused.
- [F3-5] an Auditor's session has no write action available, and the API refuses each one.
- [F3-6] validating a draft the maker has withdrawn → `SYNC-ECR-10`, and the panel reloads it.
- [F3-7] first page of a filter over 50 000 lines in under 1 second.
