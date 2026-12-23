# Shell, settings, admin and audit screens

Touches: `core/auth.md`, `core/referentials.md`, `core/rules-engine.md`, `features/bank.md`, `features/tva.md`, `features/close.md`, `features/command-bar.md`, `features/exports.md`, `core/audit.md`, `platform/operations.md`

SQL: `core_admin_screens`

## F1 Shell, settings, admin and audit screens

- F1.1: Pages: sign-in; must-change-password; signed-out page stating why (idle, revoked, role changed, signed in as someone else).
- F1.2: The access token lives in memory only; never in localStorage or sessionStorage.
- F1.3: On page load the UI calls `core.refresh` to get an access token.
- F1.4: The UI refreshes about 1 minute before expiry, only if the user acted in the last 30 minutes. 30 minutes after the last action in any tab of the session, every tab signs out as idle and the session ends through `core.logout` (C1.34), even while the access token is still valid; an action that comes later (a computer that slept) signs out as idle too, and nothing is refreshed. A new session of the same user that replaces the tab's (F1.5) starts its own 30 minutes when the tab adopts it; the old session's actions do not count. A tab tells the others of its actions with the session id and the time each was made, at most every 10 seconds and when the page hides; a tab counts an action of its own session from that time, and an older one changes nothing.
- F1.5: One tab refreshes at a time (Web Locks); the new token goes to the other tabs (BroadcastChannel). A tab that receives a token of another user shows "Signed in as someone else in this browser"; of the same user with another role, "Your role changed: sign in again"; a sign-out in one tab signs the others out; a session the database ends (a 401 on a call or on a refresh) signs out every tab of that session with the same reason. A tab that is signed out stays on the sign-in page until its user signs in or the page reloads; a reload starts the tab as F1.3 does, in the browser's current session. A token from the tab's own refresh is compared the same way as one from another tab. An answer to a call made before the tab's session ended or a new one started changes nothing.
- F1.6: Rail `accountant`: Home, Inbox, Journal, Invoices, Bank, Reports, Close, then the avatar; TVA opens from Close's TVA check and from the command bar; Settings (parties, accounts) from the avatar menu.
- F1.7: Rail `finance_manager`: the same as F1.6 (Journal opens on To validate); Settings from the avatar menu.
- F1.8: Rail `auditor`: Home, Journal, Invoices, Bank, TVA, Reports, Close, Audit, Integrity.
- F1.9: Rail `sysadmin`: Home, Users, Security, Technical logs.
- F1.10: Menus hide what a role cannot use; direct navigation to another role's page shows "not allowed".
- F1.11: Every page shows the demo date badge (G3.6), under the avatar in the rail, and the command bar (F10).
- F1.12: Amount inputs follow G2 with a live preview.
- F1.13: Errors: the database sentence as is, code in small text; 401 → sign-in page; 403 → the sentence, no retry. A page load that fails with no sentence (an empty 503) shows "The server cannot be reached, try again".
- F1.14: Settings for `accountant`: parties (C4), sub-accounts (C3).
- F1.15: Settings for `finance_manager`: parties, sub-accounts, company (C5), journals, bank accounts (F5), TVA rates and settings (C6, F6), templates, bank rules (F5), checklist items (F8).
- F1.16: Each setting shows who changed what and when.
- F1.17: Users screen (`sysadmin`): list with role, active, last sign-in, open sessions; create, change role (reason), deactivate or reactivate (reason), reset password, list and revoke sessions.
- F1.18: Security log screen (`sysadmin`): filters user, email, IP, date, event; suspicious rows flagged (C2.9); export (F11).
- F1.19: Audit viewer (`auditor`; `sysadmin` limited to `security` and `admin`): filters user, date range, category, action, object type and id; detail shows before/after field by field with a link to the object; export of the filtered extract.
- F1.20: Integrity screen (`auditor`): "Check integrity" runs `core.verify_integrity()`; shows both chains ok or the first broken row with a link; shows the current chain head to copy.
- F1.21: Technical logs screen (`sysadmin`): filters source, level, time range, text; read-only.
- F1.22: Jobs panel (`sysadmin`): last backup, restore test, integrity check, each with time and status.
- F1.23: Sysadmin pages never call a books endpoint.
- F1.24: `core.users_screen()`: caller `sysadmin`; every user but `system`, with the last sign-in and the active sessions (C1.20: address, browser, last seen), and which one is the caller, whose role and state they cannot change (C2.4). A temporary password is proposed by the browser, shown until the form closes, and never sent back.
- F1.25: The logs (F1.26, F1.27, F1.29) are read a page at a time, newest first, 100 rows, then the rows before the last one shown. A filter on text finds it anywhere, letters in any case, `%` and `_` as themselves; `from` and `to` are whole days in Casablanca (G3.2). An export (F11.21, F11.22) takes every row the filters let through, up to its stamp's time.
- F1.26: `core.security_page(filters, after, size)`: caller `sysadmin`; the rows of `core.v_security_log` (C2.8) by `email`, `ip`, `event`, `suspicious`, `from`, `to`.
- F1.27: `core.audit_page(filters, after, size)`: callers `auditor`, and `sysadmin` for `security` and `admin` rows; `core.audit_log` by `user` (name or email), `category`, `action`, `object_type`, `object_id`, `id`, `from`, `to`, with before and after; the screen lists the fields that differ.
- F1.28: `core.entry_place(entry_id, seal_id, draft_id)`: caller books readers; the row and the day the Journal opens for one of them (a stamped draft: its entry), null when there is none: the link from an audit row and from a broken seal.
- F1.29: `core.tech_page(filters, after, size)`: caller `sysadmin`; `ops.v_tech_log` by `source`, `level`, `text` (message, path or SQLSTATE), `from`, `to`, and the last run of each job (`ops.v_job_last`, F1.22).
- F1.30: `core.settings()`: caller `finance_manager`; the company and what it lacks to invoice (C5.6), the fiscal years, the journals, the TVA codes with their rates, the last version of each template with its lines. The parts of a plugin's own settings come from it: `bank.settings()` (F5.49), `tva.settings()` (F6.68), `close.settings()` (F8.32). Each part writes only through the functions of C3 to C6, F5, F6 and F8; a rate, a TVA setting, a limit or a deadline is added with its date, never changed.
- F1.31: `core.setting_changes(object_types, object_id)`: callers `accountant` (parties and accounts) and `finance_manager` (every setting of F1.15); the last 50 changes someone made to them (`referential` and `rule` rows of the audit log), or to one of them, with who, when and the fields that changed (F1.16).

## Tests

- [F1-1] each role sees exactly its rail items; direct navigation to another role's page shows "not allowed".
- [F1-2] after a reload the user is still signed in, and localStorage and sessionStorage hold no token.
- [F1-3] 30 minutes without activity → signed out with the reason shown.
- [F1-4] Sysadmin pages never call a books endpoint (network assertion).
- [F1-5] the audit viewer shows the field-by-field difference for a party edit.
- [F1-6] the API offers no write path into technical logs or job runs.
- [F1-7] with cookies blocked, sign-in works until a reload; after the reload the sign-in page says why.
- [F1-8] signing in as another user in tab B → tab A shows "Signed in as someone else in this browser".
- [F1-9] the users screen: every user but the system, active sessions only, no secret; the administrator only; the audit log refused to the accountant, an entry's place to the administrator.
- [F1-10] the security log page after page gives every row once, two of one moment included; days are Casablanca's; `%` is a letter; nothing at or after an export's time.
- [F1-11] the audit log by object, action, id and row number; the auditor reads all, the administrator `security` and `admin`; an entry, a seal and a stamped draft lead to the entry.
- [F1-12] the technical logs by source and text, page after page; the last run of a job and the last that worked.
- [F1-13] in the browser: a user made (a taken email refused), given another role, deactivated, a session ended, each audited with its reason; the administrator's own row offers none.
- [F1-14] the security log filtered and exported to Excel, the technical logs and a failed job, with no call to the books.
- [F1-15] a row of the audit log opens its entry in the Journal; its extract as PDF; an entry and an audit row changed behind the database's back → both chains broken, each named and linked.
- [F1-16] the settings and their changes, the last one first, of one kind or one thing; none beyond the settings of the caller's role.
- [F1-17] in the browser, as the accountant: a customer's terms refused at 150 days, then changed; one with a balance not set inactive; a person added; a sub-account added; the company's page not allowed.
- [F1-18] in the browser, as the finance manager: a party's data as PDF, the company, a journal, a bank account with its RIB key, its file format, a bank rule, a TVA setting in the past refused then one ahead, a rate, a template's new version with its lines unchanged, the checklist.
- [F1-19] in the browser: a colleague saves the company's ICE, a customer's phone or a bank rule's words while a form is open → what is typed there is saved, theirs stays.
