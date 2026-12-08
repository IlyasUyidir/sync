# Invoices, payments, matching

Touches: `core/rules-engine.md`, `features/tva.md`

SQL: `inv` (to write)

## F4 Invoices, payments, matching

- F4.1: Invoice kinds: `sale`, `sale_credit` (credit note we issue), `purchase`, `purchase_credit`.
- F4.2: Header: party; invoice date (the document's date); due date; posting date (the entry date); supplier number; notes.
- F4.3: Due date default = invoice date + the party's payment terms; editable 0–120 days after the invoice date, up to 180 with the party's `sector_decree_ref`.
- F4.4: Posting date default = invoice date; if that date is in a closed period or a locked TVA period: the first day that is in an open period and on or after `tva.first_unlocked_day()`.
- F4.5: Supplier number: required for `purchase` and `purchase_credit`, absent otherwise; unique per supplier among invoices not `cancelled` (`SYNC-INV-02`), checked under an advisory lock on the party.
- F4.6: Items: description, quantity (> 0, 3 decimals), unit price (≥ 0), discount % (0–100), TVA code, account (sales under `71`, purchases under `6`).
- F4.7: Item HT = `round(quantity × unit_price × (1 − discount_pct / 100), 2)` per item.
- F4.8: Invoice total must be above 0 (`SYNC-INV-11`).
- F4.9: Asset purchases: a `PUR_ASSET` draft (4481 with the party) from the Inbox, matched like any party line.
- F4.10: A document mixing supplies and an asset gives a purchase invoice plus a `PUR_ASSET` draft; the duplicate-piece warning is expected.
- F4.11: Writing or changing an invoice regenerates its draft with the engine: journal `VTE` or `ACH`, base line per (account, code), tax line per code, one TTC line on 3421 or 4411 with the party; `meta.inv`.
- F4.12: Invoice draft lines edited by hand → submit refused (`SYNC-INV-05`).
- F4.13: Purchases: a code's tax may be the printed amount (`inv.tax_override`, purchase kinds only, C6.38).
- F4.14: Supplier without ICE → not deductible: TTC on the expense, no 34552 line, badge.
- F4.15: A purchase or purchase credit has a `deductible` flag (default true; always true on sales); false → not deductible as F4.14.
- F4.16: An invoice and its items cannot change once its draft is submitted (`SYNC-INV-01`); editable again only after reject or withdraw.
- F4.17: A sale validates only if `core.company_ready_for_sales()` returns nothing (`SYNC-INV-06`) and a professional customer has an ICE (`SYNC-INV-07`).
- F4.18: An individual customer needs no ICE; none is printed.
- F4.19: Sale numbering: `FAC-2025-0006`; credit notes `AV-2025-0001`; per series and fiscal year, gapless, given at validation from `inv.number_counter`.
- F4.20: A sale or credit note dated before the last numbered one of its series → warning `inv_date_order` at submit, never a refusal.
- F4.21: At numbering, seller and customer details are snapshotted in `inv.invoice_snapshot`; reprints use the snapshot.
- F4.22: A credit note references one posted invoice of the same party; items copied and may be reduced; total credited never exceeds the invoice TTC (`SYNC-INV-03`, with the remaining amount).
- F4.23: A sale or credit note entry is never reversed: it is cancelled by a credit note (`SYNC-INV-04`).
- F4.24: A purchase invoice entry can be reversed; the invoice becomes `cancelled`.
- F4.25: "Record payment" from one or more invoices of one party: `CUST_PAY` / `SUPP_PAY` (bank) or `CUST_PAY_CASH` / `SUPP_PAY_CASH`; amount defaults to the open amount; planned allocation in `meta.inv.allocate`; matches created when the payment entry is validated.
- F4.26: Payment evidence: method `transfer`, `cheque`, `card`, `bill`, `compensation` or `cash`, stored in `inv.payment`.
- F4.27: Proof: cheque number, transfer reference or bill number in `reference`; `compensation` needs the signed agreement attached (`offset_doc_id`).
- F4.28: `cash` only on a cash journal; bank journals need a non-cash method.
- F4.29: TVA reads the payment method from `inv.payment`, never from the journal.
- F4.30: A payment posted by hand gets its record through `inv.payment_evidence_add` (same checks as `inv_payment_evidence`; audited, category `plugin`; refused if a row exists).
- F4.31: Manual matching: a debit line and a credit line of the same party on the same collective account, with an amount (`SYNC-INV-08`).
- F4.32: Partial matching is allowed; never beyond a line's remaining amount (`SYNC-INV-09`), checked under an advisory lock on the party.
- F4.33: Unmatching adds an `unmatch` row pointing at the match, with a reason; nothing is edited.
- F4.34: Matching writes no ledger line and never changes a balance.
- F4.35: Not matchable: lines in journal `AN`, lines of reversed entries, lines of reversals.
- F4.36: An allocation's date = the later `entry_date` of its two lines.
- F4.37: Advance: "Record advance" posts `CUST_ADVANCE` (bank → 4421, full amount, with its TVA code).
- F4.38: When the invoice exists, "Apply advance" posts `ADVANCE_APPLY` (4421 → 3421, same party); that line is matched to the invoice like a payment.
- F4.39: Cash to one supplier above the `tva.cash_limit` per day or per month → warning on the payment draft that TVA above the limit will not be deductible.
- F4.40: An overpayment stays unapplied on the party, shows in the aged balance and can be matched later.
- F4.41: Statuses are computed, never stored: before posting from the draft (`draft`, `submitted`, `rejected`, `discarded`); after posting `open`, `partly_paid`, `paid`, `overdue`, `credited`, `cancelled`.
- F4.42: `overdue` = open and due date before `core.today()`, with days late.
- F4.43: Aged balance as of a date, customers (3421) or suppliers (4411, 4481), per party: not due, 1–30, 31–60, 61–90, 91–120, over 120 days past due, plus unapplied payments or credits.
- F4.44: Each party's aged-balance total = its balance on the collective account at that date.
- F4.45: Open items live across fiscal years; AN lines never take part.
- F4.46: Party history: invoices, payments, open amount, average days to pay over 12 months, templates used.
- F4.47: Reaction `m_10_inv`: `meta.inv.invoice_id` on a `sale` or `sale_credit` → next number, `inv.invoice_number` row, `inv.invoice_snapshot` row.
- F4.48: Reaction `m_10_inv`: `meta.inv.payment` → one `inv.payment` row; the method is `cash` exactly when the entry's journal kind is `cash`.
- F4.49: Reaction `m_10_inv`: `meta.inv.allocate` → `inv.allocation` rows (source `payment`) from the entry's collective line to each planned invoice line.
- F4.50: `inv.allocation` BEFORE INSERT for a match: both lines on the same collective account and party; debit line has a debit, credit line a credit; neither in journal `AN`; neither entry reversed nor a reversal; amount ≤ what remains on each line.
- F4.51: `inv.allocation` BEFORE INSERT for an unmatch: target is an active match; same lines and amount; reason required.
- F4.52: Draft check `inv_consistency` (block): invoice draft lines equal `core.engine_lines` for its items; credit note total ≤ remaining; sale needs `core.company_ready_for_sales()` and a professional customer's ICE; supplier number free.
- F4.53: Draft check `inv_payment_evidence` (block): payment draft on a bank journal needs a non-cash method and its reference; `compensation` needs the signed agreement; `cash` only on a cash journal.
- F4.54: Draft check `inv_cash_limit` (warn): F4.39.
- F4.55: Draft check `inv_reverse` (block, mode `reverse`): target entry belongs to a `sale` or `sale_credit`, or a line of it is in an active match.
- F4.56: `inv.v_allocation_active`: match rows with no unmatch row.
- F4.57: `inv.v_invoice`: invoice with number, HT, TVA, TTC (from draft or entry lines), open amount, status, `days_late`.
- F4.58: `inv.v_open_item`: lines on collective accounts across all years, excluding journal `AN`, reversed entries and reversals; with matched amount, open amount, due date (the invoice's, else entry date + party terms).
- F4.59: `inv.invoice_create(invoice jsonb)`: caller `accountant`; invoice, items and draft.
- F4.60: `inv.invoice_update(id, draft_version, invoice jsonb)`: caller `accountant` (maker); replaces items and calls `core.draft_regenerate`.
- F4.61: `inv.credit_note_create(invoice_id, items jsonb)`: caller `accountant`.
- F4.62: `inv.payment_draft(party_id, allocate jsonb, method, reference, instrument_date, offset_doc_id, date, journal)`: caller `accountant`.
- F4.63: `inv.payment_evidence_add(entry_id, method, reference, instrument_date, offset_doc_id)`: caller `accountant`.
- F4.64: `inv.allocate(debit_line_id, credit_line_id, amount)` and `inv.unmatch(allocation_id, reason)`: caller `accountant`.
- F4.65: `inv.aged_balance(as_of, side, upto_seal)` and `inv.party_history(party_id)`: caller books readers.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
inv.invoice
  id                 uuid pk default gen_random_uuid()
  kind               text not null check (kind in ('sale','sale_credit','purchase','purchase_credit'))
  party_id           uuid → core.party not null
  invoice_date       date not null
  due_date           date not null
  posting_date       date not null
  supplier_number    text null
  credits_invoice_id uuid → inv.invoice null
  deductible         bool not null default true
  notes              text null
  draft_id           uuid → core.draft_entry not null unique
  check (due_date between invoice_date and invoice_date + 180)   -- > 120 needs the party's sector_decree_ref (trigger)
  check ((kind in ('purchase','purchase_credit')) = (supplier_number is not null))
  check ((kind in ('sale_credit','purchase_credit')) = (credits_invoice_id is not null))
  check (kind in ('purchase','purchase_credit') or deductible)

inv.invoice_item
  invoice_id    uuid → inv.invoice not null on delete cascade
  line_no       smallint not null
  description   text not null
  quantity      numeric(12,3) not null check (quantity > 0)
  unit_price    numeric(14,2) not null check (unit_price >= 0)
  discount_pct  numeric(5,2) not null default 0 check (discount_pct between 0 and 100)
  tva_code      text not null
  account_no    text → core.account not null
  ht            numeric(14,2) generated always as
                (round(quantity * unit_price * (1 - discount_pct / 100), 2)) stored
  pk (invoice_id, line_no)

inv.tax_override                                   -- purchases only (trigger: invoice kind purchase or purchase_credit)
  invoice_id  uuid → inv.invoice on delete cascade
  tva_code    text → core.tva_code
  amount      numeric(14,2) not null check (amount >= 0)
  pk (invoice_id, tva_code)

inv.number_counter
  fiscal_year_id  int → core.fiscal_year
  series          text check (series in ('FAC','AV'))
  last_number     int not null default 0
  pk (fiscal_year_id, series)

inv.invoice_number                                 -- append-only
  invoice_id      uuid pk → inv.invoice
  series          text not null
  fiscal_year_id  int not null
  number          int not null
  entry_id        bigint → core.entry not null unique
  ref             text not null                    -- 'FAC-2025-0006'
  unique (series, fiscal_year_id, number)

inv.invoice_snapshot                               -- append-only, written with the number
  invoice_id  uuid pk → inv.invoice
  seller      jsonb not null                       -- company fields at numbering time
  customer    jsonb not null                       -- party fields at numbering time

inv.payment                                        -- append-only, written by m_10_inv
  entry_id        bigint pk → core.entry           -- the payment entry
  method          text not null check (method in
                  ('transfer','cheque','card','bill','compensation','cash'))
  reference       text null                        -- cheque no., transfer ref., bill no.
  instrument_date date null                        -- cheque or bill date, if different
  offset_doc_id   uuid → core.document null        -- signed offset agreement (compensation)
  check (method = 'cash' or reference is not null or method = 'compensation')
  check (method <> 'compensation' or offset_doc_id is not null)
  check ((method = 'cash') = (entry journal kind is 'cash'))      -- enforced by the reaction

inv.allocation                                     -- append-only (matching)
  id              bigint generated always as identity pk
  kind            text not null check (kind in ('match','unmatch'))
  debit_line_id   bigint → core.entry_line not null
  credit_line_id  bigint → core.entry_line not null
  amount          numeric(14,2) not null check (amount > 0)
  unmatches_id    bigint → inv.allocation null unique
  source          text not null check (source in ('payment','manual'))
  reason          text null
  check ((kind = 'unmatch') = (unmatches_id is not null))
  check (kind = 'match' or reason is not null)
```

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

## Tests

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
