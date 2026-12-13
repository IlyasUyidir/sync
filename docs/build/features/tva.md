# TVA returns

Touches: `features/invoices.md`, `features/exports.md`

SQL: `tva`

## F6 TVA

- F6.1: Settings are rows of `tva.setting (valid_from, regime, periodicity, option_declared_on)`, `valid_from` on a month's first day, in the future (`SYNC-TVA-05`), one row per `valid_from`. Before the first row applies: `encaissements`, `monthly`.
- F6.2: Regime `encaissements` (default) or `debits`; `debits` requires `option_declared_on`, the date the option was declared to the DGI, on or before `core.today()` (`SYNC-TVA-11`).
- F6.3: Periodicity `monthly` or `quarterly`; a change applies only from the first month start on or after a fiscal year start (`SYNC-TVA-05`), the next year starting the day after the latest one ends; `quarterly` refused when the taxable sales (F6.60) of the fiscal year before the one of `valid_from` reached 1 000 000 MAD (`SYNC-TVA-06`); below that, and in the first fiscal year, the setting decides.
- F6.4: Deadline: filed, and any TVA due paid, by the deadline of the `tva.deadline_rule` row in force at `period_to`: in the month `months_after` months after the period's last month, on `day_of_month` (null or past that month's end: its last day); seeded `months_after` 1, `day_of_month` null, so the last day of the month after the period.
- F6.5: Cash limits (`tva.cash_limit`): 5 000 MAD TTC per calendar day and 50 000 MAD per calendar month, per supplier, with `valid_from`; `over_limit` `whole` (default: all the payment's TVA lost) or `excess` (only the share above the limit); the limits apply to every supplier.
- F6.6: Excluded expenses: account prefixes in `tva.nondeductible_prefix`; seeded with missions and receptions only (6143).
- F6.7: Account roles (`tva.account_role`): 4455 `collected`, 34552 `deductible_goods`, 34551 `deductible_assets`, 4456 `due`, 3456 `credit`; a role covers the account and its sub-accounts.
- F6.8: An item = one source of TVA with date, code, base, tax: a ledger line or an `inv.allocation` row.
- F6.9: Collected under `debits`: tax lines on 4455 and their base lines, by entry date.
- F6.10: Collected under `encaissements`: payment allocations on sale invoices, at the allocation's date (F4.36); per (section, code): tax = `round(settled × code tax / TTC, 2)` − tax already counted for the invoice and code, where settled = what payments and applied advances have settled on the invoice by this allocation, taken in allocation id order, at most the TTC; TTC and code tax net of credit notes matched to the invoice (each match takes the matched amount off the TTC and the credit note's share of it off each code, on both sides; a credit note of the invoice's side counts as one even when its items are all exempt); base likewise; credited in full (TTC 0), nothing more is due; a stored item keeps its figures. GUARD: cumulative, so an invoice's tax is declared exactly once whatever the rounding.
- F6.11: Allocations against credit notes are not items; a refund (a payment matched to a credit note) counts negative, as F6.10 on the credit note; an unmatch (its own `inv.allocation` row, F4.33) is an item of minus the base and tax of the match it undoes, at its own date; a match undone before a validated return stored its item is no item, nor is its unmatch.
- F6.12: Deductible, both regimes: payment allocations on purchases (an entry with a line on 4411 or 4481 and deductible tax lines: a purchase invoice, an asset purchase), as F6.10, at the allocation's date; only codes with a deductible tax line on the entry.
- F6.13: Every match that settles a sale or purchase is an item, at its date: a payment (entry in a bank or cash journal) or a settlement without money (a compensation); matches with a credit note (F6.11) and advance applications (F6.15) excepted.
- F6.14: Advances: a 4421 line with a `tax_code` in a bank or cash journal is an item at its entry date, both regimes: `tax = amount − round(amount / (1 + rate), 2)`, `base = amount − tax`, at the code's rate on its entry date.
- F6.15: Applying an advance (`ADVANCE_APPLY`) uses `round(applied × advance tax / advance amount, 2)` of the tax of the advance its 4421 line is matched to now. Under `encaissements` it is not an item and that share counts as already counted for the invoice (F6.10). Under `debits` it is a negative collected item of that share at the allocation's date, since the invoice's tax lines count in full (F6.9).
- F6.16: Entries with lines carrying a TVA code and no collective account line (cash sale, cash purchase, bank fee) are items at the entry date, both regimes; a base line is a deduction only next to a deductible tax line of its code.
- F6.17: Only entries in a cash journal count toward the cash limits, with or without their `inv.payment` row (F4.28): the cash they pay out to the supplier of their 4411 or 4481 line, or of their cash line (a cash purchase).
- F6.18: A supplier's cash payments are taken in order of entry date, then entry id; each one's allowance is the smaller of what the day limit and the month limit leave after the earlier ones (not below 0), with the limits in force at its date. A payment above its allowance has its deductible tax moved to `refused_tax`: all of it (`whole`), or `round(tax × (amount − allowance) / amount, 2)` per item (`excess`); earlier payments keep theirs. Listed as not deductible; once the return is validated Sync proposes a non-deductible TVA draft (F6.56). An unmatch of such a payment gives back the same share: its refused tax is negative.
- F6.19: A deductible allocation item whose payment entry, in a bank or cash journal, has no `inv.payment` row → `no_evidence`: listed, not counted and not stored, until `inv.payment_evidence_add`.
- F6.20: A deductible item is `expired` when the return's `period_to` is after the last day of the 12th month after its payment month (paid 15/05/2026: counted up to the return ending 31/05/2027): listed, not counted, not stored.
- F6.21: An invoice's regime is the one in force at its document date (its invoice date; a credit note: the credited invoice's; an entry not from `inv`: its entry date); its TVA is declared once, under that regime only.
- F6.22: A regime change applies to invoices dated from its start; older invoices stay under the old regime until settled.
- F6.23: Net = collected − deductible − credit carried in (the new credit of the return of the period just before, from its settlement entry); > 0 → TVA due; < 0 → new credit.
- F6.24: Supplier without ICE → no deduction, decided when the lines are made: the deductible tax lines of the entry stand, whatever the party later becomes; a draft with a deductible TVA line and a party without ICE is refused (`SYNC-TVA-14`), drafts excepted as F6.40.
- F6.25: Out-of-scope codes make no item.
- F6.26: TVA periods are calendar months or quarters, whatever the fiscal year; a quarter is cut where the periodicity changes (quarterly from 01/05: first period 01/05–30/06).
- F6.27: A return covers one TVA period of the settings in force (F6.26); `tva.prepare` refuses any other range, and a period with `period_to ≥ core.today()` (`SYNC-TVA-08`).
- F6.28: One return per period (`SYNC-TVA-04`); returns go in period order: once one exists, the next starts the day after the latest, once that one is validated (`SYNC-TVA-13`); both checked under a lock, so two prepares at once give one return. Preparing a period whose settlement draft was discarded gives its return a new draft.
- F6.29: Preparing lists every item not in a validated return and dated up to the period end, with its status (`counted`, `no_evidence`, `expired`); items dated before the period start are `late`; it returns the return, its draft, its figures and its warnings.
- F6.30: Under `encaissements`, payments with an open amount on 3421, 4411 or 4481 dated in the period are listed as warnings (`unmatched_payments`).
- F6.31: Items are found by `tva.candidates(period_to)`; nothing is stored before validation.
- F6.32: Preparing creates `tva.return` and its settlement draft with `core.draft_create_lines`, journal `OD`, dated `period_to`, `meta.tva` = `{return_id, kind: settlement}`.
- F6.33: Settlement lines, without TVA codes, one per TVA account the items sit on (an item with none: its role's account, else the role's first postable sub-account): D collected · C deductible goods · C deductible assets · C 3456 credit carried in · then C 4456 due, or D 3456 new credit; a negative figure flips its line's side; a zero line is left out.
- F6.34: "Refresh" (`tva.refresh`) discards the settlement draft and makes a new one from the candidates, only while it is `draft` or `rejected`, by its maker; the return keeps its id.
- F6.35: Validation = `finance_manager` validates the settlement draft.
- F6.36: Reaction `m_30_tva`: `meta.tva.kind = settlement` → recompute candidates, compare the settlement lines they give with the entry's lines (`SYNC-TVA-03` if different), insert `tva.return_item` rows (`counted` items, refused tax and `late` included; never `no_evidence` or `expired`), insert `tva.lock`. Other kinds make nothing.
- F6.37: Wall `tva_lock_wall` (BEFORE INSERT on `core.entry_line`): a line on a TVA account or with a `tax_code`, dated inside a `tva.lock` range → `SYNC-TVA-01`; 4456 and 3456 are not walled.
- F6.38: The settlement's own lines are inserted before its reaction writes the lock, so they pass the wall.
- F6.39: Advisory lock `tva`, transaction-level: the wall and every `inv.allocation` row take it shared; preparing a return takes it exclusive before its figures; a settlement takes it exclusive in its `tva_locked` check in mode `approve`, before any of its lines is inserted, and the reaction recomputes after it. GUARD: never shared then exclusive in one transaction (two such transactions deadlock).
- F6.40: Draft check `tva_codes` (block, modes `submit` and `approve`): a line on a TVA account without `tax_code` (`SYNC-TVA-02`); drafts with `meta.tva`, in journal `AN` and reversals excepted.
- F6.41: Draft check `tva_locked` (block, modes `submit` and `approve`): a line `tva_lock_wall` would refuse. Both checks list in mode `submit` and raise their own code in mode `approve` (F4.67).
- F6.42: `tva.first_unlocked_day()` = the day after the last locked TVA range; `tva.is_filed(d)` = `d` is inside a locked range.
- F6.43: Drill-down: figure → items → entry, invoice or allocation (`tva.v_item`).
- F6.44: Return document (F11) includes the relevé des déductions (`tva.v_releve_deductions`): per document, payment and code of the counted deductions, supplier name, IF, ICE, invoice number and date, description of goods, works or services (from the invoice items, else the entry label), HT, TVA, rate, payment method, reference and date.
- F6.45: Return document sections: sales by rate, exempt sales (with and without deduction), exports, suspension, deductions on goods and services, on assets, credit carried, TVA due or credit.
- F6.46: Validating is not filing: after filing on SIMPL the accountant records the filing date and receipt number (`tva.filing`), once (`SYNC-TVA-12`): the return validated first (`SYNC-TVA-09`), `filed_on ≤ core.today()` (`SYNC-TVA-10`).
- F6.47: "Record payment" (`tva.payment_draft`) creates a `TVA_PAY` draft of the TVA due, dated `core.today()`, `meta.tva` = `{return_id, kind: payment}`; refused until the return's filing is recorded (`SYNC-TVA-07`), and when nothing is due or a live or posted one exists (`SYNC-TVA-12`).
- F6.48: Return status (computed, `tva.v_return`): `preparing`, `submitted`, `validated`, `filed`, `paid` (posted `TVA_PAY` entries of the return cover its TVA due; paid on = the date of the one that completes it); `late` when not filed by the deadline, or when TVA due > 0 is not paid by it; a return with no TVA due is never late for payment.
- F6.49: Deadline alert on Home and TVA (`tva.v_next_deadline`): next return due and days left; orange from 7 days before, and when late.
- F6.50: Close check `tva_filed`, from the period of the first return on (earlier periods were filed outside Sync): a month ending a TVA period needs that period's return validated (monthly: every month; quarterly: the quarter's last month); filing not required.
- F6.51: A period that does not end on a month's last day (a stub) has no `tva_filed` check.
- F6.52: `tva.setting_add(valid_from, regime, periodicity, option_declared_on default null)`: caller `finance_manager`.
- F6.53: `tva.deadline_rule_add(valid_from, months_after, day_of_month)`, `tva.cash_limit_add(valid_from, per_day, per_month, over_limit)`, `tva.nondeductible_prefix_add(account_prefix, valid_from, label)`: caller `finance_manager`; one row per key.
- F6.54: `tva.prepare(period_from, period_to)` and `tva.refresh(return_id)` (maker): caller `accountant`.
- F6.55: `tva.payment_draft(return_id, journal)`: caller `accountant`; returns the `TVA_PAY` draft.
- F6.56: `tva.nonded_draft(return_id, account_no)`: caller `accountant`; the return validated (`SYNC-TVA-09`), with refused tax and no live or posted one (`SYNC-TVA-12`); a non-deductible TVA draft by `core.draft_create_lines`, journal `OD`, dated `core.today()`: D `account_no` (under 6) the refused total · C 34552 and C 34551 their refused tax, without TVA codes; `meta.tva` = `{return_id, kind: nonded}`.
- F6.57: `tva.record_filing(return_id, filed_on, receipt_ref)`: caller `accountant`.
- F6.58: `tva.v_return`: figures, credit carried in, TVA due or new credit, status, deadline, filing, payment, `late`; `tva.v_return_section`: base and tax by section and code. A validated return's figures come from its settlement entry.
- F6.59: A return whose settlement lines would all be 0 (nil return) has no draft: preparing it stores its items and its lock at once, under the lock of F6.39; it is `validated`.
- F6.60: Taxable sales (F6.3) = HT of posted lines under 71 with a TVA code of treatment `taxable`, `exempt_with_deduction`, `export` or `suspension`, credit minus debit (so net of credit notes), by entry date in that fiscal year.

## Error codes

Code · HTTP · message.

- SYNC-TVA-01 · 409 · TVA for period x is filed; date it in the current period
- SYNC-TVA-02 · 422 · TVA line needs a TVA code
- SYNC-TVA-03 · 409 · TVA figures changed since prepared; refresh the return
- SYNC-TVA-04 · 409 · A return for this period already exists (x)
- SYNC-TVA-05 · 422 · Setting changes apply from a future month start (periodicity: a year start)
- SYNC-TVA-06 · 422 · Sales reached 1 000 000 MAD last year: returns must be monthly
- SYNC-TVA-07 · 409 · Record the filing first (date and receipt)
- SYNC-TVA-08 · 422 · Prepare a whole month or quarter of the settings in force, once it is over
- SYNC-TVA-09 · 409 · Validate the return first
- SYNC-TVA-10 · 422 · Filing date can't be in the future
- SYNC-TVA-11 · 422 · The débits option needs its declaration date, on or before today
- SYNC-TVA-12 · 409 · This return already has its x, or needs none
- SYNC-TVA-13 · 409 · Returns go in period order: x comes next
- SYNC-TVA-14 · 422 · A supplier without ICE gives no TVA deduction

## Tests

- [F6-1] `debits`: June tax lines on 4455 make the June collected figure, by code.
- [F6-2] encaissements: a June invoice paid on 3 July is in the July return, pro-rata.
- [F6-3] deduction falls in the month of payment, in both regimes.
- [F6-4] supplier without ICE → no deduction; a hand 34552 line for him → `SYNC-TVA-14` at submit; a supplier losing its ICE after its invoice keeps that invoice's deduction.
- [F6-5] cash payments of 7 000 MAD TTC in a day to one supplier, `over_limit = whole` → all their TVA lost and listed, `TVA_NONDED` proposed.
- [F6-6] a carried credit reduces the TVA due; a negative net becomes a new credit.
- [F6-7] after validation, a TVA line dated in the period → refused.
- [F6-8] an item in a validated return is never offered again.
- [F6-9] a June payment matched in July after June is validated → in July's return, labelled `late`.
- [F6-10] figures changed between prepare and validate → validation refused.
- [F6-11] advance 12 000 TTC at T20 in May, invoice 30 000 TTC in June, balance paid in July → May tax 2 000, July tax 3 000, total 5 000; nothing counted twice.
- [F6-12] the deadline is the last day of the month after the period; `late` if not filed by it, not once filed by it.
- [F6-13] the month close is blocked until the period's return is validated; filing is not required to close.
- [F6-14] the settlement entry balances and its 4456 line equals the TVA due.
- [F6-15] a deduction paid on 15/05/2025 with no evidence until 2026 counts, `late`, in the May 2026 return and is `expired` for June 2026.
- [F6-16] after a switch to `debits` on 01/06, a May invoice paid in June counts once, under encaissements, in June; a June invoice counts at its entry date and not again when paid in July.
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
- [F6-27] a setting in the past or off a month start, a periodicity change off the first month start of a year (a year from 15/03: 01/04), `debits` without a declaration date or with one in the future → refused; `finance_manager` only.
- [F6-28] a second return for a period → `SYNC-TVA-04`; a period out of order, or after an unvalidated return → `SYNC-TVA-13`; a range that is not a TVA period → `SYNC-TVA-08`; a discarded settlement draft → preparing again gives the same return a new draft.
- [F6-29] two prepares of one period at the same moment → one return, the other `SYNC-TVA-04`.
- [F6-30] recording a filing before validation (`SYNC-TVA-09`), dated tomorrow (`SYNC-TVA-10`) or twice (`SYNC-TVA-12`), and a payment draft before the filing (`SYNC-TVA-07`) → refused.
- [F6-31] a cash sale (4455 line, no customer line) is an item at its entry date, under `encaissements` and under `debits`.
- [F6-32] a transfer of 7 000 MAD to one supplier keeps all its TVA.
- [F6-33] two cash payments of 3 000 MAD in one day → the second loses its TVA; 46 000 then 5 000 MAD in one month, under a 60 000 MAD day limit → the second loses its TVA.
- [F6-34] a 4455 line without TVA code → listed at submit with `SYNC-TVA-02`; a TVA line dated in a locked period → listed at submit, `SYNC-TVA-01` at validation.
- [F6-35] `tva.first_unlocked_day()` is null with no lock, the day after the last locked period after it; `inv` only.
- [F6-36] a credit note matched to its invoice makes no item and takes its code off the invoice's figures; a refund of a credit note counts negative.
- [F6-37] a settlement and a cash sale in its period validated at the same moment: settlement first → the sale gets `SYNC-TVA-01`; sale first → the settlement gets `SYNC-TVA-03`; never a deadlock; a settlement waiting for a TVA line under way has inserted none of its own lines.
- [F6-38] a return with TVA due, filed, is `late` once unpaid after its deadline; paid before it → `paid`, never late; a credit return filed on time is never late.
- [F6-39] `debits`: advance 12 000 TTC at T20 in May, invoice 30 000 TTC in June, advance applied in July → May 2 000, June 5 000, July −2 000.
- [F6-40] refresh of a submitted settlement → refused; by another accountant → refused; once withdrawn → the old draft discarded, a new one from the current figures, which validates.
- [F6-41] a `TVA_PAY` draft of the TVA due and a `TVA_NONDED` draft validate without being taken for a settlement; a second payment draft → `SYNC-TVA-12`.
- [F6-42] invoice 100,00 TTC at T20 (tax 16,67), advance 33,33 (tax 5,55), balance 66,67 → tax 11,12; the invoice's tax is declared exactly once.
- [F6-43] a deadline rule from 01/06 with `day_of_month` 20 → June's deadline is 20/07, late from 21/07; `finance_manager` only.
- [F6-44] quarterly from a fiscal year starting 01/05: May alone or the calendar quarter → `SYNC-TVA-08`; 01/05–30/06 is the period; its close check waits only at June; then 01/07–30/09.
- [F6-45] a period with only exempt sales is a nil return: validated when prepared, with no draft, its items stored and its lock written.
- [F6-46] `debits` from 01/06, May closed: an invoice dated 31/05 posted 01/06 is not in June and counts when paid in July.
- [F6-47] sub-accounts 44551 and 44552: a line on one without code → `SYNC-TVA-02`; a cash sale on 44551, a paid sale on 44552 and an advance → settled D 44551 400,00 (the advance on the first postable one), D 44552 100,00; walled once locked.
- [F6-48] an asset purchase (`PUR_ASSET`) paid → `deductible_assets` item, settled on 34551.
- [F6-49] a sale settled by a compensation (OD) → item at its date.
- [F6-50] 4 000 MAD cash by hand with no record, then 4 000 MAD through an invoice payment the same day → the second loses its TVA; a cash purchase (`PUR_CASH`) of 6 000 MAD TTC → its TVA lost, its supplier on the relevé.
- [F6-51] a June sale paid and declared, its payment undone and the sale credited in full in July → July collected −200,00.
- [F6-52] a purchase at T20 and EXO, its EXO item credited before any payment → nothing deducted; paid later → the T20 tax in full.
- [F6-53] cash above the day limit, the payment undone in its month → no item; undone after its return → its refused tax given back too.
- [F6-54] `debits`: an application unmatched from a T20 advance and matched to a T10 one → the T10 share.
- [F6-55] a June payment moved from one invoice to another in July before June is declared → June counts it once, July nothing.
- [F6-56] a match under way while a nil return is prepared → the prepare waits, then gives a settlement draft.
