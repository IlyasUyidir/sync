# Command bar

Touches: `core/drafts.md`, `features/invoices.md`

SQL: `cmd` (to write)

## F10 Command bar

- F10.1: ⌘K / Ctrl K opens the bar on every page.
- F10.2: Search: entries by ref, invoices by number, parties by name or ICE, accounts by number or label, screens by name; results respect the caller's rights (`cmd.search(text)`, `SECURITY INVOKER`).
- F10.3: Commands (`accountant` only): `paid <supplier> <amount> [date] [cash]`, `received <customer> <amount> [date]`, `fee <amount> [date]`, `invoice <customer> <amount> [code]`; French words `payé`, `reçu`, `frais`, `facture`; words are rows of `cmd.word (word, lang, action)`.
- F10.4: Actions: `supplier_payment`, `customer_payment`, `bank_fee`, `sale_invoice`.
- F10.5: The parser is a deterministic grammar in the browser (`web/src/plugins/cmd/`), unit-tested with Vitest.
- F10.6: Amounts per G2 (`SYNC-CMD-01`); dates `today`, `yesterday`, `dd/mm`, `dd/mm/yyyy`.
- F10.7: `cmd.propose(action, party_text, amount, date, cash)` (`SECURITY INVOKER`) re-checks the amount, finds parties by trigram similarity (`pg_trgm`), writes nothing, returns `{template, party_candidates[], amount, date, cash, match_invoice}`.
- F10.8: For payments the proposal includes an open invoice of the same amount to match.
- F10.9: The proposal is shown as a preview; nothing is written until the accountant confirms; then the normal draft or invoice path runs (C7, F4).
- F10.10: Two matching parties → a short list; no match → offer to create it; unknown first word → a search.
- F10.11: `auditor`: search only.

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

## Tests

- [F10-1] `paid Al Baraka 2700` → a `SUPP_PAY` proposal with that party and 2 700,00; nothing written.
- [F10-2] `2,700.5`, `2,700.50` and `2,700` → refused; `2,7` → parsed as 2,70 and shown.
- [F10-3] an open invoice of the same amount is proposed for matching.
- [F10-4] an Auditor cannot create anything from the bar.
- [F10-5] French words give the same proposals as English ones.
- [F10-6] a name matching two parties → both offered.
- [F10-7] a name matching no party → offer to create it.
- [F10-8] an unknown first word → treated as a search.
