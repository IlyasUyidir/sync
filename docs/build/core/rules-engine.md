# TVA rates, templates, engine

Touches: `core/ledger.md`, `core/referentials.md`, `features/tva.md`

SQL: `core_rules`, `core_engine`, `core_engine_dates`, `core_template_tva`, `core_draft_editor`, `core_engine_credit`

## C6 TVA codes, rates, templates, engine

- C6.1: TVA codes are rows of `core.tva_code`, added by `finance_manager`, who may also rename or deactivate one; the treatment never changes.
- C6.2: Treatments: `taxable`, `exempt_with_deduction`, `exempt_without_deduction`, `export`, `suspension`, `out_of_scope`.
- C6.3: Only `taxable` codes have a rate above 0 (`SYNC-RULE-06`).
- C6.4: Seeded codes: `T20`, `T10` (taxable), `T14` (taxable, 14 % → 20 %: electricity, other transport), `T7` (taxable, 7 % → 10 %: refined sugar, water), `T14_TR` (14 % → 10 %: urban and road transport), `T14_RI` (14 % → 10 %: renewable electricity, insurance brokers), `T7_EM` (7 % → 20 %: electricity meter rental), `EXO_D` (exempt with deduction), `EXO` (exempt without deduction), `EXPORT`, `SUSP` (suspension), `HC` (out of scope).
- C6.5: Rates are rows of `core.tva_rate (code, rate, valid_from, label)`, unique per (code, valid_from).
- C6.6: Rate for a date = the code's row with the latest `valid_from` on or before that date.
- C6.7: The document date picks the rate, never the typing date.
- C6.8: No rate for the code and date → `SYNC-RULE-01` naming the code and the date.
- C6.9: A rate row is never edited; a change is a new row.
- C6.10: A new rate's `valid_from` must be after `ends_on` of the latest closed period (`SYNC-RULE-03`); future dates are allowed.
- C6.11: Every rule change writes one audit row in category `rule`.
- C6.12: A template has code, version, label, journal and lines; the caller may use another journal of the same kind.
- C6.13: Template line: side `D` or `C`; account source `fixed` (an account), `journal` (the journal's account) or `param` (chosen by the user under `allowed_prefix`); amount kind `ht`, `tva`, `ttc` or `amount`; `with_party` yes/no.
- C6.14: Publishing creates version n+1 and retires version n; only `core.template.active` ever changes on a template row; one active version per code.
- C6.15: Drafts keep the template version they used and still validate after it is retired.
- C6.16: At publish the template balances by construction: debit kinds match credit kinds under `ttc = ht + tva`, and `amount` appears on both sides (`SYNC-RULE-04`). A template has at most one line per side and amount kind, and never mixes `amount` lines with `ht`, `tva` or `ttc` lines (`SYNC-RULE-07`).
- C6.17: At publish every fixed account is postable and every allowed prefix exists. A fixed account that does not exist is refused like one that cannot take entries (`SYNC-ECR-03`). A `tva` line, fixed or by prefix, is under 4455 when the template's `ttc` line is on 3421 (fixed, or by prefix 3421), else under 3455 (`SYNC-RULE-02`). Its fixed accounts are held (`FOR SHARE`) until the publish commits, so a deactivation waits and then sees the template (C3.12).
- C6.18: Seeded templates, notation `{x:p}` = account chosen under prefix p, `{journal}` = the journal's account:
- C6.19: `PUR_EXP` ACH: D {expense:6} ht · D 34552 tva · C 4411 ttc party.
- C6.20: `PUR_ASSET` ACH: D {asset:2} ht · D 34551 tva · C 4481 ttc party.
- C6.21: `PUR_CASH` CAI: D {expense:6} ht · D 34552 tva · C {journal} ttc party.
- C6.22: `PUR_CREDIT` ACH: D 4411 ttc party · C {expense:6} ht · C 34552 tva.
- C6.23: `SALE` VTE: D 3421 ttc party · C {revenue:71} ht · C 4455 tva.
- C6.24: `SALE_CREDIT` VTE: D {revenue:71} ht · D 4455 tva · C 3421 ttc party.
- C6.25: `CUST_PAY` BQ: D {journal} amount · C 3421 amount party. `CUST_PAY_CASH` CAI: same lines.
- C6.26: `SUPP_PAY` BQ: D 4411 amount party · C {journal} amount. `SUPP_PAY_CASH` CAI: same lines.
- C6.27: `BANK_FEE` BQ: D 6147 ht · D 34552 tva · C {journal} ttc.
- C6.28: `TVA_PAY` BQ: D 4456 amount · C {journal} amount.
- C6.29: `TVA_NONDED` OD: D {expense:6} amount · C 34552 amount; retired by `ref_fixes`: its 34552 line carries no TVA code (F6.40), and non-deductible TVA is posted by `tva.nonded_draft` (F6.56).
- C6.30: `CUST_ADVANCE` BQ: D {journal} amount · C 4421 amount party, the 4421 line carrying the TVA code, which is required.
- C6.31: `ADVANCE_APPLY` OD: D 4421 amount party · C 3421 amount party.
- C6.32: Engine = `core.engine_lines(template, version, params) returns setof draft line`.
- C6.33: Engine input: template, date, document date (default the date; it picks the rates, C6.7), party, label, piece ref, document, and either `items` (HT, TVA code, chosen accounts) or one `amount`.
- C6.34: Engine step 1: load the template version; every account the user chooses (`param`) is postable and under its prefix (`SYNC-RULE-02`). Fixed and journal accounts are checked at publish (C6.17) and again when the draft is submitted (C8.10).
- C6.35: Engine step 2: per item, HT ≥ 0,01; rate for (code, date) or `SYNC-RULE-01`; the same for the `tva_code` an `amount` line carries.
- C6.36: Engine step 3: `ht` lines: one line per (resolved account, TVA code), HT summed over items, carrying the code.
- C6.37: Engine step 4: `tva` lines: one per code with rate > 0: `round(sum_ht × rate, 2)` once per code, carrying the code.
- C6.38: Purchases may replace a code's computed tax with the supplier's printed amount, and the credit note of a sale with what is left of its invoice's tax, if within ±0,01 × number of items of that code; else `SYNC-RULE-05`. A 0 % code takes no printed tax other than 0 (`SYNC-RULE-05`).
- C6.39: Engine step 5, not deductible (supplier without ICE, or `params.deductible = false`, or an item account starting with a prefix of `tva.nondeductible_prefix` in force at the document date, read only while the `tva` plugin is installed; purchase templates only: a template whose `tva` line is under account 3455, as a fixed account or as an allowed prefix): the code's tax goes into its base lines and no `tva` line is made for it.
- C6.40: Split of non-deductible tax over several base lines: `round(tax × line_ht / code_ht, 2)`, where `tax` is the code's non-deductible tax and `code_ht` the HT of its non-deductible lines; the remaining cent goes to the largest line, the first by line order on a tie.
- C6.41: Engine step 6: `ttc` = Σ `ht` lines + Σ `tva` lines, never rounded on its own; `amount` = `params.amount`, at least 0,01.
- C6.42: Engine step 7: drop zero lines (a 0 % code makes no tax line; its base line stays); number lines in template order.
- C6.43: The engine never writes to the ledger.
- C6.44: `core.template_preview` writes nothing.
- C6.45: `core.tva_rate_add(code, rate, valid_from, label)`: caller `finance_manager`; returns id.
- C6.46: `core.template_publish(code, label, journal, lines jsonb)` returns the version; `core.template_retire(code)`: caller `finance_manager`.
- C6.47: `core.template_preview(code, params jsonb)`: caller `accountant`; returns lines.
- C6.48: `core.template_check(code, params jsonb)`: caller `accountant`; the lines of `core.template_preview` with their accounts' names, and their sums; refuses what it refuses, writes nothing.

## Error codes

Code · HTTP · message.

- SYNC-RULE-01 · 422 · No TVA rate x on date y
- SYNC-RULE-02 · 422 · Account x not allowed here (expects y…)
- SYNC-RULE-03 · 409 · A new rate can't start inside a closed month
- SYNC-RULE-04 · 422 · Template doesn't balance
- SYNC-RULE-05 · 422 · Printed TVA x differs from computed y by more than z
- SYNC-RULE-06 · 422 · Only taxable codes have a rate above 0
- SYNC-RULE-07 · 422 · A template has one line per side and amount, and doesn't mix items and amount

## Tests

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
- [C6-16] publishing a template that has two `ht` lines on one side, or an `ht` line and an `amount` line → `SYNC-RULE-07`.
- [C6-17] a purchase template whose `tva` account is chosen under prefix 3455, `deductible = false` → no TVA line; TTC goes to the base line.
- [C6-18] a rate added while a close of its month is running → it waits; after the close it is refused with `SYNC-RULE-03`.
- [C6-19] two finance managers add the same rate at the same moment → one is added, the other gets `SYNC-REF-02`.
- [C6-20] two first publishes of one new code at the same moment → versions 1 and 2, one active.
- [C6-21] publishing a template with a fixed account that does not exist → `SYNC-ECR-03`.
- [C6-22] a purchase template with its `tva` line on 4455, or a sale template with it on 34552 → `SYNC-RULE-02`; an asset purchase on 34551 publishes. A sale template with `{customer:3421}` and its `tva` line on 34552 → `SYNC-RULE-02`.
- [C6-23] a purchase with code `EXO` and a printed tax of 0,01 → `SYNC-RULE-05`; printed 0 → no tax line.
- [C6-24] `CUST_ADVANCE` without a TVA code → refused; with T20 → its 4421 line carries T20.
- [C6-25] `core.template_check` of a purchase at T20 and T10 gives the lines and sums of the draft made after it, writes no row, and refuses no items, an unknown template and a finance manager.
