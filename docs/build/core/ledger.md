# Ledger: validation, reversal, period lock

Touches: `core/drafts.md`, `features/invoices.md`, `features/bank.md`, `features/close.md`

SQL: `core_ledger`, `core_close_locks`

## C8 Validation and posting

- C8.1: `finance_manager` validates, or rejects with a reason of at least 10 characters.
- C8.2: The validation request carries the draft version the manager saw.
- C8.3: Validation copies the draft into the ledger in one transaction.
- C8.4: Validation checks, in this order, refusing on the first failure. GUARD: stop at the first failed check; validation records one refusal code.
- C8.5: Check 1: caller is `finance_manager` (`SYNC-PERM-01`).
- C8.6: Check 2: draft is `submitted` (`SYNC-ECR-10`).
- C8.7: Check 3: version matches (`SYNC-ECR-09`).
- C8.8: Check 4: caller ≠ maker, compared by user id (`SYNC-PERM-02`).
- C8.9: Check 5: at least 2 lines (`SYNC-ECR-02`); total debit = total credit (`SYNC-ECR-01`).
- C8.10: Check 6: every account postable and active (`SYNC-ECR-03`); party on collective accounts (`SYNC-ECR-04`); every party active (`SYNC-ECR-17`); bank and cash journals touch their account (`SYNC-ECR-13`).
- C8.11: Check 7: piece ref present (`SYNC-ECR-05`).
- C8.12: Check 8: date ≤ today (`SYNC-ECR-08`), inside an open period (`SYNC-ECR-06`, naming the first open period) of the open fiscal year (`SYNC-ECR-07`).
- C8.13: Check 9, reversals: target not already reversed (`SYNC-ECR-11`), not a reversal and not an opening entry (`SYNC-ECR-12`); still the mirror of its entry (C9.2, `SYNC-ECR-16`).
- C8.14: Check 10: every plugin draft check in mode `approve`, stopping on the first `block` (`SYNC-ECR-15`); a `block` without a message still blocks, named `check <code>`; then plugin walls at insert (C16).
- C8.15: `core.draft_approve` step 1: lock the draft row `FOR UPDATE` and its period row `FOR SHARE`.
- C8.16: Step 2: run checks C8.5–C8.14.
- C8.17: Step 3: for (fiscal year, journal), `INSERT INTO core.journal_counter … last_number = 1 ON CONFLICT DO UPDATE SET last_number = last_number + 1 … RETURNING last_number`.
- C8.18: Step 4: insert `core.entry` with `validated_at = clock_timestamp()`, then its lines copied from the draft in line order.
- C8.19: Step 5: `SET CONSTRAINTS ALL IMMEDIATE`, so `a_balance`, plugin reactions `m_*` and `z_seal` run before the function returns.
- C8.20: Step 6: set `sync.audited`, set the draft to `posted` with `posted_entry_id`.
- C8.21: Step 7: `core.audit('ledger', 'entry_validate', …)` with the entry and its lines as `after`.
- C8.22: Entry numbers run per journal and fiscal year, from 1, with no gap, given at validation; shown as `ref` = `ACH-0004` (`journal_code || '-' ||` the number padded to 4 digits); from 10000 on the number stays whole (`ACH-10000`), never cut.
- C8.23: Numbering uses a counter row in `core.journal_counter`. GUARD: counter row, not a sequence; a sequence keeps numbers of rolled-back transactions.
- C8.24: `core.entry.created_by` (maker) ≠ `core.entry.validated_by` (checker) by check constraint.
- C8.25: The UI "Validate selected" calls `core.draft_approve` once per draft; own, stale and blocked drafts are skipped and reported.
- C8.26: `core.draft_approve(id, version)`: caller `finance_manager`; returns the entry id.
- C8.27: `core.draft_reject(id, version, reason)`: caller `finance_manager`.
- C8.28: Ledger trigger `BEFORE INSERT ON core.entry`: date ≤ today, period open, fiscal year open, and the entry's fiscal year is the one of its date (`SYNC-ECR-08`, `SYNC-ECR-06`, `SYNC-ECR-07`).
- C8.29: Ledger trigger `BEFORE INSERT ON core.entry_line`: account postable; party present when `needs_party`.
- C8.30: Deferred constraint trigger `a_balance` (`AFTER INSERT ON core.entry DEFERRABLE INITIALLY DEFERRED`): ≥ 2 lines, debit = credit, bank or cash journal touches its account.

## C9 Reversal

- C9.1: `accountant` requests the reversal of a validated entry with `core.entry_reverse(entry_id)`; Sync creates a reversal draft that goes through C7 and C8.
- C9.2: The reversal draft: same journal, same lines with debit and credit swapped, same TVA codes, label "Reversal of <ref>", `reverses_entry_id` = the original. Its journal and lines (account, party, TVA code, amounts) stay that mirror: submit and validation refuse it otherwise (`SYNC-ECR-16`); the label and piece may change.
- C9.3: The reversal draft is dated today.
- C9.4: `core.entry_reverse` runs every plugin draft check in mode `reverse`; if one returns `block`, no draft is created.
- C9.5: The original entry never changes.
- C9.6: "Reversed" is never stored: an entry is reversed when a `core.entry` row has `reverses_entry_id` = its id.
- C9.7: `core.entry.reverses_entry_id` is unique: at most one reversal per entry.
- C9.8: Refused: target already reversed or with a reversal in a live draft (`SYNC-ECR-11`). Two requests at the same moment: a unique index on live reversal drafts (`draft`, `submitted`, `rejected`) lets one create its draft; the other gets `SYNC-ECR-11`.
- C9.9: Refused: target is a reversal or an opening entry (`SYNC-ECR-12`).
- C9.10: Refused: a line of the target is in an active invoice match or bank match group (`SYNC-INV-10`, naming the match). Checked again when the reversal is validated (mode `approve`, F4.55, F5.28); while a reversal draft is live, the target's lines take no new match (F4.35, F5.17).
- C9.11: Refused: target is a `sale` or `sale_credit` invoice entry (`SYNC-INV-04`).
- C9.12: `core.entry_reverse(entry_id)`: caller `accountant`; returns the reversal draft uuid.

## C10 Period lock and reopen

- C10.1: `finance_manager` closes a month with `core.period_close(period_id)`.
- C10.2: Close is refused unless the period has ended: `ends_on < core.today()` (`SYNC-PER-06`). GUARD: today then always falls in an open period, so a reversal dated today can always post, except between a year's end and its close, when it waits for the next year (F8.16).
- C10.3: Close is refused while a live draft is dated in the period (`SYNC-PER-01`, listing the drafts).
- C10.4: Close is refused while an earlier period of the year is open (`SYNC-PER-02`).
- C10.5: Close is refused while any close check reports a blocker (`SYNC-PER-05`, listing the blockers).
- C10.6: A closed period takes no new entry, whatever the caller (`SYNC-ECR-06`).
- C10.7: Reopen with `core.period_reopen(period_id, reason)`: reason required (`SYNC-PER-04`), only the most recently closed period (`SYNC-PER-03`), never inside a closed fiscal year; audited.
- C10.8: A reopened period keeps its TVA lock; TVA corrections go into a later return as `late` items.
- C10.9: Close and validation on the same period take row locks; whichever starts first wins. Close and reopen take the fiscal year row `FOR NO KEY UPDATE`, so a validation's key checks on it never wait.
- C10.10: `core.period_close(period_id)` and `core.period_reopen(period_id, reason)`: caller `finance_manager`.

## Error codes

Code · HTTP · message.

- SYNC-ECR-00 · 403 · Validated records can't change; use a reversal
- SYNC-ECR-01 · 422 · Debit and credit differ by x
- SYNC-ECR-02 · 422 · An entry needs at least two lines
- SYNC-ECR-03 · 422 · Account x can't take entries (inactive or has sub-accounts)
- SYNC-ECR-04 · 422 · Account x needs a customer or supplier
- SYNC-ECR-05 · 422 · Add the piece reference
- SYNC-ECR-06 · 409 · Month x is closed; date it in y
- SYNC-ECR-07 · 409 · No open fiscal year for this date
- SYNC-ECR-08 · 422 · Date is after today
- SYNC-ECR-09 · 409 · This draft changed since you opened it; reload it
- SYNC-ECR-10 · 409 · Wrong state for this action (e.g. already validated)
- SYNC-ECR-11 · 409 · Already reversed, or a reversal is pending
- SYNC-ECR-12 · 422 · Reversals and opening entries can't be reversed
- SYNC-ECR-13 · 422 · A bank or cash entry must use the journal's account x
- SYNC-ECR-14 · 422 · At most 500 lines per entry
- SYNC-ECR-15 · 409 · Blocked by: … (plugin checks)
- SYNC-ECR-16 · 422 · A reversal keeps its entry's journal and lines, sides swapped
- SYNC-ECR-17 · 422 · x is inactive; reactivate it first
- SYNC-ECR-18 · 422 · Amounts have at most 2 decimals
- SYNC-ECR-19 · 422 · Line x needs an account and one amount, debit or credit
- SYNC-PER-01 · 409 · Drafts still dated in this month: …
- SYNC-PER-02 · 409 · Close earlier months first
- SYNC-PER-03 · 409 · Only the latest closed month can reopen
- SYNC-PER-04 · 422 · A reason is required
- SYNC-PER-05 · 409 · Blocked by: … (plugin close checks)
- SYNC-PER-06 · 409 · This month has not ended yet

## Tests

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
- [C8-12] a plugin draft check that returns `block` with no message → validation refused (`SYNC-ECR-15`, "Blocked by: check stub"), nothing posted.
- [C8-13] a draft with a line on a party deactivated after it was made → submit refused (`SYNC-ECR-17`, naming the party).
- [C8-14] entries numbered 42, 1000, 10000 and 123456 → `OD-0042`, `OD-1000`, `OD-10000`, `OD-123456`.
- [C8-15] a maker later promoted to Finance manager cannot reject their own draft (`SYNC-PERM-02`).
- [C9-1] a reversal draft has swapped lines and the same totals.
- [C9-2] reversing an entry that has a posted or pending reversal → refused.
- [C9-3] after posting, the trial balance equals the one before the original was posted.
- [C9-4] reversing an entry with an active match → refused, naming the match (an invoice allocation: F4-32; a bank group: F5-20).
- [C9-5] reversing a reversal → refused.
- [C9-6] reversing an opening entry → refused.
- [C9-7] reversing an entry from a closed month → a draft dated today, which validates.
- [C9-8] reversing an entry with TVA lines in a locked TVA period → validates (dated today); its lines are items of the current return.
- [C9-9] two accountants reverse one entry at the same moment, before either commits → one draft is created; the other gets `SYNC-ECR-11`.
- [C9-10] a reversal draft with changed amounts, or another journal → submit refused (`SYNC-ECR-16`); mirrored again with a new label → validates; changed after submit by a superuser → validation refused (`SYNC-ECR-16`).
- [C10-1] an entry dated in a closed month → refused, even from the engine.
- [C10-2] close with a pending draft → refused; the message lists the drafts.
- [C10-3] reopen without a reason → refused; reopening March while April is closed → refused.
- [C10-4] close blocked by a plugin check → refused; the message lists the plugin's blockers.
- [C10-5] closing the current month before its last day → refused.
- [C10-6] a validation waiting on a month that a concurrent close then closes → `SYNC-ECR-06`; a close waiting on a validation then succeeds with the entry posted.
- [C10-7] a close starting while a validation holds its month, before the validation numbers its entry → both succeed, no deadlock.
