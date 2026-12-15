# Command bar

Touches: `core/drafts.md`, `core/referentials.md`, `core/ledger.md`, `core/rules-engine.md`, `features/invoices.md`, `features/journal.md`, `features/shell.md`, `platform/migrations.md`

SQL: `cmd` (to write)

## F10 Command bar

- F10.1: ⌘K / Ctrl K opens the bar on every page. Signed out, on the must-change-password page or with no session, it opens inert and makes no request.
- F10.2: The bar never writes. A command fills the normal form of its screen (F10.12); that form's own save and write function make the record, with that screen's checks, errors and warnings, exactly as if typed by hand. No `cmd` function writes; `cmd` holds no grant on another plugin's functions or on `core.draft_set_meta`.
- F10.3: Commands (`accountant` only): `paid <supplier> <amount> [date] [cash]`, `received <customer> <amount> [date] [cash]`, `fee <amount> [date]`, `invoice <customer> <amount> [code]`. Words are rows of `cmd.word (word, lang, action)`, seeded once: `paid`/`payé` → `supplier_payment`, `received`/`reçu` → `customer_payment`, `fee`/`frais` → `bank_fee`, `invoice`/`facture` → `sale_invoice`. The cash word is `cash` or `espèces`.
- F10.4: Grammar: the text is trimmed, spaces collapsed, Unicode NFC, compared lowercased with accents kept. The first word is looked up in `cmd.word`; not found → the whole text is a search (F10.15). Then from the right: `cash` (payments only), then a date (F10.6), then for `invoice` a code (an active TVA code), then the amount: the longest run of trailing words that is a G2 amount; what is left is the party text. `fee` takes no party text. A command word with a part missing or unreadable → `SYNC-CMD-02`, never a search.
- F10.5: Two readings: when a shorter amount run is also a G2 amount (`Atlas 2 700` = 2 700 to "Atlas", or 700 to "Atlas 2") and both party texts have candidates (F10.8), both readings are shown and the accountant picks one; the chosen name and amount stay shown. The parser is a deterministic grammar in the browser (`web/src/plugins/cmd/`), unit-tested with Vitest; it sends the amount, date and code as typed text.
- F10.6: Amount: G2, above 0, at most 999 999 999 999,99 (`SYNC-CMD-01`), checked in PostgreSQL from the raw text before any numeric conversion, returned as decimal text. Date: omitted or `today` = `core.today()`; `yesterday` = `core.today()` − 1 day; `dd/mm` = that day in the year of `core.today()`, or the year before when that is after `core.today()`; `dd/mm/yyyy` as typed; an impossible date (`31/02`) → `SYNC-CMD-03`. A closed, locked or future date is passed on; the form's own checks decide.
- F10.7: `cmd.propose(action text, party_text text, amount text, date text, cash boolean, code text)`: caller `accountant`; `SECURITY INVOKER`, `STABLE`, writes nothing. A combination that F10.3 does not allow (no party text on a payment or invoice, party text on a fee, `cash` on a fee or invoice, a code off an invoice, an unknown action) → `SYNC-CMD-04`. Returns json `{action, template, amount, date, cash, code, readings}`: `template` = `SUPP_PAY`, `SUPP_PAY_CASH`, `CUST_PAY`, `CUST_PAY_CASH`, `BANK_FEE`, or null for an invoice; `readings` = one or two `{party_text, amount, party_candidates[]}` (F10.5), empty for a fee.
- F10.8: Party candidates: active parties of the action's kind (`supplier` or `both` for `paid`; `customer` or `both` for `received` and `invoice`), read with the caller's rights. Names are compared trimmed and lowercased: exact names first, then `cmd.name_score ≥ 0.30` by score descending, then name, then id; at most 10; each `{id, name, kind, ice, city, score}`. One candidate is still shown for a choice; nothing goes on until a party is chosen.
- F10.9: `cmd.name_score(a text, b text)`: `SECURITY DEFINER` owned by `sync_cmd`, `SET search_path = cmd, pg_temp`; starts with `core.me_as('accountant')`, reads no table, returns `ext.similarity(lower(a), lower(b))`; EXECUTE to `accountant` only. User roles keep no EXECUTE on schema `ext` ([P3-4]).
- F10.10: `cmd.payment_candidates(action text, party_id uuid, amount text)`: caller `accountant`; `SECURITY INVOKER`, `STABLE`, writes nothing. Rows of `inv.v_invoice` of that party: posted, kind `purchase` for `supplier_payment` and `sale` for `customer_payment`, status `open`, `overdue`, `partly_paid` or `credited`, current open amount above 0 and equal to the amount (whatever the payment date), none that F4.35 makes unmatchable; across fiscal years; ordered by due date, then reference, then id; each `{id, reference, due_date, open_amount}`.
- F10.11: A suggestion is optional. With one or more candidates the accountant picks one or declines; with none, or declined, "Record payment" opens on the party with no invoice selected, for an explicit allocation (a partial one is allowed, F4.32). A party with no open invoice of that side → the bar says so and offers Journal "From template" with the payment template as a separate action (hand entry, evidence by F4.30). Never an empty allocation, an advance or an invoice made up.
- F10.12: Hand-off. Payment → "Record payment" (F4.25) with the party, the chosen invoice and its allocation = the confirmed amount (sent explicitly, never defaulted), amount and date; `cash` → journal `CAI` and method `cash`; otherwise a bank journal, the method and its proof asked in the form (F4.27). The form checks the invoice's kind against the action before it calls `inv.payment_draft`. Fee → Journal "From template" (F3.7) with `BANK_FEE`, journal `BQ`, date and the amount as HT; the form asks the TVA code, shows `core.template_preview` (journal, lines, TTC) and saves with `core.draft_from_template` and the same params; no piece ref is made up (C7.12). Invoice → Invoices "New sale" (F4.59): kind `sale`, the party, document date `core.today()`, one item of quantity 1, unit price = the amount as HT, discount 0, the code when given (else the form asks); description and a postable revenue account under 71 asked in the form; due and posting dates by F4.3–F4.4.
- F10.13: The form keeps its preview until saved; a value changed after the hand-off is the form's own (preview again). After save, the normal editor of the draft or invoice opens with `core.draft_problems` (C7.16). The bar never submits, validates, numbers or matches; cancelling before save writes nothing.
- F10.14: No party candidate for a payment or invoice → offer the Settings party form (C4) with the name and the kind filled in; its own save, ICE and duplicate checks and audit; the command then resumes with the saved party's id. A fee never offers a party.
- F10.15: `cmd.search(text)`: callers `accountant`, `finance_manager`, `auditor`; `SECURITY INVOKER`, `STABLE`. Kinds: entries by `core.v_entry.ref` (with year, date and id); invoices of `inv.v_invoice` in every status, sales by our number, purchases by supplier number with the party; parties by name or ICE; accounts by number or label. Case-insensitive; exact matches first, then those starting with the text, then those containing it; at most 5 per kind, ordered by match, then label, then id; each `{kind, id, label, detail}`; every hit opens a page its caller may open. Screens are matched in the browser by name among the caller's rail (F1.6–F1.9).
- F10.16: Roles: `accountant` searches and runs commands; `finance_manager` and `auditor` search only, a command word being searched as text, with no party creation; `sysadmin` gets screen names only and the bar makes no database call (F1.23). Grants: `cmd.propose`, `cmd.payment_candidates`, `cmd.name_score` to `accountant`; `cmd.search` to `accountant`, `finance_manager`, `auditor`; SELECT on `cmd.word` to `accountant` through one named policy, row security forced; `cmd.word` written by migrations only; nothing to `PUBLIC`. The UI and the database each enforce this.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
cmd.word
  word      text pk                                  -- 'paid', 'payé', 'received', 'reçu', …
  lang      text not null check (lang in ('en','fr'))
  action    text not null check (action in ('supplier_payment','customer_payment','bank_fee','sale_invoice'))
```

## Error codes

Code · HTTP · message.

- SYNC-CMD-01 · 422 · Couldn't read the amount (both comma and dot?)
- SYNC-CMD-02 · 422 · Couldn't read the command: write it as shown in the bar's example
- SYNC-CMD-03 · 422 · That date doesn't exist: use dd/mm or dd/mm/yyyy
- SYNC-CMD-04 · 422 · These parts don't fit this command: check the party, cash and code

## Tests

- [F10-1] `paid Al Baraka 2700` → a `SUPP_PAY` proposal with that party and 2 700,00; nothing written.
- [F10-2] `2,700.5`, `2,700.50` and `2,700` → refused; `2,7` → parsed as 2,70 and shown.
- [F10-3] an open purchase of the same amount is proposed for matching once the party is chosen.
- [F10-4] an Auditor cannot create anything from the bar.
- [F10-5] French words give the same proposals as English ones; `payé Atlas 2 700 28/06 espèces` equals `paid Atlas 2 700 28/06 cash`.
- [F10-6] a name matching two parties → both offered.
- [F10-7] a name matching no party → the party form is offered; cancelling it inserts no party.
- [F10-8] an unknown first word → treated as a search.
- [F10-9] `cmd.propose` scores names for an accountant while the four user roles and `sync_backup` still cannot execute any `ext` function; `cmd.name_score` called by a finance manager → refused.
- [F10-10] search as auditor finds `FAC-2025-0006` paid, a cancelled purchase, `P-42` of two suppliers as two hits with their party, and `BQ-0004` of 2025 and of 2026 as two hits; a party's ICE and an account number with similar text each come under their own kind.
- [F10-11] `received Acme 300` with one sale of 1 000,00 open → no candidate; "Record payment" opens with no invoice selected; 300,00 against it leaves 700,00 after validation; no call sends an empty allocation.
- [F10-12] Atlas as `both`, purchase P-7 of 3 000,00 with 300,00 paid, sale of 2 700,00 → `paid Atlas 2700` offers P-7 only, `received Atlas 2700` the sale only; an unposted, paid, credit-note or reversal-requested invoice of 2 700,00 is never offered.
- [F10-13] P-11 and P-12 each open for 2 700,00 → both listed by due date; P-11 chosen, then 300,00 paid on it elsewhere before save → `SYNC-INV-09` shown, P-12 never picked silently.
- [F10-14] a bank and a cash supplier payment, a customer cheque, a fee and a sale invoice, each done from the bar and by hand from the screen on two copies of one fixture → the same maker, status `draft`, journal, dates, lines, `meta.inv` and invoice items; nothing submitted, numbered or matched; the cash one keeps the cash-limit warning (4 000,00 earlier the same day).
- [F10-15] `invoice Acme 1000 T20` → one item 1 000,00 HT, TTC 1 200,00; `T10` → 1 100,00; no code → the form asks; a deactivated code → refused by the form.
- [F10-16] `fee 100` at T10 → preview and draft credit 5141 110,00, debit 6147 100,00 and 34552 10,00; `fee 100 31/05/2025` with May closed → the draft is saved and its submit lists `SYNC-ECR-06`.
- [F10-17] `paid Atlas 2700` with an exact customer-only Atlas, an inactive supplier Atlas and active suppliers Atlas Nord, Atlas Sud, Atlas Est → the three suppliers only, by score then name; `fee 100` never offers a party.
- [F10-18] parties Atlas and Atlas 2 → `paid Atlas 2 700` shows both readings; `paid Atlas` → `SYNC-CMD-02`, no search; `hello Atlas` → a search.
- [F10-19] `cmd.propose` called directly: amount `2,700` → `SYNC-CMD-01`; `2,7` → `2.70`; `0`, `1,234` and `1000000000000` → `SYNC-CMD-01`; a fee with party text or `cash` → `SYNC-CMD-04`.
- [F10-20] demo today 05/01/2026: `31/12` → 31/12/2025; `31/02` → `SYNC-CMD-03`; demo today 29/06/2025 on a device set to December 2026: `yesterday` → 28/06/2025.
- [F10-21] a finance manager typing `paid Atlas 2700` gets a search, and `cmd.propose` refuses them (`42501`); a sysadmin's bar makes no database request (network assertion); signed out the bar makes none; no `cmd` function is executable by `PUBLIC`; `cmd.word` has row security forced.
