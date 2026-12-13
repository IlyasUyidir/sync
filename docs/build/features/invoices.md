# Invoices, payments, matching

Touches: `core/ledger.md`, `core/rules-engine.md`, `features/tva.md`

SQL: `inv`

## F4 Invoices, payments, matching

- F4.1: Invoice kinds: `sale`, `sale_credit` (credit note we issue), `purchase`, `purchase_credit`.
- F4.2: Header: party; invoice date (the document's date); due date; posting date (the entry date); supplier number; notes.
- F4.3: Due date default = invoice date + the party's payment terms; editable 0–120 days after the invoice date, up to 180 with the party's `sector_decree_ref` (`SYNC-INV-16`).
- F4.4: Posting date default = invoice date; if that date is in no open period (a closed one, or outside every fiscal year) or in a locked TVA period: the first day on or after it that is in an open period and on or after `tva.first_unlocked_day()` (null: no TVA lock, no limit); no such day → the invoice date stays and submit refuses it. A date in an open period and in no validated return's period (`tva.is_filed`) stays, even before a later locked one. No TVA lock is read while the `tva` plugin is not installed.
- F4.5: Supplier number: required for `purchase` and `purchase_credit`, absent otherwise; unique per supplier among invoices neither `cancelled` (F4.41, so also credited in full) nor with a discarded draft (`SYNC-INV-02`), checked under an advisory lock on the party.
- F4.6: Items: description, quantity (> 0, 3 decimals), unit price (≥ 0), discount % (0–100), an active TVA code, when written and again at submit (a credit note keeps its invoice's, F4.22), account (sales under `71`, purchases under `6`) (`SYNC-INV-17`).
- F4.7: Item HT = `round(quantity × unit_price × (1 − discount_pct / 100), 2)` per item.
- F4.8: Invoice total must be above 0 (`SYNC-INV-11`).
- F4.9: Asset purchases: a `PUR_ASSET` draft (4481 with the party) from the Inbox, matched like any party line.
- F4.10: A document mixing supplies and an asset gives a purchase invoice plus a `PUR_ASSET` draft; the duplicate-piece warning is expected.
- F4.11: Writing or changing an invoice regenerates its draft with the engine, dated on the posting date, at the TVA rates of the invoice date (a credit note: of the credited invoice's date): journal `VTE` or `ACH`, base line per (account, code), tax line per code, one TTC line on 3421 or 4411 with the party; `meta.inv`.
- F4.12: Invoice draft lines (account, party, label, TVA code, amounts), journal or date edited by hand → submit refused (`SYNC-INV-05`).
- F4.13: Purchases: a code's tax may be the printed amount (`inv.tax_override`, purchase kinds only, C6.38).
- F4.14: Supplier without ICE → not deductible, whatever the `deductible` flag: TTC on the expense, no 34552 line, badge.
- F4.15: A purchase has a `deductible` flag (default true; always true on sales); false → not deductible as F4.14. A purchase credit note gives back a deduction only if its purchase's entry has a deductible tax line (F6.24): its own flag follows, whatever is given.
- F4.16: An invoice and its items cannot change once its draft is submitted (`SYNC-INV-01`); editable again only after reject or withdraw; never once posted.
- F4.17: A sale validates only if `core.company_ready_for_sales()` returns nothing (`SYNC-INV-06`) and a professional customer has an ICE (`SYNC-INV-07`); checked at submit and approve, and again when it is numbered (F4.47).
- F4.18: An individual customer needs no ICE; none is printed.
- F4.19: Sale numbering: `FAC-2025-0006`; sale credit notes (`sale_credit`) `AV-2025-0001`; per series and fiscal year of the posting date (the year shown is that fiscal year's label), gapless, given at validation from `inv.number_counter`. Purchases and purchase credit notes get no number of ours: the supplier number is their reference. From 10000 on the number stays whole (`FAC-2025-10000`).
- F4.20: A sale or credit note dated before the last numbered one of its series (the one with the highest number in its fiscal year) → warning `inv_date_order` at submit, never a refusal.
- F4.21: At numbering, seller and customer details are snapshotted in `inv.invoice_snapshot`: seller = the company's `name`, `legal_form`, `address`, `city`, `ice`, `if_number`, `rc_number`, `tp_number`, `cnss_number`, `capital`, `phone`, `email`; customer = the party's `name`, `is_professional`, `ice`, `if_number`, `rc_number`, `address`, `city`. Reprints use the snapshot.
- F4.22: A credit note references one posted invoice of the same party that is not `cancelled` (by a reversal, or by other credit notes): a `sale_credit` a `sale`, a `purchase_credit` a `purchase`, never a credit note (`SYNC-INV-15`). Each item names a line of the credited invoice, a line at most once per credit note, and copies its description, TVA code, account and discount; its quantity and unit price are at most that line's, and its HT at most what the other credit notes leave of that line's HT (`SYNC-INV-17`). Total credited never exceeds the invoice TTC (`SYNC-INV-03`, with the remaining amount): when made and at submit, counting credit notes posted or submitted; at validation, counting those posted; at submit and validation under an advisory lock on the credited invoice. A reversed credit note counts for nothing.
- F4.23: A sale or credit note entry is never reversed: it is cancelled by a credit note (`SYNC-INV-04`).
- F4.24: A purchase or purchase credit entry can be reversed; the invoice becomes `cancelled`.
- F4.25: "Record payment" from one or more `sale` or `purchase` invoices of one party: `CUST_PAY` / `SUPP_PAY` (bank) or `CUST_PAY_CASH` / `SUPP_PAY_CASH`, never a `compensation` (`SYNC-INV-14`, F4.28); each planned allocation defaults to its invoice's open amount; the amount defaults to their sum and may exceed it (F4.40) but not fall below it (`SYNC-INV-19`); planned allocation in `meta.inv.allocate`; matches created when the payment entry is validated.
- F4.26: Payment evidence: method `transfer`, `cheque`, `card`, `bill`, `compensation` or `cash`, stored in `inv.payment`.
- F4.27: Proof: cheque number, transfer reference, bill number or card authorisation number in `reference` (`SYNC-INV-13`); `compensation` needs the signed agreement attached (`offset_doc_id`, a document that exists).
- F4.28: A cash journal takes only `cash`; a general journal (`OD`) only `compensation`, which moves no money, posted by hand with its evidence added (F4.30); a bank journal the other methods (`SYNC-INV-14`).
- F4.29: TVA reads payment evidence from `inv.payment`; a payment counts as cash for the cash limits when its journal is a cash journal, so with or without its row (F4.28, F4.48).
- F4.30: A payment posted by hand gets its record through `inv.payment_evidence_add` (same checks as `inv_payment_evidence`; audited, category `plugin`; refused if a row exists, `SYNC-INV-12`).
- F4.31: Manual matching: a debit line and a credit line of the same party on the same collective account, with an amount (`SYNC-INV-08`).
- F4.32: Partial matching is allowed; never beyond a line's remaining amount (`SYNC-INV-09`), checked under an advisory lock on the party.
- F4.33: Unmatching adds an `unmatch` row pointing at the match, with a reason; nothing is edited.
- F4.34: Matching writes no ledger line and never changes a balance.
- F4.35: Not matchable: lines in journal `AN`, lines of reversed entries or of entries with a live reversal draft, lines of reversals (`SYNC-INV-20`).
- F4.36: An allocation's date (`on_date`): a match's = the later `entry_date` of its two lines; an unmatch's = `core.today()` when written; set by the BEFORE INSERT trigger.
- F4.37: Advance: "Record advance" (`inv.advance_draft`) posts `CUST_ADVANCE` (bank → 4421, full amount, with its TVA code), with payment evidence as F4.26–F4.28; its 4421 line keeps its TVA code (`SYNC-INV-22`).
- F4.38: When the invoice exists, "Apply advance" (`inv.advance_apply`) posts `ADVANCE_APPLY` (4421 → 3421, same party), on an invoice whose items are all at the advance's TVA code (`SYNC-INV-21`); at validation its 4421 line is matched to the advance's line and its 3421 line to the invoice, as F4.49 does for a payment.
- F4.39: Cash to one supplier above the `tva.cash_limit` per day or per month → warning on a draft of a cash journal that TVA above the limit will not be deductible; the cash is counted as F6.17 (every cash journal entry to the supplier, with or without its `inv.payment` row).
- F4.40: An overpayment stays unapplied on the party, shows in the aged balance and can be matched later.
- F4.41: Statuses are computed, never stored: before posting from the draft (`draft`, `submitted`, `rejected`, `discarded`); after posting the first that applies, in this order: `cancelled` (entry reversed, or credit notes posted and not reversed for its whole TTC), `paid` (open amount 0), `overdue` (F4.42), `partly_paid` (open amount below its TTC minus its posted credit notes), `credited` (a posted credit note), `open`.
- F4.42: `overdue` = a `sale` or `purchase` with an open amount above 0 and a due date before `core.today()`, with days late.
- F4.43: Aged balance as of a date, customers (3421, 4421) or suppliers (4411, 4481), per party: not due, 1–30, 31–60, 61–90, 91–120, over 120 days past due, plus unapplied payments, advances or credits. Pinned to a seal (`upto_seal`), an entry or a reversal sealed after it stays out, and a match counts only when both its lines are in.
- F4.44: Each party's aged-balance total = its balance on its side's collective accounts at that date (customers debit minus credit, suppliers credit minus debit).
- F4.45: Open items live across fiscal years; AN lines never take part.
- F4.46: Party history: invoices, payments, open amount (of its invoices; unapplied money shows in the aged balance), average days to pay (from the invoice date to the match that paid it, over invoices paid in the 12 months up to `core.today()`), templates used.
- F4.47: Reaction `m_10_inv`: `meta.inv.invoice_id` on a `sale` or `sale_credit` → on a `sale`, F4.17 again; next number, `inv.invoice_number` row, `inv.invoice_snapshot` row.
- F4.48: Reaction `m_10_inv`: `meta.inv.payment` → one `inv.payment` row; the method is `cash` exactly when the entry's journal kind is `cash` (`SYNC-INV-14`).
- F4.49: Reaction `m_10_inv`: `meta.inv.allocate` → `inv.allocation` rows (source `payment`): for each planned line, the entry's own line on the same account and party, on the other side, matched for the planned amount.
- F4.50: `inv.allocation` BEFORE INSERT for a match: both lines on the same collective account and party; debit line has a debit, credit line a credit; neither in journal `AN`; neither entry reversed nor a reversal; amount ≤ what remains on each line. With the `tva` plugin, a match or unmatch takes the `tva` lock shared (F6.39).
- F4.51: `inv.allocation` BEFORE INSERT for an unmatch: target is an active match (`SYNC-INV-18`); same lines and amount; reason required (`SYNC-PER-04`).
- F4.52: Draft check `inv_consistency` (block, modes `submit` and `approve`): invoice draft lines, journal and date equal what F4.11 gives for its items; credit note as F4.22; sale needs `core.company_ready_for_sales()` and a professional customer's ICE; supplier number free.
- F4.53: Draft check `inv_payment_evidence` (block): a payment draft with `meta.inv.payment` follows F4.27 and F4.28, and an advance keeps its TVA code (F4.37).
- F4.54: Draft check `inv_cash_limit` (warn): F4.39.
- F4.55: Draft check `inv_reverse` (block, mode `reverse`, and mode `approve` for a reversal draft): target entry belongs to a `sale` or `sale_credit` (`SYNC-INV-04`), or a line of it is in an active match (`SYNC-INV-10`).
- F4.56: `inv.v_allocation_active`: match rows with no unmatch row.
- F4.57: `inv.v_invoice`: invoice with number, HT, TVA (lines under 4455 and 3455), TTC (from draft or entry lines), open amount, status, `days_late`.
- F4.58: `inv.v_open_item`: lines on collective accounts across all years, excluding journal `AN`, reversed entries and reversals; with matched amount, open amount, due date (the invoice's, else entry date + party terms).
- F4.59: `inv.invoice_create(invoice jsonb)`: caller `accountant`; invoice, items and draft; `sale` or `purchase` only.
- F4.60: `inv.invoice_update(id, draft_version, invoice jsonb)`: caller `accountant` (maker); replaces header and items and calls `core.draft_regenerate`, on its template's journal.
- F4.61: `inv.credit_note_create(invoice_id, note jsonb)`: caller `accountant`; `note` holds the header (invoice date, due date, posting date, supplier number of a purchase credit, notes, document) and `items` (credited line, quantity, unit price; every line in full when absent).
- F4.62: `inv.payment_draft(party_id, allocate jsonb, method, reference, instrument_date, offset_doc_id, date, journal, amount)`: caller `accountant`; `allocate` = `[{invoice_id, amount}]`.
- F4.63: `inv.payment_evidence_add(entry_id, method, reference, instrument_date, offset_doc_id)`: caller `accountant`.
- F4.64: `inv.allocate(debit_line_id, credit_line_id, amount)` and `inv.unmatch(allocation_id, reason)`: caller `accountant`.
- F4.65: `inv.aged_balance(as_of, side, upto_seal)` and `inv.party_history(party_id)`: caller books readers.
- F4.66: Reaction `m_10_inv`: a posted credit note is matched to the credited invoice's party line (source `credit`) up to what remains on it; the rest stays unapplied on the party.
- F4.67: In modes `approve` and `reverse` a check raises its blocker's own code; in mode `submit` each blocker is listed (`SYNC-ECR-15`), its message ending with its code.
- F4.68: `inv.advance_draft(party_id, amount, tva_code, method, reference, instrument_date, offset_doc_id, date, journal)` and `inv.advance_apply(invoice_id, advance_line_id, amount, date)`: caller `accountant`.

## Error codes

Code · HTTP · message.

- SYNC-INV-01 · 409 · This invoice can't change once submitted
- SYNC-INV-02 · 409 · Supplier number x already booked for this supplier
- SYNC-INV-03 · 422 · Credit note exceeds what remains to credit (x)
- SYNC-INV-04 · 409 · An issued invoice is cancelled by a credit note, not a reversal
- SYNC-INV-05 · 409 · Lines were edited by hand; regenerate them from the invoice
- SYNC-INV-06 · 422 · Company profile is missing x
- SYNC-INV-07 · 422 · Customer x needs an ICE
- SYNC-INV-08 · 422 · Lines must belong to the same party and account
- SYNC-INV-09 · 422 · Amount is more than what remains to match (x)
- SYNC-INV-10 · 409 · Line is matched (allocation x); unmatch it first
- SYNC-INV-11 · 422 · Invoice total must be above 0
- SYNC-INV-12 · 409 · This payment already has its evidence
- SYNC-INV-13 · 422 · Add the payment proof: x
- SYNC-INV-14 · 422 · Method x doesn't fit journal y
- SYNC-INV-15 · 422 · A credit note needs a posted x of the same party, not cancelled
- SYNC-INV-16 · 422 · Due date must be within x days of the invoice date
- SYNC-INV-17 · 422 · Item x: y
- SYNC-INV-18 · 409 · Allocation x is not an active match
- SYNC-INV-19 · 422 · Allocations exceed the payment amount (x)
- SYNC-INV-20 · 422 · Line x can't be matched: opening entry, reversed entry or reversal
- SYNC-INV-21 · 422 · An advance at x settles only items at x
- SYNC-INV-22 · 422 · An advance needs its TVA code

## Tests

- [F4-1] a sale with T20 and T10 items → one base line per (account, code), one 4455 line per code, one 3421 TTC line with the party.
- [F4-2] invoice numbers are given at validation; a rejected invoice validated later leaves no gap.
- [F4-3] an invoice cannot change once its draft is submitted, nor once it is posted, nor by another accountant; an item never moves out of a posted invoice.
- [F4-4] a payment with a planned allocation creates the matches at validation; the invoice becomes `paid`.
- [F4-5] a partial payment → `partly_paid` with the right open amount.
- [F4-6] an overpayment shows as unapplied in the aged balance.
- [F4-7] aged balance per party = party balance on its side's collective accounts at the same date, customers and suppliers; due 30, 31, 60, 90, 120, 121 days → 1–30, 31–60, 31–60, 61–90, 91–120, over 120.
- [F4-8] reversing a sale or a sale credit note entry → refused with `SYNC-INV-04`.
- [F4-9] a credit note above the remaining amount → refused, with the remaining amount.
- [F4-10] a supplier without ICE → no 34552 line; TTC on the expense; `deductible` false → the same; a printed TVA of 20,01 → 34552 at 20,01; the credit note of a purchase without deduction gives back no TVA, whatever the supplier became.
- [F4-11] a duplicate supplier number for one supplier → refused.
- [F4-12] `overdue` follows the due date and `core.today()`.
- [F4-13] validating a sale while the company ICE is missing → refused.
- [F4-14] unmatching adds a row and leaves the match row unchanged.
- [F4-15] submitting a sale dated 10/06 after FAC-0006 dated 12/06 → warning, not refusal; numbered 12/06 then 10/06, a sale of 11/06 → no warning.
- [F4-16] changing a customer's address after numbering leaves the invoice PDF unchanged.
- [F4-17] an advance applied to an invoice: 3421 shows the invoice settled by the advance plus the balance payment; 4421 is back to 0; a T10 advance on a T20 invoice → `SYNC-INV-21`; an advance draft whose 4421 line lost its code → `SYNC-INV-22` at submit.
- [F4-18] a cheque payment without its number → refused at submit; a compensation as a bank payment → `SYNC-INV-14`; its evidence on an OD entry without the signed agreement, or naming no document → `SYNC-INV-13`.
- [F4-19] an invoice draft whose lines, label or date were edited by hand → submit refused with `SYNC-INV-05`; its journal edited by hand → the update puts it back.
- [F4-20] one transfer paying two invoices, the second partly → one payment entry, two matches; statuses `paid` and `partly_paid`.
- [F4-21] an invoice dated in a closed month or a locked TVA period → posting date = first day in an open month after the last TVA lock; invoice date unchanged.
- [F4-22] a sale to an individual validates without ICE; its PDF prints no customer ICE.
- [F4-23] a supplier number reused after the earlier invoice was cancelled (reversed, or credited in full), or its draft discarded → allowed.
- [F4-24] matching lines of two different parties → `SYNC-INV-08`.
- [F4-25] an invoice with total 0 → `SYNC-INV-11`.
- [F4-26] one document giving a purchase invoice and a `PUR_ASSET` draft → both submit; the duplicate-piece warning is shown.
- [F4-27] quantity 0,333 at 3,00 → item HT 1,00; two items of 0,15 at 10 % off → HT 0,28, and their credit note keeps the discount.
- [F4-28] a second payment on a paid invoice, or a manual match above a line's remaining amount → `SYNC-INV-09`.
- [F4-29] two credit notes of 600,00 on an invoice of 1 000,00 submitted at the same moment → one submits, the other gets `SYNC-INV-03`.
- [F4-30] two payments each planning 700,00 on an invoice of 1 000,00 validated at the same moment → one posts, the other gets `SYNC-INV-09`.
- [F4-31] matching an AN line, a line of a reversed entry or a line of a reversal → refused.
- [F4-32] reversing a purchase → `cancelled`, its supplier number free again; reversing a matched purchase → `SYNC-INV-10`.
- [F4-33] evidence added to a hand-posted payment → one `inv.payment` row and one `plugin` audit row; a second add → `SYNC-INV-12`.
- [F4-34] a due date 150 days after the invoice date → `SYNC-INV-16` without the party's `sector_decree_ref`, accepted with it.
- [F4-35] cash to one supplier above the daily limit → warning on the draft, never a refusal; 4 000,00 cash by hand without its record, then 4 000,00 through a payment the same day → the warning.
- [F4-36] a credit note item above its credited line → `SYNC-INV-17`; a line twice in one note, or more than its HT over the notes → `SYNC-INV-17`; a credit note on an unposted invoice, on a credit note or on a cancelled purchase → `SYNC-INV-15`.
- [F4-37] a credit note of 200,00 on a sale of 1 000,00 → open 800,00, `credited`; a payment of 300,00 then → `partly_paid`, open 500,00.
- [F4-38] a sale dated 31/12/2025 posted on 01/01/2026 → `FAC-2026-0001`, at the T14 rate of 31/12/2025; its credit note of 02/01/2026 at the same rate.
- [F4-39] a cheque on a cash journal → refused at submit with `SYNC-INV-14`.
- [F4-40] a purchase credit note keeps its own supplier number and gets no `AV` number.
- [F4-41] party history: an invoice dated 10/01 paid 200,00 on 10/02 and 800,00 on 10/05 → 120 days to pay.
- [F4-42] a deactivated TVA code → refused on a new invoice (`SYNC-INV-17`), and at submit on an invoice made before; a credit note of an invoice made before keeps it.
- [F4-43] a purchase with a reversal requested → a new match on it is refused (`SYNC-INV-20`); the reversal then posts.
- [F4-44] a match that appeared after a reversal was requested → the reversal's validation is refused (`SYNC-INV-10`).
- [F4-45] the sale counter at 9999 → the next sale is `FAC-2025-10000`.
- [F4-46] a purchase credited in full, the match undone and the credit note reversed → open again, creditable again for its whole TTC.
- [F4-47] an aged balance pinned to a seal → a payment or a reversal sealed after it is left out.
- [F4-48] `SALE` published with its tax on 44551 → `v_invoice` gives HT 100,00, TVA 20,00, TTC 120,00.
- [F4-49] an accountant, a finance manager and an auditor read `inv.v_open_item`.
- [F4-50] June's return validated, May open → an invoice dated 15/05 is posted on 15/05; one dated 15/06 on 01/07.
- [F4-51] the company ICE cleared after a sale passed its checks and before it is numbered → `SYNC-INV-06`, no number.
