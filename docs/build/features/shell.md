# Shell, settings, admin and audit screens

Touches: `core/auth.md`, `core/referentials.md`, `core/rules-engine.md`, `features/bank.md`, `features/tva.md`, `features/close.md`, `features/command-bar.md`, `features/exports.md`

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

## Tests

- [F1-1] each role sees exactly its rail items; direct navigation to another role's page shows "not allowed".
- [F1-2] after a reload the user is still signed in, and localStorage and sessionStorage hold no token.
- [F1-3] 30 minutes without activity → signed out with the reason shown.
- [F1-4] Sysadmin pages never call a books endpoint (network assertion).
- [F1-5] the audit viewer shows the field-by-field difference for a party edit.
- [F1-6] the API offers no write path into technical logs or job runs.
- [F1-7] with cookies blocked, sign-in works until a reload; after the reload the sign-in page says why.
- [F1-8] signing in as another user in tab B → tab A shows "Signed in as someone else in this browser".
