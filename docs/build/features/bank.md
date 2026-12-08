# Bank

Touches: `core/referentials.md`, `features/invoices.md`

SQL: `bank` (to write)

## F5 Bank

- F5.1: Bank account (`finance_manager`): account 5141 or a postable sub-account of it, its journal (one bank account per journal), bank name, RIB.
- F5.2: RIB: 24 digits; `bank.rib_key_ok(rib)`: last 2 digits = 97 − ((first 22 digits × 100) mod 97) (`SYNC-BNK-01`).
- F5.3: CSV import uses a saved profile per bank account: delimiter (`,` `;` tab), encoding (`utf-8`, `windows-1252`), date format (`dd/mm/yyyy`, `yyyy-mm-dd`, `dd-mm-yyyy`), decimal separator, header rows, columns date, label, reference, and either one signed amount or both debit and credit.
- F5.4: A profile with a debit column needs a credit column, and has no amount column when it has them.
- F5.5: The CSV is parsed in the browser (G2 amount rules, preview before import); every row is checked again in the database.
- F5.6: At most 1 000 lines per import call; the UI splits a longer file into consecutive statements by date.
- F5.7: The accountant types opening and closing balances from the bank's document.
- F5.8: Import refused if opening + Σ lines ≠ closing (`SYNC-BNK-02`).
- F5.9: Import refused if dates overlap another non-voided statement of the account (`SYNC-BNK-03`).
- F5.10: Import refused if opening ≠ the previous statement's closing, unless first (`SYNC-BNK-04`).
- F5.11: Import refused if a line date is outside `date_from..date_to`, or the profile belongs to another account.
- F5.12: Statement line amount ≠ 0: + money in, − money out.
- F5.13: Statement lines never change; a wrong import is voided whole with a reason (only `voided_at`, `voided_by`, `void_reason` ever change on `bank.statement`); voided lines are kept and ignored.
- F5.14: Void refused while any line of the statement is matched (`SYNC-BNK-07`).
- F5.15: A match group joins statement lines and ledger lines on that bank account with equal sums: Σ statement amounts = Σ (debit − credit) of the entry lines (`SYNC-BNK-05`); one-to-one, one-to-many, many-to-one.
- F5.16: A line is in at most one active group (`SYNC-BNK-06`).
- F5.17: `bank.match` runs under an advisory lock on the account; statement lines must not be voided; entry lines must be on the account.
- F5.18: Unmatching adds a `bank.unmatch` row with a reason.
- F5.19: A group with no statement line must be an entry and its reversal, summing 0.
- F5.20: Suggestions: same amount within ±5 days first, then bank rules.
- F5.21: Bank rule (`finance_manager`): case-insensitive substring of the label → template and account, with a priority.
- F5.22: Bank rules are tried by `priority` ascending (lowest first), then by `id` ascending; the first active match wins.
- F5.23: An unmatched statement line can become a draft prefilled from bank rules (template, date, amount); `meta.bank.statement_line_id` carries the line.
- F5.24: Reaction `m_20_bank`: `meta.bank.statement_line_id` → a match group with that line and the entry's line on the bank account.
- F5.25: Reconciliation as of a date: statement balance, ledger balance, unmatched ledger lines, unmatched statement lines; ledger balance + unmatched statement lines − unmatched ledger lines = statement balance, shown and required.
- F5.26: Close check `bank_matched`: each active bank account has a statement reaching the period end and no unmatched statement line dated in or before the period.
- F5.27: Unmatched ledger lines (uncashed cheques) do not block a close; they are listed.
- F5.28: Draft check `bank_reverse` (block, mode `reverse`): a line of the target entry is in an active group.
- F5.29: `bank.statement_import(account_no, profile_id, filename, sha256, opening, closing, lines jsonb)`: caller `accountant`.
- F5.30: `bank.statement_void(id, reason)`: caller `accountant`.
- F5.31: `bank.match(statement_line_ids[], entry_line_ids[], note)` and `bank.unmatch(group_id, reason)`: caller `accountant`.
- F5.32: `bank.suggest(statement_line_id)`: caller `accountant`; returns candidate ledger lines and rule.
- F5.33: `bank.draft_from_line(statement_line_id, template_code, params)`: caller `accountant`.
- F5.34: `bank.reconciliation(account_no, as_of, upto_seal)`: caller books readers.
- F5.35: The `bank` migration adds the active bank account check of C3.12.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
bank.account
  account_no    text pk → core.account            -- 5141 or a sub-account of it
  journal_code  text → core.journal not null unique
  bank_name     text not null
  rib           char(24) not null check (rib ~ '^[0-9]{24}$' and bank.rib_key_ok(rib))
  check (account_no like '5141%')                  -- + trigger: core.is_postable(account_no)
  active        bool not null default true

bank.import_profile
  id             serial pk
  account_no     text → bank.account not null
  name           text not null
  delimiter      text not null check (delimiter in (',',';','\t'))
  encoding       text not null check (encoding in ('utf-8','windows-1252'))
  date_format    text not null check (date_format in ('dd/mm/yyyy','yyyy-mm-dd','dd-mm-yyyy'))
  decimal_sep    text not null check (decimal_sep in (',','.'))
  header_rows    smallint not null default 1
  col_date, col_label           smallint not null
  col_ref                       smallint null
  col_amount                    smallint null      -- signed amount …
  col_debit, col_credit         smallint null      -- … or two columns
  check ((col_debit is null) = (col_credit is null))
  check ((col_amount is null) <> (col_debit is null))

bank.statement
  id               bigint generated always as identity pk
  account_no       text → bank.account not null
  date_from, date_to  date not null
  opening_balance, closing_balance  numeric(14,2) not null
  filename         text not null
  file_sha256      bytea not null
  voided_at        timestamptz null                -- only these three columns ever change
  voided_by        uuid null
  void_reason      text null
  exclude using gist (account_no with =, daterange(date_from, date_to, '[]') with &&)
          where (voided_at is null)

bank.statement_line                                -- append-only
  id            bigint generated always as identity pk
  statement_id  bigint → bank.statement not null
  line_no       int not null
  op_date       date not null
  label         text not null
  ref           text null
  amount        numeric(14,2) not null check (amount <> 0)   -- + money in, − money out
  unique (statement_id, line_no)

bank.match_group                                   -- append-only
  id    bigint generated always as identity pk
  note  text null

bank.match_member                                  -- append-only
  group_id           bigint → bank.match_group not null
  statement_line_id  bigint → bank.statement_line null
  entry_line_id      bigint → core.entry_line null
  check ((statement_line_id is null) <> (entry_line_id is null))

bank.unmatch                                       -- append-only
  group_id  bigint pk → bank.match_group
  reason    text not null

bank.rule
  id            serial pk
  pattern       text not null                     -- case-insensitive substring of the label
  template_code text not null
  account_no    text → core.account null          -- for the template's param
  priority      int not null default 100
  active        bool not null default true
```

## Error codes

Code · HTTP · message.

- SYNC-BNK-01 · 422 · RIB key is wrong
- SYNC-BNK-02 · 422 · Opening + lines ≠ closing (difference x)
- SYNC-BNK-03 · 409 · Statement dates overlap statement x
- SYNC-BNK-04 · 409 · Opening differs from the previous closing by x
- SYNC-BNK-05 · 422 · Group doesn't balance (difference x)
- SYNC-BNK-06 · 409 · Line already matched in group x
- SYNC-BNK-07 · 409 · Statement has matched lines; unmatch them first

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
