# Sync — Tests

One test per line. A test's name starts with its id. Rules: RULES.md.

## C1 Sign-in and sessions
- [C1-1] correct login returns an access token whose role equals the user's role and whose expiry is at most 10 minutes, and sets a cookie that is HttpOnly, Secure and SameSite=Strict.
- [C1-2] 5 wrong passwords from one IP then the right one → refused; 6 `security` rows exist.
- [C1-3] deactivating a user makes their current access token fail on the next request.
- [C1-4] no column holds a plain password or a plain refresh token.
- [C1-5] without a token, only `login`, `refresh` and `logout` can be called.
- [C1-6] an old refresh token works once more within 10 seconds without rotating; after 10 seconds it revokes the session and writes one `refresh_reuse` row.
- [C1-7] refresh after 30 idle minutes, or 10 hours after sign-in → refused.
- [C1-8] a password over 72 bytes (e.g. 80) → refused with "Use at most 72 bytes".
- [C1-9] a session that must change its password can call only `change_password` and `logout`.
- [C1-10] after logout, the session's access token fails on the next request.
- [C1-11] the signed token matches the RFC 7515 HS256 test vectors and PostgREST accepts it.
- [C1-12] no app role can read the JWT secret, from a table or from a database setting.
- [C1-13] 5 failures from another IP do not lock the user's own IP; 20 from anywhere do.
- [C1-14] signing in again in the same browser revokes the previous session; its access token fails on the next request.
- [C1-15] two concurrent `refresh()` calls with the same token → both return an access token for the same session; exactly one rotation happens.
- [C1-16] during a lock, the right password → `SYNC-AUTH-02` with the end time, and the failure counters do not change.
- [C1-17] an unknown email and a wrong password return the same code and message.
- [C1-18] `refresh()` without header `Sync-Client: web` → refused.

## C2 Users and roles
- [C2-1] Sysadmin reading `core.entry` → permission denied.
- [C2-2] a role change writes one audit row with the role before and after and the reason.
- [C2-3] Sysadmin changing their own role → refused.
- [C2-4] deactivating the last active Sysadmin → refused.
- [C2-5] a role change revokes every session of that user; their current access token fails on the next request.
- [C2-6] the `system` user cannot sign in.
- [C2-7] the Sysadmin creating a Finance manager account writes one `admin` audit row that the Auditor can read.
- [C2-8] a deactivated maker's drafts stay; another accountant can discard them (audited); while the maker is active, another accountant's discard → refused.
- [C2-9] a Finance manager's password is reset while their validation runs → the validation commits whole; the manager's next request → `SYNC-AUTH-03`.

## C3 Chart of accounts (CGNC)
- [C3-1] `9123`, `612`, `61A1` → refused.
- [C3-2] duplicate number → refused.
- [C3-3] posting to a non-postable or inactive account → refused.
- [C3-4] a line on 3421 without a party → refused at submit.
- [C3-5] deactivating an account with a balance, or used by an active template → refused.
- [C3-6] a sub-account of 4411 needs a party.
- [C3-7] adding 61251 under 6125, which has lines → allowed; old lines stay on 6125; the prefix-6125 total is unchanged; a new line on 6125 → refused.
- [C3-8] a deactivated account still appears in reports for ranges where it has lines.

## C4 Parties
- [C4-1] professional party with a 14-digit ICE → refused.
- [C4-2] editing a party writes one audit row holding the old and new values.
- [C4-3] payment terms of 181 days → refused; 150 days without a sector decree → refused.
- [C4-4] deactivating a party with a balance → refused.
- [C4-5] a 15-digit ICE with a wrong key → refused.
- [C4-6] an ICE already used by an active party → refused; the message names that party.

## C5 Company, journals, fiscal years, periods
- [C5-1] opening a 12-month year creates 12 open periods.
- [C5-2] a second open year (2026 while 2025 is open) → refused.
- [C5-3] an overlapping year → refused.
- [C5-4] an entry in `BQ` without a line on its account → refused.
- [C5-5] setting a demo date while the company is in live mode → refused.
- [C5-6] a year starting 15/03 gets a first period 15/03–31/03 and a last one ending 14/03; two overlapping periods → refused.
- [C5-7] a first year of 18 months → allowed, with calendar-month periods; 25 months → refused.
- [C5-8] `fiscal_year_open` when a fiscal year already exists → refused.

## C6 Rules as data: TVA codes and rates, templates, engine
- [C6-1] `PUR_EXP`, HT 2 250,00, T20 → lines 2 250,00 / 450,00 / 2 700,00, balanced.
- [C6-2] HT 0,25, T14 → TVA 0,04 (half-up), TTC 0,29.
- [C6-3] T20 = 0,22 added from 2025-07-01, then a June-dated draft built on 3 July → uses the June rate.
- [C6-4] an account outside the allowed prefix (7111 where `6` is expected) → refused.
- [C6-5] every rule change writes one audit row (category `rule`).
- [C6-6] two items at T20 and one at T10 → one tax line per code, each carrying its code; one base line per (account, code).
- [C6-7] a printed-tax override within tolerance → accepted; beyond it → refused.
- [C6-8] a rate whose `valid_from` falls in a closed period → refused.
- [C6-9] publishing an unbalanced template → refused.
- [C6-10] a not-deductible purchase posts TTC to the expense and has no 34552 line.
- [C6-11] a preview writes no row anywhere.
- [C6-12] non-deductible tax of 100,01 over two equal base lines → 50,01 and 50,00; the draft balances.
- [C6-13] rate history 14 % (2023), 16 % (2024), 18 % (2025), 20 % (2026) → each invoice gets its date's rate.
- [C6-14] no rate for the code and date → `SYNC-RULE-01` naming the code and the date.
- [C6-15] a template retired while a draft uses its version → the draft keeps that version and validates.

## C7 Drafts (maker)
- [C7-1] editing a line bumps the draft version by 1.
- [C7-2] a submitted draft cannot be edited by anyone.
- [C7-3] submitting an unbalanced draft → `SYNC-ECR-01`.
- [C7-4] another accountant's update of the draft touches 0 rows.
- [C7-5] submit lists every blocker from every plugin check, not just the first.
- [C7-6] a duplicate piece ref gives a warning, not a refusal.
- [C7-7] a draft with 501 lines → refused.
- [C7-8] a draft dated in a closed month saves; its submit → `SYNC-ECR-06` naming the first open period.
- [C7-9] a draft dated after today → submit refused with `SYNC-ECR-08`.

## C8 Validation and posting (checker)
- [C8-1] valid draft → entry with number = previous + 1; lines equal the draft's.
- [C8-2] stale version (maker withdrew, edited, resubmitted) → `SYNC-ECR-09`.
- [C8-3] maker validating own draft → refused.
- [C8-4] UPDATE, DELETE, TRUNCATE on ledger tables → refused for every app role and for the engine role.
- [C8-5] a forced failure after numbering leaves the counter unchanged.
- [C8-6] a direct INSERT into ledger tables by any app or plugin role → permission denied.
- [C8-7] a refused validation leaves exactly one `refusal` audit row and no other change.
- [C8-8] two concurrent validations of one draft → one entry; the other gets `SYNC-ECR-10`.
- [C8-9] the month closes between submit and validate → validation refused with `SYNC-ECR-06`.
- [C8-10] a maker later promoted to Finance manager still cannot validate their own draft.
- [C8-11] an opening entries draft made by `system` validates with maker = `system`, checker = the Finance manager.

## C9 Reversal
- [C9-1] a reversal draft has swapped lines and the same totals.
- [C9-2] reversing an entry that has a posted or pending reversal → refused.
- [C9-3] after posting, the trial balance equals the one before the original was posted.
- [C9-4] reversing an entry with an active match → refused, naming the match.
- [C9-5] reversing a reversal → refused.
- [C9-6] reversing an opening entry → refused.
- [C9-7] reversing an entry from a closed month → a draft dated today, which validates.
- [C9-8] reversing an entry with TVA lines in a locked TVA period → validates (dated today); its lines are items of the current return.

## C10 Period lock and reopen
- [C10-1] an entry dated in a closed month → refused, even from the engine.
- [C10-2] close with a pending draft → refused; the message lists the drafts.
- [C10-3] reopen without a reason → refused; reopening March while April is closed → refused.
- [C10-4] close blocked by a plugin check → refused; the message lists the plugin's blockers.
- [C10-5] closing the current month before its last day → refused.
- [C10-6] a validation waiting on a month that a concurrent close then closes → `SYNC-ECR-06`; a close waiting on a validation then succeeds with the entry posted.

## C11 Audit trail
- [C11-1] each action in C11.2 produces exactly one row with the right before/after (validation included: no second row from the draft's status change).
- [C11-2] UPDATE or DELETE on the audit table → refused.
- [C11-3] the Auditor sees all rows; the Accountant sees none; the Sysadmin sees only `security` and `admin`.
- [C11-4] a refused sensitive call → one `refusal` row, no other change.
- [C11-5] an `X-Forwarded-For` sent by the client is not the recorded IP.

## C12 Integrity check (hash chains)
- [C12-1] fresh database → check passes.
- [C12-2] a superuser changes one amount → the check names that entry.
- [C12-3] a superuser changes one audit row → the check names that row.
- [C12-4] for 1 000 random entries, the stored seal equals the checker's recomputation.
- [C12-5] a seal deleted in the middle → reported as a gap; a skipped id from a rolled-back validation → not a gap.
- [C12-6] a chain rewritten from an earlier head → the nightly check fails against the stored head.
- [C12-7] the first seal and the first audit row have a non-null hash.
- [C12-8] a superuser deletes the last entry and its seal → the in-database check passes; the comparison with a previously stored head fails.

## C13 Read models
- [C13-1] on demo data, total debit = total credit.
- [C13-2] C13.10 is met: trial balance for a fiscal year of 50 000 lines in under 1 second.
- [C13-3] a report with `upto_seal = N` ignores entries sealed above N, including an entry with a lower id that committed after the pin.

## C14 Rebuild and demo data
- [C14-1] reset from an empty machine ends with all tests green.
- [C14-2] in the demo data, no entry has maker = checker and every entry has a seal.
- [C14-3] every audit row caused by the loader has a session id.

## C15 Export log and stamp
- [C15-1] each export kind is refused for every role outside its row of the export matrix (F11.11–F11.22).
- [C15-2] the stamp's chain head equals the integrity check's head at that moment.
- [C15-3] one export call writes exactly one audit row with its parameters, whether or not a file is built.

## C16 Plugin contract (studs)
- [C16-1] no plugin role has INSERT, UPDATE, DELETE or TRUNCATE on any core table (catalog test).
- [C16-2] a plugin writing `meta` under another plugin's key → refused.
- [C16-3] core migrations alone build a working database: all C tests pass with no plugin installed.
- [C16-4] no function in an app schema is executable by `PUBLIC`; each function's grants equal its caller list in RULES.md.
- [C16-5] plugin reactions run in their declared order (invoice, bank, then TVA), whatever their names.

## P1 Edge: Caddy
- [P1-1] the headers of P1.7 and P1.9 are present on `/` and on `/api` responses.
- [P1-2] the 11th login in one minute from one IP → 429.
- [P1-3] Postgres and PostgREST ports are not reachable from the host.
- [P1-4] a body over the limit → 413.
- [P1-5] the CSP contains neither `'unsafe-inline'` nor `'unsafe-eval'`.
- [P1-6] the 601st API call in one minute from one IP → 429.

## P2 Services, configuration, secrets
- [P2-1] the resolved Compose configuration contains no secret value.
- [P2-2] every app role has a statement timeout.
- [P2-3] every image reference is pinned by digest.

## P3 Migrations
- [P3-1] on a fresh database, migrate then status → nothing pending.
- [P3-2] the committed `schema.sql` equals the dump of a fresh migrate.
- [P3-3] a migration with a DELETE on `core.entry_line` fails the lint.

## P4 Tests and CI
- [P4-1] the traceability script fails when an id has no test, and when a test names an unknown id.
- [P4-2] the 9 demo steps pass end to end.

## P5 Backups and restore test
- [P5-1] backup then restore gives the same trial balance and chain heads.
- [P5-2] the restore test marks a corrupted or truncated dump as failed; the Sysadmin home shows it.
- [P5-3] retention pruning never removes a year-end backup.
- [P5-4] the backup succeeds with row security forced on every table, and the dump holds no JWT secret.
- [P5-5] restoring an older dump gives back exactly the chain heads of its manifest.

## P6 Jobs and technical logs
- [P6-1] a request to `/api/…?email=eq.x` appears in the technical log without its query string.
- [P6-2] a permission-denied call appears with the caller's user id.
- [P6-3] every job run writes one row with its status.
- [P6-4] the purge removes technical logs older than 90 days and touches no audit row.

## F1 Shell, settings, users, security log, audit viewer, integrity, technical logs
- [F1-1] each role sees exactly its rail items; direct navigation to another role's page shows "not allowed".
- [F1-2] after a reload the user is still signed in, and localStorage and sessionStorage hold no token.
- [F1-3] 30 minutes without activity → signed out with the reason shown.
- [F1-4] Sysadmin pages never call a books endpoint (network assertion).
- [F1-5] the audit viewer shows the field-by-field difference for a party edit.
- [F1-6] the API offers no write path into technical logs or job runs.
- [F1-7] with cookies blocked, sign-in works until a reload; after the reload the sign-in page says why.
- [F1-8] signing in as another user in tab B → tab A shows "Signed in as someone else in this browser".

## F2 Inbox
- [F2-1] a file whose first bytes are not PDF, JPEG or PNG → refused.
- [F2-2] uploading the same file twice → one document, one item.
- [F2-3] the suggestion is the most frequent template of the party's last 3 posted entries.
- [F2-4] the preview writes no row.
- [F2-5] the item state follows its draft: `drafted`, then `posted`.
- [F2-6] a PNG named `.pdf` → stored as `image/png`, name kept.
- [F2-7] a file of 5 242 881 bytes → `SYNC-DOC-02` from the database.
- [F2-8] an encrypted or broken PDF → stored and attachable; the viewer shows "Can't preview this file".
- [F2-9] one document attached to an invoice draft and a payment draft → the item lists both.
- [F2-10] a dismissed item whose draft is later discarded → still `dismissed`.

## F3 Journal
- [F3-1] filter by account prefix `61` returns only lines on accounts starting with 61.
- [F3-2] the T-account closing balance equals the trial balance for that account and range.
- [F3-3] "Validate selected" reports own and changed drafts as skipped, with the reason.
- [F3-4] reject without a reason → refused.
- [F3-5] an Auditor's session has no write action available, and the API refuses each one.
- [F3-6] validating a draft the maker has withdrawn → `SYNC-ECR-10`, and the panel reloads it.
- [F3-7] first page of a filter over 50 000 lines in under 1 second.

## F4 Invoices, payments, matching
- [F4-1] a sale with T20 and T10 items → one base line per (account, code), one 4455 line per code, one 3421 TTC line with the party.
- [F4-2] invoice numbers are given at validation; a rejected invoice validated later leaves no gap.
- [F4-3] an invoice cannot change once its draft is submitted.
- [F4-4] a payment with a planned allocation creates the matches at validation; the invoice becomes `paid`.
- [F4-5] a partial payment → `partly_paid` with the right open amount.
- [F4-6] an overpayment shows as unapplied in the aged balance.
- [F4-7] aged balance per party = party balance on 3421 (and 4411) at the same date.
- [F4-8] reversing a sale invoice's entry → refused, naming the credit note path.
- [F4-9] a credit note above the remaining amount → refused, with the remaining amount.
- [F4-10] a supplier without ICE → no 34552 line; TTC on the expense.
- [F4-11] a duplicate supplier number for one supplier → refused.
- [F4-12] `overdue` follows the due date and `core.today()`.
- [F4-13] validating a sale while the company ICE is missing → refused.
- [F4-14] unmatching adds a row and leaves the match row unchanged.
- [F4-15] submitting a sale dated 10/06 after FAC-0006 dated 12/06 → warning, not refusal.
- [F4-16] changing a customer's address after numbering leaves the invoice PDF unchanged.
- [F4-17] an advance applied to an invoice: 3421 shows the invoice settled by the advance plus the balance payment; 4421 is back to 0.
- [F4-18] a cheque payment without its number → refused at submit; a compensation without the signed agreement → refused.
- [F4-19] an invoice draft whose lines were edited by hand → submit refused with `SYNC-INV-05`.
- [F4-20] one transfer paying two invoices, the second partly → one payment entry, two matches; statuses `paid` and `partly_paid`.
- [F4-21] an invoice dated in a closed month or a locked TVA period → posting date = first day in an open month after the last TVA lock; invoice date unchanged.
- [F4-22] a sale to an individual validates without ICE; its PDF prints no customer ICE.
- [F4-23] a supplier number reused after the earlier invoice was cancelled → allowed.
- [F4-24] matching lines of two different parties → `SYNC-INV-08`.
- [F4-25] an invoice with total 0 → `SYNC-INV-11`.
- [F4-26] one document giving a purchase invoice and a `PUR_ASSET` draft → both submit; the duplicate-piece warning is shown.
- [F4-27] quantity 0,333 at 3,00 → item HT 1,00.

## F5 Bank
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

## F6 TVA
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

## F7 Reports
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

## F8 Close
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

## F9 Home
- [F9-1] each card equals the matching report figure (revenue = class 71 in the CPC for the range; cash = class 51 in the trial balance).
- [F9-2] week 1 of the projection includes overdue receivables, flagged.
- [F9-3] the Sysadmin home calls no books endpoint.
- [F9-4] the TVA card turns orange 7 days before the deadline.
- [F9-5] in a first year, comparison values are null (hidden), not 0.
- [F9-6] with a demo date, the projection weeks start from `core.today()`.

## F10 Command bar
- [F10-1] `paid Al Baraka 2700` → a `SUPP_PAY` proposal with that party and 2 700,00; nothing written.
- [F10-2] `2,700.5`, `2,700.50` and `2,700` → refused; `2,7` → parsed as 2,70 and shown.
- [F10-3] an open invoice of the same amount is proposed for matching.
- [F10-4] an Auditor cannot create anything from the bar.
- [F10-5] French words give the same proposals as English ones.
- [F10-6] a name matching two parties → both offered.
- [F10-7] a name matching no party → offer to create it.
- [F10-8] an unknown first word → treated as a search.

## F11 Exports
- [F11-1] every export kind calls `export_log` before reading data (network assertion).
- [F11-2] two files from the same stamp have identical figures, even with entries validated in between.
- [F11-3] a label `=1+1` (or `=HYPERLINK(...)`) stays text in Excel and in CSV.
- [F11-4] the invoice PDF contains every art. 145 mention.
- [F11-5] the Sysadmin can export only the security log.
- [F11-6] a PDF over 5 000 lines (e.g. a 50 000-line general ledger) → refused with the Excel/CSV suggestion.
- [F11-7] a 50 000-line general ledger exports to Excel and to CSV.
