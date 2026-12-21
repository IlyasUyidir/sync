# Journal screen

Touches: `core/ledger.md`, `core/drafts.md`, `platform/frontend.md`

SQL: `core_journal_month`, `core_journal_month_fixes`, `core_journal_month_reason`, `core_journal_month_reverses`, `core_journal_lines`, `core_journal_lines_fixes`

## F3 Journal

- F3.1: The screen shows the month of the books' day (G3.3), from `core.journal_month()`. Tabs: All, then each active journal in the order purchases, sales, bank, cash, general, opening, each with the count of the month's entries and drafts in it; a journal only for the system (the opening journal) shows only in a month that holds its rows. A tab filters the day strip and the week; the header and the week's counts stay the month's.
- F3.2: Filters: journal, period or date range, account (number or prefix), party, status, amount range, text (label, piece ref, entry ref).
- F3.3: Pages of 50 rows, keyset pagination, indexed.
- F3.4: First page of a filter over 50 000 lines in under 1 second.
- F3.5: Entry panel: lines with TVA codes, maker and checker with times, piece viewer, seal status, reversal links, plugin links (invoice, bank match, TVA return), audit history (`auditor`).
- F3.6: T-account panel: one account over a period; opening, debits, credits, closing.
- F3.7: Draft editor (maker, own drafts): header, line grid, balance bar ("Difference 120,00", orange), live problems list, "From template", attach document, submit / withdraw / discard.
- F3.8: A draft has no number until it is validated: where an entry shows its number, a draft shows its piece reference.
- F3.9: Validation panel (`finance_manager`): opens the draft at its current version; Validate, or Reject with a reason of at least 10 characters. In the Journal Reject is "Send back": it opens a field for the reason in the panel, and sends it once the reason holds 10 characters without its outer spaces, as `core.draft_reject` counts them.
- F3.10: "Validate all" tries each draft of the month in its order: one not submitted is skipped before any call; one the database refuses as its own maker's, changed or blocked is skipped with that reason; the others are validated and stamped. It reports what it skipped and why; a lost answer stops it (P8.7).
- F3.11: A refused validation reloads the draft.
- F3.12: Reverse (`accountant`): shows the mirror lines before confirming; plugin refusals shown as returned. Confirming creates the reversal draft (C9.1) and submits it (C7.19), so that a finance manager can validate it; a refused submit leaves it a draft, and the refusal shows. While the reversal of an entry waits as a draft of the month, the entry shows "reversal waiting" in place of Reverse; a reversal is tied to its entry by the entry's id, since refs repeat each fiscal year (C8.22). Once the books show the entry reversed or its reversal waiting, the mirror closes.
- F3.13: The `auditor` reads everything and writes nothing.
- F3.14: The month view, as the mockup draws it: a strip of the month's days, each with a bar per row (a draft's dashed), as high as the square root of its larger side allows, and the week of the selected day, each day with its rows (number or piece reference, party, label, its larger side, from the database; a reversed entry struck through) or "Nothing booked". The validation of a reversal plays the mockup's strike once on the entry it reverses, the first time that entry shows after it in the session, whatever screen opened between (P9.6); shown again, or first shown under reduced motion, it is drawn at once.
- F3.15: The month's rows: its entries, and its drafts in `draft`, `submitted` or `rejected`; by date, then by the journals' order of F3.1, an entry before a draft, entries by number, drafts by creation.
- F3.16: The header: the month's count of rows, "17 rows, 3 drafts" while drafts are among them, else "14 entries", and its debit and credit, entries and drafts together, as the database adds them (P8.3); the mark "Debit equals credit" only when they are equal. The month line and the week count rows too.
- F3.17: The panel opens on the month's latest draft, else its latest entry. Picking a day selects its first row in the tab; picking a row selects its day.
- F3.18: The panel: the party, the number or piece reference, the date, who made it and who validates it (an entry: its checker and the time it was validated, G3.4; a draft: the finance managers who may, R.6, then "waiting", for its stamp, saved or submitted: F3.10 says which Validate all skips), its document, "no receipt" for a draft with neither a document nor a source in a plugin, and its lines with their accounts' labels; an unbalanced draft shows its difference (C7.9); a draft sent back shows the reason it was sent back with, until it is submitted again. Validate and Send back show to a `finance_manager` on a draft; Reverse to an `accountant` on an entry that is neither reversed nor a reversal.
- F3.19: A row's party is the party of its first line that has one; a row without one shows none.
- F3.20: The list (F3.2 to F3.4) holds the lines of validated entries; drafts show in the month only. Newest first: by date, then the later entry, then its lines in their order.
- F3.21: `core.journal_lines(journal, date_from, date_to, account, party, status, amount_from, amount_to, search, after)`, each filter left out when null: account, a number or its prefix, compared as text; party, the line's party whose name holds it, in any case; status, `validated` or `reversed` (C9.6), any other refused; amount, the line's amount (its one side above 0, C7.8) within the range, a bound below 0 or with more than 2 decimals refused as the screen's fields refuse it (G2.2, G2.4, G5.2); search, the entry's label, the line's label, the piece ref or the entry ref holding it, in any case. A page is 50 lines and `next`, the key of its last line when more follow; `after` = that key gives the next page from where the last ended, whatever was booked meanwhile. A key says only where to read from, among lines its caller may read: one that is not in its form is refused, one edited within it reads from where it says.
- F3.22: The Journal shows its month or its list, switched by Month and List beside the journal tabs (`journal-view`, P7.5); the tabs filter both. The list's period starts as the month; the filters apply once typing pauses, each new filter, and nothing else, at the first page, then "Next 50" and "First page". A date is typed as G3.1, an amount as G2 with what it was read as shown under it; while one of them cannot be read it is marked, and the list shows no line: it is never taken for a filter left out. A line picks its entry: the panel shows it as `core.journal_entry(entry_id)` gives it, a row as the month gives one, with Reverse (F3.12).

## Tests

- [F3-1] filter by account prefix `61` returns only lines on accounts starting with 61.
- [F3-2] the T-account closing balance equals the trial balance for that account and range.
- [F3-3] "Validate all" validates the submitted drafts it may, and reports own, changed and not submitted drafts as skipped, with the reason.
- [F3-4] reject without a reason → refused.
- [F3-5] an Auditor's session has no write action available, and the API refuses each one.
- [F3-6] validating a draft the maker has withdrawn → `SYNC-ECR-10`, and the panel reloads it.
- [F3-7] first page of a filter over 50 000 lines in under 1 second.
- [F3-8] the month holds its entries and its drafts not posted nor discarded (a rejected one too), by day then journal, an entry before a draft of the same journal; its counts, its debit and credit, its journals in order without the opening one; the accountant and the auditor read the same month to the byte; a draft with one side only unbalances the month and shows its larger side and its difference.
- [F3-9] an entry shows its party, number, lines in their order, maker, checker and validation time; a draft by hand has no number, party or receipt, and names the active finance managers who may validate it, never its maker; a draft from a plugin, or with a document, has its receipt and the document's name.
- [F3-10] the sysadmin cannot read the month; a reversed entry names its reversal, and the reversal its original.
- [F3-11] a draft sent back shows its reason, read by its maker, until it is submitted again; an entry gives its id, which `core.entry_reverse` takes.
- [F3-12] Reverse shows the mirror lines before anything is written; confirming creates the reversal draft submitted, and the entry shows "reversal waiting"; once a finance manager validates the reversal, the entry is struck through and names it.
- [F3-13] the list pages by keyset, 50 lines a page, newest first, every line once though an entry is booked between two pages; a status it does not know, an amount G2 refuses or a malformed page key → refused; the sysadmin reads neither the list nor an entry; one entry reads as the month's row.
- [F3-14] the List view: its filters narrow the lines, Clear brings them back, a line opens its entry in the panel, and Reverse from there leaves it waiting.
- [F3-15] each filter of the list alone gives the lines that match and no other; a page that ends inside an entry goes on with that entry's next line.
- [F3-16] on untouched filters "Next 50" shows the next page, and it stays, a line picked on it included; "First page" goes back.
