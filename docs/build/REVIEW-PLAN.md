# Review plan

Every file of `docs/build/` has a part of its own, and every link between two files (`Touches:`) sits in at least one part. `python3 scripts/docs.py check` fails when one is missing.

To review a part:

1. `python3 scripts/docs.py review` lists the `next` parts, each with its command and its sentence, then the ids of the others.
2. `python3 scripts/docs.py review <part> | pbcopy` copies the questions, the sentence, the rules and the SQL.
3. Paste it into a model. Run the same part on a second model and compare.

`Status:` says when a part is reviewed: `done`; `next`, where a mistake costs money, breaks a legal rule or cannot be undone; `optional`, only when a test fails there or its rules change much. The tests cover the optional parts.

Format: `### id`, then `Status:`, `Areas:` (files, by short name), `SQL: no` to leave the SQL out, or `SQL:` and some of the areas' migrations when one part would be too long (each migration of a file then in one of its parts), `Verify:` (one sentence).

## 1. Core, one area at a time

Rules against SQL. Start here: a fault in the core spreads to every feature.

### ledger
Status: done
Areas: ledger
Verify: Nothing unbalanced, out of period, misnumbered or edited can be posted, and reversal, period lock and reopen follow C8 to C10 exactly, even when two users act at the same moment.

### drafts
Status: done
Areas: drafts
Verify: A draft can be written, submitted and discarded only by the roles the rules allow, maker-checker cannot be bypassed, and uploaded files are stored and linked as C17 says.

### rules-engine
Status: done
Areas: rules-engine
Verify: Each TVA code and template turns amounts into balanced draft lines on the right accounts, and rounding never leaves a cent unplaced.

### auth
Status: done
Areas: auth
Verify: Nobody can sign in, stay signed in or gain a role against C1 and C2: wrong passwords, token and cookie lifetimes, session revocation, and who may create or change users.

### audit
Status: done
Areas: audit
Verify: Every change and every refused action leaves an audit row, the hash chains show an edited or deleted row, and the integrity check reports it.

### referentials
Status: done
Areas: referentials
Verify: Accounts, parties, journals, fiscal years and periods cannot be changed or removed in a way that breaks posted entries, and years and periods never overlap or leave a gap.

### read-models
Status: done
Areas: read-models
Verify: Balances and views always equal the sum of posted lines, `upto_seal` gives the same numbers on a repeat, and an export stamp is enough to regenerate the same file.

### shared
Status: done
Areas: shared
Verify: The global rules, the names and the roles hold in the base migration (row security on every table, no access beyond what R grants), and no two rules of this file contradict.

### plugins
Status: done
Areas: plugins
Verify: A plugin reaches the core only through its studs, cannot write core tables, and its reaction triggers fire in the order C16.6 states.

## 2. Features, one area at a time

No SQL yet, so the reviewer looks for rules that contradict each other, cannot be built, or leave a case undecided.

### invoices
Status: done
Areas: invoices
SQL: `inv`
Verify: Numbering, snapshot, credit notes, payments and matching in F4 never contradict each other, and an invoice cannot be paid twice or altered after numbering.

### invoices-fixes
Status: done
Areas: invoices
SQL: `inv_fixes`
Verify: Each function this migration replaces follows F4 as it stands now, and keeps every behaviour of the one before it that no rule changes.

### invoices-drafts
Status: next
Areas: invoices
SQL: `inv_draft_label`, `inv_piece_ref`
Verify: An invoice's draft gets its label and piece reference from the invoice alone, the same on every fresh build, and the functions these migrations replace keep every other behaviour of F4.

### invoices-reminders
Status: next
Areas: invoices
SQL: `inv_reminder`, `inv_remind_party`
Verify: A late customer is reminded at most once a day, only by an accountant or a finance manager, only while a sale of theirs is overdue, and a reminder never changes or goes.

### invoices-advance
Status: done
Areas: invoices
SQL: `inv_advance_whole`, `inv_advance_money`
Verify: An advance's draft cannot be validated as anything but an advance, whole on 4421 with its TVA code, by a save or by a direct write, and one that is right, bank fee or reversal included, is never refused.

### invoices-screen
Status: next
Areas: invoices
SQL: `inv_screen`, `inv_aged_balance`
Verify: The Invoices screen shows each invoice and payment as F4 holds them, its sums agree with the aged balance and the ledger, and it offers to match only what F4 lets be matched.

### invoices-form
Status: next
Areas: invoices
SQL: `inv_invoice_form`
Verify: What a sale's fields show while it is typed is what is written when it is made, one invoice opened shows it as F4 holds it, and a draft never counts in what is owed.

### invoices-cents
Status: next
Areas: invoices
SQL: `inv_credit_cents`
Verify: Whatever the order and number of its credit notes, an invoice credited in full leaves no cent open and none refused, and one credit note alone is taxed as its rate gives it.

### invoices-settle
Status: next
Areas: invoices
SQL: `inv_settle`, `inv_leaving`, `inv_file`
Verify: What Record payment and Credit note show while they are typed is what their draft then holds, neither gives an invoice more than is left of it, and what is on its way to an invoice is said before the same money or line is typed again.

### tva
Status: done
Areas: tva
SQL: `tva`
Verify: The settings, returns, locks and deadlines of F6 can all be followed, including the switch to débits and the deduction limits.

### tva-fixes
Status: next
Areas: tva
SQL: `tva_close`, `tva_refusals`, `tva_review`, `tva_cash_supplier`
Verify: The fixes after the tva review keep F6 intact: the AN passes the lock wall and no other line does, no return is prepared for a closed year, and every refused preparation leaves one refusal row.

### tva-drafts
Status: done
Areas: tva
SQL: `tva_drafts`, `tva_drafts_review`, `tva_screen`, `tva_settings`
Verify: The payment and the non-deductible draft of a return cannot be validated with other accounts or amounts than the return gives, by a save or by a direct write, and one that is right, bank fee or reversal included, is never refused.

### tva-screen
Status: next
Areas: tva, frontend, exports, read-models
SQL: `tva_screen`
Verify: The TVA screen shows a return as F6 holds it, before and after it is validated, and offers each step to the role that can take it now, and to no other.

### bank
Status: done
Areas: bank
SQL: `bank`, `bank_close_exempt`, `bank_fixes`, `bank_review`, `bank_openings`, `bank_register_lock`, `bank_settings`
Verify: Statement import, matching and reconciliation in F5 cannot match one line twice, lose a line, or end in a reconciliation that does not add up.

### close-screen
Status: next
Areas: close, frontend
SQL: `close_screen`, `close_opening`
Verify: The Close screen shows each check of F8 as the database decides it, with figures that agree with the books, and offers no role an action it cannot take.

### bank-read
Status: optional
Areas: bank
SQL: `bank_screen`, `bank_offers`, `bank_screen_year`
Verify: `bank.screen` reads the balances and the waiting lines of the right day, between two fiscal years too, and offers one entry, draft or invoice to one line at most.

### bank-screen
Status: next
Areas: bank, drafts, rules-engine, frontend
SQL: `bank_screen`, `bank_offers`, `bank_screen_year`
Verify: The Bank screen offers for each statement line only what F5 lets be matched, a draft it ties is matched to that line alone when validated, and its steps lead exactly from the books' balance to the statement's.

### reports-screen
Status: next
Areas: reports, invoices, bank, frontend
SQL: `rep_screen`, `rep_files`
Verify: The Reports screen shows the same figures as the CPC, the bilan and the trial balance of its day, drafts only when asked, and its files hold what F7 gives at their stamp.

### invoice-file
Status: next
Areas: invoices, exports, referentials
SQL: `inv_file`, `core_company_card`
Verify: The PDF of an invoice or a credit note holds what was posted and sent, whatever changed since, and none exists before the number does.

### inbox
Status: next
Areas: inbox
Verify: F2 cannot receive a document twice, lose one, or turn one into an entry without the checks drafts require.

### inbox-screen
Status: done
Areas: inbox, journal, frontend
SQL: `inbox_screen`
Verify: The Inbox screen shows each item as the database holds it, keeps what is typed for each paper, and makes only the draft its fields and its preview show, or none, and says why.

### journal
Status: optional
Areas: journal
Verify: F3 cannot lead a user to a state the ledger refuses, and shows every refusal the ledger can return.

### journal-screen
Status: next
Areas: journal, drafts, frontend
SQL: `core_draft_editor`, `core_journal_lines`, `core_account_month`, `core_journal_lines_finite`, `core_journal_invoice`, `core_journal_any_month`
Verify: The Journal screen shows the month exactly as `core.journal_month()` gives it, its drafts as the drafts rules define them, pixel for pixel against the mockup's patched golden.

### draft-editor
Status: done
Areas: journal, drafts
SQL: `core_documents`, `core_draft_save`, `core_draft_save_review`, `core_draft_editor`, `core_draft_finish`
Verify: The editor loses nothing its maker typed and overwrites nothing another session saved, shows every problem the database finds, and a draft it makes, from a template or by hand, is the one the database would refuse or accept the same way.

### reports
Status: optional
Areas: reports
Verify: The trial balance, general ledger, CPC and bilan of F7 agree with each other, and drafts are never shown as posted.

### close
Status: done
Areas: close
Verify: The checklist and the annual close of F8 cannot close with something unresolved, and the opening entries are always balanced.

### home
Status: next
Areas: home
Verify: Each key figure, to-do list and the cash projection of F9 uses numbers defined the same way as in the rule it reads from.

### command-bar
Status: optional
Areas: command-bar
Verify: No typed command of F10 can do what the screen or the role could not do directly.

### exports
Status: optional
Areas: exports
Verify: An export of F11 cannot differ from what the screen shows, and can be regenerated from its stamp.

### shell
Status: optional
Areas: shell
Verify: Each screen rule of F1 asks only for what a core function and a role allow, and hides nothing the role must see.

## 3. Platform, one area at a time

### services
Status: optional
Areas: services
Verify: No service, port, header or secret setting contradicts another or exposes what R keeps private.

### migrations
Status: optional
Areas: migrations
Verify: The rules for migrations and seeds allow a forward-only build that gives the same database every time.

### tests-ci
Status: optional
Areas: tests-ci
Verify: Every rule that matters has a test or a CI job that would catch its breaking, and every test is backed by a rule.

### operations
Status: optional
Areas: operations
Verify: Backup, restore test and scheduled jobs cannot fail silently or restore something that breaks the audit chains.

### demo-data
Status: optional
Areas: demo-data
Verify: `make reset` and the scenarios create only data the rules allow, and give the same result every time.

### frontend
Status: next
Areas: frontend
Verify: Every way the app could look different from the mockup is caught by a test, and no rule here lets the browser compute or decide what the database owns.

### frontend-screens
Status: done
Areas: frontend, shell, plugins, home, invoices
SQL: no
Verify: The rail, routes and screens give each role exactly the screens and calls F1 and C16.12 allow, and the mockup's layout leaves room for each of them.

### frontend-session
Status: done
Areas: frontend, shell, auth
SQL: no
Verify: The browser keeps the access token in memory only, refreshes it as C1 and F1.4 allow (one tab at a time, never as the token's role), and every way a session ends brings the sign-in page with its true reason, in every open tab.

### frontend-data
Status: optional
Areas: frontend, demo-data, services, reports
SQL: no
Verify: The `june` scenario can give every figure the golden mockup shows, and the CSP and headers let the screens, font, ink drawing and video load and nothing else.

### demo-story
Status: next
Areas: demo-data, referentials, close, auth, tva
SQL: no
Verify: Each of the nine demo steps has something left to do on the demo date, through the users' own calls: the opening balances of a first year, a month that has ended but is still open, its return, and the year end of `yearend`; the loader's date moves only forward, and its lock never blocks its own sign-ins.

## 4. Seams, where two areas meet

Bugs hide where one side says "I call X" and the other side does not match. Each part holds only the files that touch.

### posting
Status: next
Areas: drafts, ledger
SQL: `core_drafts`, `core_draft_status_at`, `core_ledger`, `core_close_locks`
Verify: The hand-over from a submitted draft to a posted entry: who may post, what is checked twice or never, and what two users acting together can do.

### invoice-posting
Status: optional
Areas: ledger, invoices, journal
SQL: no
Verify: Posting an invoice, a credit note, a payment or a journal entry gives the numbers, accounts and `meta` keys the invoice and journal rules expect.

### calendar
Status: optional
Areas: referentials, ledger, rules-engine
SQL: no
Verify: The periods, journals, fiscal years and TVA codes that posting uses are the ones the referentials create, lock and seed.

### tva-engine
Status: done
Areas: referentials, rules-engine, invoices, tva
SQL: no
Verify: The TVA code chosen on an invoice, and the accounts and periods it uses, give lines that the TVA returns, deduction limits and locks read the same way.

### intake
Status: optional
Areas: inbox, drafts, referentials, invoices
SQL: no
Verify: The path from an uploaded document to a draft invoice loses nothing and duplicates nothing.

### cash
Status: done
Areas: bank, invoices, referentials, ledger, read-models, audit
SQL: no
Verify: A bank line is matched to an invoice once, and the match changes the invoice and the accounts exactly as F4 and F5 say.

### tva-out
Status: optional
Areas: tva, invoices, exports
SQL: no
Verify: Returns, locks and filing in F6 use the invoice data of F4 and the stamps of F11 as those rules define them.

### command
Status: optional
Areas: command-bar, drafts, invoices
SQL: no
Verify: Each typed command creates the same draft or invoice a screen would, with the same checks.

### command-forms
Status: optional
Areas: command-bar, referentials, ledger, rules-engine, journal
SQL: no
Verify: The parties, search hits and fee template the bar hands to a form are the ones those files define, read with the caller's rights.

### closing
Status: optional
Areas: close, bank, tva, reports
SQL: no
Verify: The close checklist asks for exactly the states that bank, TVA and reports can report.

### reports-export
Status: done
Areas: reports, read-models, ledger, audit, close
SQL: no
Verify: Every statement and export reads one fiscal year at one seal, its checks refuse through core before anything is written, and the annual close's bilan check is the reports' own.

### reports-fixes
Status: done
Areas: reports, read-models
SQL: `rep_fixes`
Verify: The fixes after the reports review keep F7 and C15 intact: one period from the export log to the checks and the stamp, a live bilan read in one snapshot, refusals that keep their amounts, and the layout details in their own lines.

### year-close
Status: next
Areas: close, ledger, drafts, referentials, audit, invoices, tva
SQL: no
Verify: The annual close rolls one year into the next only when nothing is left to check, under the same locks as period close and reopen, and the opening entries it builds can always be validated.

### closing-access
Status: optional
Areas: close, auth, referentials
SQL: no
Verify: Who may close or reopen a period or a year, and which periods and years each role can touch.

### dashboard
Status: optional
Areas: home, invoices, bank, inbox, tva, reports, close, demo-data
SQL: no
Verify: Each figure on the home screen matches the rule that defines its source, while the opening entries wait and under a demo date too.

### home-roles
Status: optional
Areas: home, audit, auth
SQL: no
Verify: The auditor and sysadmin summaries of F9 show what R.15 and R.16 allow, the sysadmin's reads no book data, and its sign-in counts are the failures the security log counts (C2.9).

### home-close
Status: optional
Areas: home, ledger, drafts
SQL: no
Verify: Every period the finance manager's to-do of F9.3 lists as ready to close is one `core.period_close` closes now, and no other, and each draft is listed at the time it entered its status.

### report-feed
Status: optional
Areas: reports, read-models, exports
SQL: `rep`, `rep_fixes`, `rep_layout_rules`, `core_read_models`, `core_views`, `core_export_checks`, `core_export_dates`
Verify: The reports read only what the read models give, and an export reproduces them from the stamp.

### audit-chain
Status: optional
Areas: audit, auth, read-models
SQL: `core_auth`, `core_users`, `core_audit`, `core_integrity`, `core_read_models`, `core_views`, `core_export_checks`, `core_export_dates`
Verify: Sign-in, user changes and exports are all audited and sealed, and the integrity check reads the same rows the audit writes.

### audit-ops
Status: optional
Areas: audit, operations, services
SQL: no
Verify: Log ingest, backups and the services do not leave anything that breaks or hides the audit chains.

### admin-screens
Status: next
Areas: shell, audit, auth, operations
SQL: `core_admin_screens`
Verify: The Users, Security, Audit, Integrity and Technical logs screens give each role what its policies allow and nothing more, miss no row between two pages, and change a user only through C2's functions.

### screens-core
Status: next
Areas: shell, auth, referentials, rules-engine
SQL: `core_settings`
Verify: Each settings and admin screen of F1 changes only what a core function allows, for the role that opens it.

### screens-plugins
Status: optional
Areas: shell, bank, tva, close, command-bar, exports
SQL: no
Verify: Each setting of F1 that changes a plugin matches the rule of that plugin, with the same names and limits.

### seeds-core
Status: optional
Areas: migrations, referentials, rules-engine
SQL: no
Verify: Every seed of the chart of accounts, TVA codes and templates is named in P3 and loaded in an order that works.

### seeds-plugins
Status: optional
Areas: migrations, tva, reports, close, command-bar, exports
SQL: no
Verify: Every seed these areas rely on (layouts, checklists, commands, export matrix) is named in P3 and loaded in an order that works.
