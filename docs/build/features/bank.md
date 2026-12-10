# Bank

Touches: `core/referentials.md`, `core/audit.md`, `core/ledger.md`, `core/read-models.md`, `features/invoices.md`

SQL: `bank` (to write)

## F5 Bank

- F5.1: Bank account (`finance_manager`): account 5141 or a postable sub-account of it, its journal (kind `bank`, default account = this account, one bank account per journal), bank name, RIB.
- F5.2: RIB: 24 digits; `bank.rib_key_ok(rib)`: last 2 digits = 97 − ((first 22 digits × 100) mod 97) (`SYNC-BNK-01`).
- F5.3: CSV import uses a saved profile per bank account: delimiter (`,` `;` tab), encoding (`utf-8`, `windows-1252`), date format (`dd/mm/yyyy`, `yyyy-mm-dd`, `dd-mm-yyyy`), decimal separator, header rows, columns date, label, reference, and either one signed amount or both debit and credit. With two columns, amount = credit − debit, a blank cell reads as 0.
- F5.4: A profile with a debit column needs a credit column, and has no amount column when it has them.
- F5.5: The CSV is parsed in the browser (G2 amount rules, preview before import); in CSV cells the profile's decimal separator replaces G2.2's "comma or dot"; every row is checked again in the database.
- F5.6: At most 1 000 lines per import call (`SYNC-BNK-08`); the UI splits a longer file into consecutive statements by date. A file with more than 1 000 lines on one date cannot be split and is refused whole by the UI.
- F5.7: The accountant types the opening and closing balances from the bank's document. In a split file, each next part's opening is the closing the database returned for the part before; `closing` is null only on a call with exactly 1 000 lines (a part that is not the last), and the database computes it as opening + Σ lines (`SYNC-BNK-17` otherwise). The last part carries the typed closing, so F5.8 checks the whole file.
- F5.8: Import refused if opening + Σ lines ≠ closing (`SYNC-BNK-02`).
- F5.9: Statements go in date order: import refused unless `date_from` is after the `date_to` of the account's latest non-voided statement (`SYNC-BNK-03`); the gist exclusion stays as a backstop.
- F5.10: Import refused if opening ≠ the closing of the account's latest non-voided statement (`SYNC-BNK-04`); the first statement of an account (none non-voided yet) has a free opening.
- F5.11: Import refused if a line date is outside `date_from..date_to` (`SYNC-BNK-09`), or the profile belongs to another account (`SYNC-BNK-10`).
- F5.12: Statement line amount ≠ 0 (`SYNC-BNK-11`, checked by the import before the table CHECK): + money in, − money out.
- F5.13: Statement lines never change; a wrong import is voided whole with a reason (only `voided_at`, `voided_by`, `void_reason` ever change on `bank.statement`); voided lines are kept and ignored.
- F5.14: Void refused while any line of the statement is in an active group (`SYNC-BNK-07`), or unless the statement is the account's latest non-voided one (`SYNC-BNK-15`). GUARD: voiding only the latest keeps the opening/closing chain whole.
- F5.15: A match group joins statement lines and entry lines of one bank account with equal sums: Σ statement amounts = Σ (debit − credit) of the entry lines (`SYNC-BNK-05`). It has at least one line on each side, and one side has exactly one line: one-to-one, one-to-many, many-to-one; many-to-many and one-sided groups are refused (`SYNC-BNK-14`), F5.19 aside. A line appears once in a group.
- F5.16: A statement line or an entry line is in at most one active group (`SYNC-BNK-06`). A group is active until it has a `bank.unmatch` row.
- F5.17: Every function that checks or changes the account's statements or groups (`statement_import`, `statement_void`, `match`, `unmatch`, `draft_from_line`, reaction `m_20_bank`, deactivation) first takes the transaction advisory lock `bank:<account_no>`. Statement lines must not be voided (`SYNC-BNK-12`); entry lines must be validated lines on the account dated on or after its first non-voided statement's `date_from` (`SYNC-BNK-13`, F5.38).
- F5.18: Unmatching adds a `bank.unmatch` row with a reason.
- F5.19: A group with no statement line must be lines of an entry and of its reversal on the account, summing 0 (`SYNC-BNK-05` otherwise).
- F5.20: Suggestions: same amount within ±5 days first, then bank rules.
- F5.21: Bank rule (`finance_manager`): case-insensitive substring of the label → template and account, with a priority.
- F5.22: Bank rules are tried by `priority` ascending (lowest first), then by `id` ascending; the first active match wins.
- F5.23: A statement line in no active group, on a non-voided statement and with no live draft made from it, can become a draft prefilled from bank rules (template, date, amount) (`SYNC-BNK-06`, `SYNC-BNK-12`); `meta.bank.statement_line_id` carries the line.
- F5.24: Reaction `m_20_bank`: `meta.bank.statement_line_id` → a match group with that line and all the entry's lines on the statement's bank account. Validation is refused if the line's statement is voided (`SYNC-BNK-12`), the line is already in an active group (`SYNC-BNK-06`), or those entry lines are none or do not sum to the line's amount (`SYNC-BNK-05`). GUARD: a reversal draft gets no `meta` (C9.2), so a reversal never triggers the reaction.
- F5.25: Reconciliation as of a date, from the account's first non-voided statement (S0): statement balance = S0's opening + Σ non-voided statement lines dated ≤ as_of; ledger balance = the account's balance at as_of (C13.12); start difference (F5.38); unmatched statement and ledger lines (F5.39); ledger balance − start difference + unmatched statement lines − unmatched ledger lines = statement balance, shown and required. As_of before S0's `date_from`, or no statement yet: empty result.
- F5.26: Close check `bank_matched`: each active bank account whose journal was created on or before the period's last day has a non-voided statement with `date_to` ≥ the period end, and no non-voided statement line dated in or before the period that is in no active group. Here unmatched means in no active group, whatever the dates of the group's other lines.
- F5.27: Unmatched ledger lines (uncashed cheques) do not block a close; they are listed.
- F5.28: Draft check `bank_reverse` (block, mode `reverse`): a line of the target entry is in an active group.
- F5.29: `bank.statement_import(account_no, profile_id, filename, sha256, date_from, date_to, opening, closing, lines jsonb)`: caller `accountant`; returns the statement id and its closing.
- F5.30: `bank.statement_void(id, reason)`: caller `accountant`.
- F5.31: `bank.match(statement_line_ids[], entry_line_ids[], note)` and `bank.unmatch(group_id, reason)`: caller `accountant`.
- F5.32: `bank.suggest(statement_line_id)`: caller `accountant`; returns candidate ledger lines and rule.
- F5.33: `bank.draft_from_line(statement_line_id, template_code, params)`: caller `accountant`.
- F5.34: `bank.reconciliation(account_no, as_of, upto_seal)`: caller books readers.
- F5.35: C3.12's bank account check is core's journal default check: a bank account's journal has it as default account (F5.1), so no `bank` trigger on `core.account` is needed (C16.7).
- F5.36: `bank.account_set(account_no, journal_code, bank_name, rib, active)`, `bank.profile_set(id, profile jsonb)` (id null creates), `bank.rule_set(id, pattern, template_code, account_no, priority, active)` (id null creates): caller `finance_manager`; these setting rows change in place, audited (C11).
- F5.37: Deactivating a bank account is refused while one of its non-voided statements has a line in no active group (`SYNC-BNK-16`).
- F5.38: Start difference = the account's ledger balance before S0's `date_from` − S0's opening; fixed, 0 when the books and the bank agreed at the start. Ledger lines dated before S0's `date_from` are outside the reconciliation and cannot join a group.
- F5.39: In the reconciliation, a line dated ≤ as_of is unmatched unless every line of its active group is dated ≤ as_of and, with `upto_seal`, every entry line of the group is sealed ≤ it. GUARD: this makes groups straddling as_of add up (a June cheque cashed in July): lines of groups wholly ≤ as_of cancel out, every other line counts on its own side.

## Tables

Columns of the schema, until its migration exists (G0.2).

```sql
bank.account
  account_no    text pk → core.account            -- 5141 or a sub-account of it
  journal_code  text → core.journal not null unique
  bank_name     text not null
  rib           char(24) not null check (rib ~ '^[0-9]{24}$' and bank.rib_key_ok(rib))
  check (account_no like '5141%')                  -- + trigger: core.is_postable(account_no), journal kind bank with this default account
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
  id          bigint generated always as identity pk
  account_no  text → bank.account not null
  note        text null
  created_at  timestamptz not null default clock_timestamp()
  created_by  uuid not null

bank.match_member                                  -- append-only
  group_id           bigint → bank.match_group not null
  statement_line_id  bigint → bank.statement_line null
  entry_line_id      bigint → core.entry_line null
  check ((statement_line_id is null) <> (entry_line_id is null))
  unique (group_id, statement_line_id)
  unique (group_id, entry_line_id)

bank.unmatch                                       -- append-only
  group_id    bigint pk → bank.match_group
  reason      text not null
  created_at  timestamptz not null default clock_timestamp()
  created_by  uuid not null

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
- [F5-20] reversing an entry with a line in an active group → blocked (`bank_reverse`).
- [F5-21] an unmatched statement line from the month before blocks the current month's close; an account whose journal was created after the period end is exempt.
- [F5-22] rule priority 10 wins over priority 100 for the same label.
- [F5-23] voiding a statement that is not the latest → refused; deactivating an account with an unmatched line → refused.
- [F5-24] with a start difference of 1 000,00 the reconciliation equation still holds.
