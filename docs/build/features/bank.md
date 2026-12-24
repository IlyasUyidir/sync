# Bank

Touches: `core/referentials.md`, `core/audit.md`, `core/ledger.md`, `core/read-models.md`, `core/drafts.md`, `core/rules-engine.md`, `features/invoices.md`, `features/reports.md`, `features/shell.md`, `platform/frontend.md`

SQL: `bank`, `bank_close_exempt`, `bank_fixes`, `bank_review`, `bank_openings`, `bank_register_lock`, `bank_screen`, `bank_settings`, `bank_offers`, `bank_screen_year`

## F5 Bank

- F5.1: Bank account (`finance_manager`): account 5141 or a sub-account of it, active when registered, its journal (kind `bank`, default account = this account, one bank account per journal), bank name, RIB.
- F5.2: RIB: 24 digits; `bank.rib_key_ok(rib)`: last 2 digits = 97 − ((first 22 digits × 100) mod 97) (`SYNC-BNK-01`).
- F5.3: CSV import uses a saved profile per bank account: delimiter (`,` `;` tab), encoding (`utf-8`, `windows-1252`), date format (`dd/mm/yyyy`, `yyyy-mm-dd`, `dd-mm-yyyy`), decimal separator, header rows, columns date, label, reference, and either one signed amount or both debit and credit. With two columns, amount = credit − debit, a blank cell reads as 0.
- F5.4: A profile with a debit column needs a credit column, and has no amount column when it has them.
- F5.5: The CSV is parsed in the browser (G2 amount rules, preview before import); in CSV cells the profile's decimal separator replaces G2.2's "comma or dot"; every row is checked again in the database: an amount with at most 2 decimals as written (`2.700` refused, G2.4), below 10^12.
- F5.6: At most 1 000 lines per import call (`SYNC-BNK-08`); the UI refuses a longer file and asks for it in two, since each part needs the closing balance the bank's document gives it.
- F5.7: The accountant types the opening and closing balances from the bank's document. In a split file, each next part's opening is the closing the database returned for the part before; `closing` is null only on a call with exactly 1 000 lines (a part that is not the last), and the database computes it as opening + Σ lines (`SYNC-BNK-17` otherwise). The last part carries the typed closing, so F5.8 checks the whole file. The opening, a typed closing and a computed one are amounts as F5.5 says.
- F5.8: Import refused if opening + Σ lines ≠ closing (`SYNC-BNK-02`).
- F5.9: Statements go in date order: import refused unless `date_from` is after the `date_to` of the account's latest non-voided statement (`SYNC-BNK-03`); the gist exclusion stays as a backstop.
- F5.10: Import refused if opening ≠ the closing of the account's latest non-voided statement (`SYNC-BNK-04`); the first statement of an account (none non-voided yet) has a free opening.
- F5.11: Import refused if a line date is outside `date_from..date_to` (`SYNC-BNK-09`), or the profile belongs to another account (`SYNC-BNK-10`).
- F5.12: Statement line amount ≠ 0 (`SYNC-BNK-11`, checked by the import before the table CHECK): + money in, − money out.
- F5.13: Statement lines never change; a wrong import is voided whole with a reason (only `voided_at`, `voided_by`, `void_reason` ever change on `bank.statement`); voided lines are kept and ignored: no match, draft or suggestion (`SYNC-BNK-12`).
- F5.14: Void refused while any line of the statement is in an active group (`SYNC-BNK-07`), or unless the statement is the account's latest non-voided one (`SYNC-BNK-15`). GUARD: voiding only the latest keeps the opening/closing chain whole.
- F5.15: A match group joins statement lines and entry lines of one bank account with equal sums: Σ statement amounts = Σ (debit − credit) of the entry lines (`SYNC-BNK-05`). It has at least one line on each side, and one side has exactly one line: one-to-one, one-to-many, many-to-one; many-to-many and one-sided groups are refused (`SYNC-BNK-14`), F5.19 aside. A line appears once in a group.
- F5.16: A statement line or an entry line is in at most one active group (`SYNC-BNK-06`). A group is active until it has a `bank.unmatch` row.
- F5.17: Every function that checks or changes the account's statements or groups (`statement_import`, `statement_void`, `match`, `unmatch`, `draft_from_line`, reaction `m_20_bank`, deactivation) first takes the transaction advisory lock `bank:<account_no>`, then reads the statement, group or account it checks (only the account number, which never changes, is read before); `bank_reverse` and `bank_matched` take the locks of the accounts they read, in account-number order. Statement lines must not be voided (`SYNC-BNK-12`); entry lines must be validated lines on the account dated on or after its first non-voided statement's `date_from` (`SYNC-BNK-13`, F5.38). With a statement line in the group, an entry line's entry must not be reversed nor have a live reversal draft (`SYNC-BNK-18`); such lines are not suggested either.
- F5.18: Unmatching adds a `bank.unmatch` row with a reason.
- F5.19: A group with no statement line must be lines of an entry and of its reversal on the account, summing 0 (`SYNC-BNK-05` otherwise).
- F5.20: Suggestions: same amount within ±5 days first, then bank rules.
- F5.21: Bank rule (`finance_manager`): case-insensitive substring of the label → template and account, with a priority.
- F5.22: Bank rules are tried by `priority` ascending (lowest first), then by `id` ascending; the first active match wins.
- F5.23: A statement line in no active group, on a non-voided statement and with no live draft made from it, can become a draft prefilled from bank rules (template, date, amount) (`SYNC-BNK-06`, `SYNC-BNK-12`); `meta.bank.statement_line_id` carries the line; the creation's one audit row is core's `draft_create` (C11.5).
- F5.24: Reaction `m_20_bank`: `meta.bank.statement_line_id` → a match group with that line and all the entry's lines on the statement's bank account. Validation is refused if the line's statement is voided (`SYNC-BNK-12`), the line is already in an active group (`SYNC-BNK-06`), or those entry lines are none or do not sum to the line's amount (`SYNC-BNK-05`). GUARD: a reversal draft gets no `meta` (C9.2), so a reversal never triggers the reaction. The reaction writes no audit row (C12.10): the group records its maker and time, and the validation is audited.
- F5.25: Reconciliation as of a date, from the account's first non-voided statement (S0): statement balance = S0's opening + Σ non-voided statement lines dated ≤ as_of; ledger balance = the balance at as_of (C13.12) of the account and its sub-accounts, less those of the bank accounts registered under it (F5.40), plus, while no opening entry of its year is visible (with `upto_seal`, sealed ≤ it), the balance at the end of the year before, read the same way, which they will carry (so a seal older than two openings counts each year's movements once, and the equation holds at any seal); as_of in no fiscal year → `SYNC-REP-01`; start difference (F5.38); unmatched statement and ledger lines (F5.39); ledger balance − start difference + unmatched statement lines − unmatched ledger lines = statement balance, shown and required. As_of before S0's `date_from`, or no statement yet: empty result.
- F5.26: Close check `bank_matched`, under the locks of every bank account (F5.17): each active bank account in use by the period's last day (a ledger line of it, F5.40, dated on or before it, or a non-voided statement starting on or before it) has a non-voided statement with `date_to` ≥ the period end, and no non-voided statement line dated in or before the period that is in no active group. Here unmatched means in no active group, whatever the dates of the group's other lines.
- F5.27: Unmatched ledger lines (uncashed cheques) do not block a close; they are listed.
- F5.28: Draft check `bank_reverse` (block, mode `reverse`, and mode `approve` for a reversal draft): a line of the target entry is in an active group (`SYNC-INV-10`, naming the group, C9.10), read under the locks of the target's bank accounts (F5.17).
- F5.29: `bank.statement_import(account_no, profile_id, filename, sha256, date_from, date_to, opening, closing, lines jsonb)`: caller `accountant`; returns the statement id and its closing.
- F5.30: `bank.statement_void(id, reason)`: caller `accountant`.
- F5.31: `bank.match(statement_line_ids[], entry_line_ids[], note)` and `bank.unmatch(group_id, reason)`: caller `accountant`.
- F5.32: `bank.suggest(statement_line_id)`: caller `accountant`; returns candidate ledger lines and rule; a voided statement's line → `SYNC-BNK-12`.
- F5.33: `bank.draft_from_line(statement_line_id, template_code, params)`: caller `accountant`.
- F5.34: `bank.reconciliation(account_no, as_of, upto_seal)`: caller books readers.
- F5.35: C3.12's bank account check is core's journal default check: a bank account's journal has it as default account (F5.1), so no `bank` trigger on `core.account` is needed (C16.7).
- F5.36: `bank.account_set(account_no, journal_code, bank_name, rib, active)`, `bank.profile_set(id, profile jsonb)` (id null creates), `bank.rule_set(id, pattern, template_code, account_no, priority, active)` (id null creates): caller `finance_manager`; these setting rows change in place, audited (C11), the old row read under its row lock.
- F5.37: Deactivating a bank account is refused while one of its non-voided statements has a line in no active group (`SYNC-BNK-16`).
- F5.38: Start difference = the account's ledger balance before S0's `date_from` − S0's opening; fixed, 0 when the books and the bank agreed at the start. Ledger lines dated before S0's `date_from` are outside the reconciliation and cannot join a group.
- F5.39: In the reconciliation, a line dated ≤ as_of is unmatched unless every line of its active group is dated ≤ as_of, no entry line of it is dated before S0's `date_from` (S0 replaced after the group was made), and, with `upto_seal`, every entry line of the group is sealed ≤ it. GUARD: this makes groups straddling as_of add up (a June cheque cashed in July): lines of groups wholly ≤ as_of cancel out, every other line counts on its own side.
- F5.40: A ledger line belongs to the registered bank account whose number is the longest prefix of its account (a bank journal posts to sub-accounts of its account, C5.11); matching, suggestions, the reaction, the close check and the reconciliation take that account's lines. Registering a bank account under another is refused while its account or a sub-account of it has entry lines, which belong to the one above (`SYNC-BNK-19`). Every validation takes the locks `bank:<account_no>` of the bank accounts its lines belong to, in account order, before its reactions; a registration takes the lock of the bank account above it, then its own, and reads the lines after them: a validation under way is waited for and its lines refuse the registration, and a validation that waits on a registration puts its lines on the new account, once.
- F5.41: The Bank screen, for the books readers: one bank account at a time (the active one with the lowest number first), its statement on the left and the books on the right of the seam, read as of `core.today()`, or of the last day of its latest non-voided statement when that is later, and at most the last day of the latest fiscal year: from 1 January until the annual close opens the next, today is in none. `bank.screen(account_no)`: caller books readers; no such account → not found. No statement yet: it says so.
- F5.42: What is matched on the latest statement stands as one band, its lines and entries counted, listed group by group on "Show". Below, the two balances with what is between them: in sync when no statement line waits and the start difference (F5.38) is 0. Then the way from the books to the statement: each unmatched line a step, or one step for the statement lines above 4 of them and one for the entries above 3; the tallest total takes 94 % of the drawing.
- F5.43: Each line without its match (F5.25), by date, 50 of them, the others counted. A statement line shows what it could be, the first of: the live draft tied to it (F5.23); the nearest unmatched entry of the same amount within 5 days (F5.20); the nearest live draft of the same amount within 5 days tied to no line; an open invoice of the same amount with nothing on its way to it (a payment, F4.86, a credit note or a reversal), of the party whose name its label says best (the words of the name but its legal form; none when another party is named as well or better), else the only one there is. The screen names the party unless the label says its whole name. An entry, a draft or an invoice is offered to one line. An entry offered to no line shows as on its way to the bank, and for how many days. A draft of someone else says whose it is.
- F5.44: With none of these, a line is proposed the account of its bank rule (F5.21), else the account, party and TVA code of the entry matched to the last line whose label reads alike, digits and signs left out.
- F5.45: "Add entry", for an `accountant`: the account the line goes to, its party when the account needs one, the TVA in it for an account of class 6 or 7, and the label. `bank.line_entry(statement_line_id, account_no, party_id, tax_code, label)`: caller `accountant`; gives the draft as `core.draft_save` takes it (C7.26), the bank's side for the whole amount and the TVA taken out of it (HT = the amount ÷ (1 + rate), rounded), and writes nothing. "Submit the entry" is `core.draft_save`, `bank.draft_link`, then `core.draft_submit`; a new draft its line is refused to is discarded, and one tied but not submitted shows on its line, to finish in the Journal: another click makes no second draft.
- F5.46: `bank.draft_link(draft_id, statement_line_id)`: caller `accountant` (the draft's maker, while it is editable); ties a draft to the line it books, so that its validation matches them (F5.24): the draft moves the line's amount on the bank account (`SYNC-BNK-05`), the line is on a non-voided statement (`SYNC-BNK-12`), in no active group and with no other live draft, the draft tied to no other line and no reversal (`SYNC-BNK-06`); audited. "Match" on a draft of theirs is this call, after `core.draft_withdraw` and before `core.draft_submit` when it waits for its stamp; "Match to" an invoice is `inv.payment_draft` (F4.62), a transfer whose proof is the line's reference, else its label, then this call and `core.draft_submit`.
- F5.47: "Match by hand", for an `accountant`: lines and entries are picked on both sides, the entry a line seems to match included; `bank.match_check(statement_line_ids, entry_line_ids)`, caller `accountant`, adds up each side and says whether F5.15 lets them be one group, and writes nothing; then `bank.match`. "Undo" on a matched group is `bank.unmatch` with its reason.
- F5.48: "Add a statement", for an `accountant`: the file, read in the browser (F5.5), its first lines and the ones that cannot be read; its dates, from the day after the latest statement to its last line; the opening, the latest closing; the closing, typed; both may be below zero. `bank.import_form(account_no)`: caller `accountant`; the account's profiles and its latest non-voided statement, which is removed there with a reason (F5.14).
- F5.49: `bank.settings()`: caller `finance_manager`; the bank accounts, their import profiles, the bank rules, and the bank journals and templates a new one can take.

## Error codes

Code · HTTP · message.

- SYNC-BNK-01 · 422 · RIB key is wrong
- SYNC-BNK-02 · 422 · Opening + lines ≠ closing (difference x)
- SYNC-BNK-03 · 409 · Statements go in date order: this one must start after x
- SYNC-BNK-04 · 409 · Opening differs from the latest statement's closing by x
- SYNC-BNK-05 · 422 · Group doesn't balance (difference x)
- SYNC-BNK-06 · 409 · Line already matched in group x
- SYNC-BNK-07 · 409 · Statement has matched lines; unmatch them first
- SYNC-BNK-08 · 422 · At most 1 000 lines per import (this one has x)
- SYNC-BNK-09 · 422 · Line x is dated outside the statement's dates
- SYNC-BNK-10 · 422 · This import profile belongs to another bank account
- SYNC-BNK-11 · 422 · Line x has a zero amount
- SYNC-BNK-12 · 409 · Line x is on a voided statement
- SYNC-BNK-13 · 422 · Entry line x is not a validated line of this bank account from its first statement on
- SYNC-BNK-14 · 422 · A group needs bank and book lines, with one side a single line
- SYNC-BNK-15 · 409 · Only the latest statement of an account can be voided
- SYNC-BNK-16 · 409 · Bank account still has unmatched statement lines; match them first
- SYNC-BNK-17 · 422 · Type the closing balance from the bank's document
- SYNC-BNK-18 · 409 · Entry line x is reversed or being reversed
- SYNC-BNK-19 · 409 · Account x already has entries of bank account y; register a new sub-account instead

## Tests

- [F5-1] a RIB with a wrong key → refused.
- [F5-2] an import whose lines don't lead from opening to closing → refused.
- [F5-3] overlapping statement dates on one account → refused.
- [F5-4] a match group with unequal sums → refused.
- [F5-5] a line already in an active group cannot join another.
- [F5-6] a draft made from a statement line (bank fee with no entry yet) is matched automatically when validated.
- [F5-7] the reconciliation equation holds on the demo data.
- [F5-8] an unmatched statement line dated in the month blocks the month close.
- [F5-9] voiding a statement with a matched line → refused.
- [F5-10] a profile with a debit column and no credit column → refused.
- [F5-11] a June cheque cashed in July → June closes; the cheque is listed as an unmatched ledger line in the June reconciliation.
- [F5-12] a statement 15/06–15/07 meets the coverage rule for June.
- [F5-13] a profile with comma decimals parses `1 234,50` as 1 234,50 (Vitest).
- [F5-14] an import whose opening ≠ the latest non-voided closing, or that starts before it ends → refused.
- [F5-15] a split file: a 1 000-line part with null closing gets its computed closing; a shorter part with null closing → refused.
- [F5-16] a line dated outside the statement dates, a zero amount, or a profile of another account → refused.
- [F5-17] matching a voided statement's line, an entry line on another account or before the first statement, a duplicate id in one call, or a many-to-many group → refused.
- [F5-18] an entry and its reversal form a group with no statement line; a pair that does not sum to 0 → refused.
- [F5-19] validating a draft whose statement line is already in an active group, or whose bank lines do not equal it → validation refused.
- [F5-20] reversing an entry with a line in an active group → `SYNC-INV-10` naming the group (`bank_reverse`).
- [F5-21] an unmatched statement line from the month before blocks the current month's close, even with no ledger line on the account yet; an account with neither a ledger line nor a statement by the period end is exempt.
- [F5-22] rule priority 10 wins over priority 100 for the same label.
- [F5-23] voiding a statement that is not the latest → refused; deactivating an account with an unmatched line → refused.
- [F5-24] with a start difference of 1 000,00 the reconciliation equation still holds.
- [F5-25] two accountants match one statement line to two entry lines at the same moment → the second waits, then gets `SYNC-BNK-06`; the line is in one group.
- [F5-26] with `upto_seal` pinned before a matched cheque was sealed, its statement line counts as unmatched, the cheque is not listed, and the equation holds.
- [F5-27] an entry with a reversal requested, then reversed → matching it to a bank line is refused (`SYNC-BNK-18`) and it is not suggested; another entry still matches.
- [F5-28] a group that appeared after a reversal was requested → the reversal's validation is refused (`SYNC-INV-10`).
- [F5-29] an entry of `BQ` on 51411 matches and reconciles with 5141; an entry on 51412, registered under 5141, does neither; registering 514121, which has entries of 51412 → `SYNC-BNK-19`; 51412 with a sub-account still deactivates.
- [F5-30] a line written `2.700`, a closing written `2.700`, NaN balances or a balance of 10^12 → refused; `2,70` → accepted.
- [F5-31] suggestions for a voided statement's line → `SYNC-BNK-12`.
- [F5-32] an entry of June and its August reversal grouped, then S0 (June) voided and replaced by July → the reversal is an unmatched ledger line and the equation holds.
- [F5-33] a reconciliation as of a day in no fiscal year → `SYNC-REP-01`.
- [F5-34] a draft made from a statement line → one audit row, `draft_create`.
- [F5-35] a draft from a line while its statement is being voided → waits, then `SYNC-BNK-12`, no draft; a second void at the same moment → waits, then `SYNC-ECR-10`.
- [F5-36] a reversal request and a match of its entry at the same moment → the match waits, then `SYNC-BNK-18`; no group.
- [F5-37] two finance managers edit one profile, or one rule, at the same moment → both edits kept; the second audit row's `before` is the first edit.
- [F5-38] the close check of June while a June statement is being voided → waits, then reports June uncovered.
- [F5-39] 2025 closed and its opening entries waiting → the reconciliation of 03/01/2026 counts the 900,00 they will carry and holds; once they are posted, the same; with a 100,00 receipt of 2026 posted before them (seal T) and 2027's waiting, the reconciliation of 03/01/2027 counts 1 000,00 and holds, live and at T.
- [F5-40] a draft of 50,00 on 514151 in `BQE` (51415 registered) validated while 514151 is registered: validation first → the registration waits and gets `SYNC-BNK-19`, the 50,00 stays with 51415; registration first (514161 under 51416) → the validation waits, both go through, and its 50,00 belongs to 514161 once.
- [F5-41] the june demo → 5 lines matched for 14 880,00, 3 lines and 1 entry waiting, the steps leading from 112 392,60 to 130 857,40, reconciled up to 31/05/2025; no account → an empty screen; no such account → not found; the system administrator → `42501`.
- [F5-42] five statement lines and four entries waiting → one step a side, their sums those of the reconciliation.
- [F5-43] a line with an entry, a draft and an invoice of its amount → the entry; without it the draft, then the invoice; two lines of one amount and one entry → offered to the first; two invoices of one amount → the one whose party the label names, or none; an invoice with a payment on its way → not offered.
- [F5-44] a bank rule → its account; the label of a matched line with other digits → that line's account and TVA code.
- [F5-45] −65,00 on 6147 at T10 → 59,09, 5,91 and 65,00, which `core.draft_save` takes and submit accepts, for 200 amounts at each rate; TVA on an account of class 5 → refused; nothing written.
- [F5-46] a draft tied to its line, then validated → matched; another amount → `SYNC-BNK-05`; a second draft on the line, or the draft on a second line → `SYNC-BNK-06`; a submitted draft → `SYNC-ECR-10`; another accountant's → `SYNC-PERM-01`.
- [F5-47] two entries of 300,00 and 200,00 against a line of 500,00 → ready; against 400,00 → 100,00 apart; two against two → not ready.
- [F5-48] the browser: an entry added to a card fee, a transfer matched to its invoice, a draft matched to its line, each submitted and tied; validated by Ilyas → in sync but for the cheque; a match undone with its reason; Ilyas and Omar have no action.
- [F5-49] the browser: a file with a line that cannot be read → said, not sent; the next one read, its dates and opening given, a wrong closing → `SYNC-BNK-02`, the right one → its lines wait; the latest statement removed with its reason.
- [F5-50] two garages owed the same amount → the one the label names in full; "GARAGE" alone, another garage's name, or "SARL" → none; one being reversed, or with a credit note on its way → not offered.
- [F5-51] the browser: "Submit the entry" refused when tied → no draft left; refused when submitted → one draft on its line, the form gone, the reason shown.
- [F5-52] the browser: a statement that closes at −142,60 → added, and the next one opens there.
- [F5-53] on 05/01/2026, 2026 not opened yet → the screen reads the bank at 31/12/2025; a line of December still waits, with what it could be.
