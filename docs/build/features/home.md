# Home

Touches: `features/invoices.md`, `features/bank.md`, `features/tva.md`, `features/reports.md`

SQL: `home` (to write)

## F9 Home

- F9.1: All figures computed, official only, following `core.today()`.
- F9.2: `accountant` and `finance_manager`: revenue, expenses, result (month and year to date, vs last month and the same month last year); cash (class 51); receivables; payables; overdue invoices (count, amount); next TVA deadline.
- F9.3: To-do `accountant`: rejected and waiting drafts. To-do `finance_manager`: drafts to validate, periods ready to close.
- F9.4: 4-week cash projection: today's cash; per week + open customer invoices due that week (overdue ones in week 1, flagged) − open supplier invoices due that week − TVA due if its deadline falls in that week; ending cash per week; a negative week is orange; labelled "Projection from due dates — not official".
- F9.5: `auditor`: last integrity result, recent refusals, reopenings, reversals, discarded drafts.
- F9.6: `sysadmin`: failed sign-ins in 24 hours, locks, suspicious events, active sessions, last backup, restore test, integrity status; no book figure.
- F9.7: First year: comparison values are null and hidden, never 0.
- F9.8: `home.kpis(as_of)`, `home.cash_projection(as_of)` (4 rows: week, inflow, outflow, ending cash, negative flag), `home.todo()`, `home.auditor_summary()`, `home.admin_summary()` are `SECURITY INVOKER`.
- F9.9: `home.admin_summary()` reads only `core.v_security_log`, `core.v_chain_status`, `ops.v_job_last`.

## Tests

- [F9-1] each card equals the matching report figure (revenue = class 71 in the CPC for the range; cash = class 51 in the trial balance).
- [F9-2] week 1 of the projection includes overdue receivables, flagged.
- [F9-3] the Sysadmin home calls no books endpoint.
- [F9-4] the TVA card turns orange 7 days before the deadline.
- [F9-5] in a first year, comparison values are null (hidden), not 0.
- [F9-6] with a demo date, the projection weeks start from `core.today()`.
