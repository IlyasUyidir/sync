# Sync — Specification

Status: draft 0.4.2. Covers the whole of v1: core, platform and every feature. For review.
Source: CDC "COMP_2026" v1.0 (13 Oct 2026, Gouvernance des SI)
Design reference: `docs/design/` (mockup link + tokens; to write, §9)
Data contract: `docs/DATA-MODEL.md` v0.4.2
Decision log: `docs/DECISIONS.md` (D1–D17 are cited where they apply)

---

## 0. How to read this file

- Everything in this file is v1 and gets built. New ideas after the first show go to `docs/SPEC-v1.1.md`. §14 lists the ones already known.
- Every feature has: what it does → rules → edge cases (with the answer) → **Done when**.
- Each "Done when" line has an id like `[C8-2]`. Each id becomes exactly one test whose name starts with that id. CI fails if an id has no test or a test names an unknown id (P4).
- Id families: `G` global rule, `C` core (the database plate), `P` platform (the services around it), `F` feature plugin. CDC rule ids (`RG_ECR_01`, …) are kept as they are.
- Anything that differs from the CDC or the mockup is listed in §12 and §13. Nothing changes silently.

### 0.0 What changed in v0.4.2

| Area | Change |
|---|---|
| Periods | a month closes only after it ends, so "today" is always in an open period (C10) |
| Sessions | a new sign-in revokes the browser's previous session by its cookie (C1) |
| Payments | audited path to add evidence to a hand-posted payment (F4) |
| Demo | the loader acts through real sessions of the demo users (C14) |
| Small | relevé carries the goods/services description; tax override purchases only; bank account under 5141 and postable; lockout rows purged; 1 000 lines per statement import |
| Open questions | Q7–Q10 (106-I per transaction, 106-II exceptions, art. 108 quarterly cases, loi 69-21 scope) |

### 0.1 What changed in v0.4.1

| Area | Change |
|---|---|
| Backups | backup role bypasses row security (forced everywhere), dump skips the JWT key (P5) |
| Payments | method and proof stored per payment; TVA deduction reads them (F4, F6) |

### 0.1b What changed since v0.3 (second review)

| Area | Change |
|---|---|
| Security | JWT secret moved from a database setting into a table only the engine reads (C1); lockout per (email, IP) |
| Chains | first link hashes `coalesce(prev_hash, '')`; gaps found by links, not ids (C12) |
| TVA codes | codes and treatments are data (exempt with / without deduction, export, suspension, out of scope); reform-era rates fit (C6) |
| TVA | month close needs the return validated, not filed (no January deadlock); prepare only after the period ends; unmatched-payment warning; relevé des déductions; locked-period check at submit; stub periods (F6) |
| Advances | full amount on 4421, applied to 3421 by a transfer, then matched (F4, F6) |
| Invoices | date order is a warning, not a refusal; seller and customer snapshot at numbering (F4) |
| Reports | livre d'inventaire (F7) |
| Close | AN wording fixed; `yearend` demo date after 01/01 (F8) |
| Small | G2 `2,700` ambiguity; 256 KB API body; 4421 in the collective list; month reopen keeps the TVA lock |

### 0.2 What changed since v0.2 (review fixes)

| Area | Change |
|---|---|
| Function grants | EXECUTE revoked from `PUBLIC`; each function granted to its callers only (C16-4) |
| Export pin | `upto_seal` (seal order = commit order) replaces `upto_entry` (C13, C15) |
| Audit | lock order seal → audit; one action writes one row (C11, C12) |
| Parties | terms above 120 days need a sector decree; ICE key checked (C4) |
| Periods | cut at the year's edges; no overlap (C5) |
| TVA | advances taxed when received; filing recorded with receipt; monthly forced at 1 M MAD; cash-limit mode as data; 106-I exclusions as data; corrective returns and regime transition moved to v1.1 (F6) |
| Invoices | sale numbers and dates both increase (F4) |
| Sign-in | lock counter table; refresh locks the session row; JWT test vectors (C1) |
| Bank | CSV profile needs both debit and credit columns or neither (F5) |
| Command bar | parsing in the browser; the database only proposes (F10) |
| Docs | `DECISIONS.md`, `PRIVACY.md` added; open questions in §15 |

### 0.3 What changed since v0.1

| Area | Change |
|---|---|
| Scope | whole CDC v1, production grade; MUST/SHOULD and weeks removed; build order in slices (§10) |
| Rules editor | Finance manager (D1); Q1 closed |
| Sessions | 10-minute access token in memory + rotating refresh cookie (D13); `token_version` removed |
| Hash chain | MUST (D12); ledger chain moves to a seal row written at commit |
| Exports | back in (D11): stamp (C15), files (F11) |
| Lines | carry a TVA code (C6); the engine takes several items |
| Studs | draft checks registry, plugin database roles (C16) |
| Audit | refusals of sensitive actions are recorded (C11) |
| Platform | new section P1–P6 (D14–D17): edge, services, migrations, CI, backups, logs |
| Privacy | CNDP / loi 09-08 as rules, 10-year retention (G8) |
| Parties | payment terms default 60, max 180 days (loi 69-21) |
| Demo | fictional brand names |

---

## 1. The product in one paragraph

Sync is a web accounting app for small Moroccan companies. It keeps the books under the CGNC in double entry, with a strict internal control: one person writes an entry, another approves it, and an approved entry never changes again; a mistake is fixed by posting its mirror (reversal). Documents, invoices, payments, bank statements, TVA returns, statements (CPC, bilan) and closing all sit on top of one ledger. Every sensitive action leaves a trace that an auditor can read and nobody can edit, and every file that leaves the system carries a stamp that ties it to the exact state of the books.

---

## 2. Words used in this spec

| Sync word | French (CDC) | Plain meaning |
|---|---|---|
| Entry | Écriture | One accounting event, made of lines |
| Line | Ligne | One account + one amount, debit or credit |
| Draft | Brouillon | An entry still being written; editable |
| Ledger | Grand livre | All validated entries; append-only |
| Validate | Valider | Approve a draft; it enters the ledger |
| Maker / checker | Saisie / validation | Writer / approver; never the same person |
| Reversal | Contre-passation | Mirror entry that cancels another |
| Journal | Journal | Book an entry belongs to (ACH, VTE, BQ…) |
| Period | Période | One month |
| Fiscal year | Exercice | Usually 12 periods |
| Close | Clôture | Lock a period or year |
| Piece | Pièce justificative | The document behind an entry |
| Piece ref | N° de pièce | The document's number |
| Party | Tiers | Customer or supplier |
| Invoice | Facture | Document that asks for or records a sale or purchase |
| Credit note | Avoir | Document that cancels all or part of an invoice |
| Matching | Lettrage | Linking payments to the invoices they pay |
| Open item | Pièce non lettrée | Invoice or payment not fully matched |
| Aged balance | Balance âgée | Open items grouped by how late they are |
| Statement line | Ligne de relevé | One movement on the bank's statement |
| Reconciliation | Rapprochement | Proving bank statement and ledger agree |
| TVA return | Déclaration de TVA | What the company declares and pays for a period |
| Settlement entry | Écriture de liquidation | Entry that moves declared TVA to "TVA due" |
| Opening entries | À-nouveaux | First entry of a year: last year's balances |
| Template | Modèle d'écriture | Rule: which accounts move for an event |
| Seal | Scellé | Fingerprint row that chains ledger entries |
| Stamp | Cachet d'export | Trace printed on every exported file |
| Append-only | Non modifiable | Rows can be added, never changed or removed |

Defined once here:
- **CGNC**: the Moroccan chart of accounts and statement rules. Accounts are numbers; the first digit is the class (1 equity … 7 income).
- **ICE**: 15-digit company identifier, required for professional parties. **IF**: tax id. **RC**: trade register number. **TP**: taxe professionnelle number.
- **HT / TVA / TTC**: amount before tax / tax / amount with tax.
- **CPC**: income statement. **Bilan**: balance sheet.
- **Encaissements / débits**: the two TVA regimes. Encaissements (legal default) = TVA on sales is due when the customer pays. Débits (by option) = due when invoiced.
- **Collective account**: an account shared by all parties of one kind (3421 customers, 4411 suppliers, 4481 asset suppliers, 4421 customer advances); each line on it names its party.

---

## 3. Roles

One role per user. ✓ = allowed. – = refused by the database.

| Capability | Accountant | Finance manager | Auditor | Sysadmin |
|---|---|---|---|---|
| Read books (ledger, drafts, invoices, bank, TVA, reports) | ✓ | ✓ | ✓ | – |
| Write drafts, invoices, inbox items, TVA returns | ✓ own | – | – | – |
| Submit / withdraw / discard drafts | ✓ own | – | – | – |
| Validate / reject drafts | – | ✓ not own | – | – |
| Request reversal, issue credit note | ✓ | – | – | – |
| Match payments, import statements, match bank | ✓ | – | – | – |
| Parties, sub-accounts | ✓ | ✓ | – | – |
| Rules: TVA rates, templates, TVA settings, bank rules, close checklist | – | ✓ | – | – |
| Company profile, journals, bank accounts | – | ✓ | – | – |
| Open first fiscal year, close / reopen month, close year | – | ✓ | – | – |
| Tick close checklist items | ✓ | ✓ | – | – |
| Export books | ✓ | ✓ | ✓ | – |
| Audit trail: read / export | – | – | ✓ all | ✓ security + admin |
| Integrity check | – | – | ✓ | status only |
| Users, sessions | – | – | – | ✓ |
| Technical logs, job status | – | – | – | ✓ |

Rules editor (D1): the Finance manager edits accounting rules; the Sysadmin edits none (D2: the person who controls accounts and passwords must not also control the money). Only Accountants write drafts; Finance managers only validate or reject (D3). The one exception is the opening entries draft, written by the non-login `system` user (F8).

---

## 4. Global rules

**G1 Money.** Stored as `numeric(14,2)`, currency MAD. Never floating point. Rates as `numeric(5,4)`. Rounding is half-up to 2 decimals, done once where this spec says so. Every total, balance and tax is computed by the database; the screen only displays.

**G2 Number format (D8).** Display: `2 700,00` (space for thousands, comma for decimals), negative as `−2 700,00`. Input accepts digits, spaces, one decimal separator (comma or dot), at most 2 decimals. A value with both a comma and a dot is refused. A separator followed by exactly three digits (`2,700`, `2.700`) is refused as ambiguous: thousands or decimals? `2,70` and `2 700` are fine. The preview always shows the parsed amount before anything is saved.

**G3 Dates and time (D9).** Dates shown `29/06/2025`; time zone Africa/Casablanca. The business "today" comes from `core.today()`: the company's demo date if set, else the real date. Timestamps (`validated_at`, audit `at`, session times, token expiry) always use the real clock. The demo date can only be set by the demo loader, never through the API, and only when the company is in demo mode. When it is set, every screen shows a "Demo date 29/06/2025" badge.

**G4 Language.** UI in English. CGNC account labels and statement rubrics stay in official French.

**G5 The database is the wall.** Every rule in this spec is enforced in PostgreSQL. Checks in the UI exist for comfort (early messages), never for safety. A user calling the API by hand gets the same refusals.

**G6 Errors.** Every refusal has a code (`SYNC-ECR-01`) and one plain English sentence that says what to do. The UI shows the sentence as is. Codes are listed in DATA-MODEL §10.

**G7 Nothing official is deleted.** Accounts, parties, users, journals, templates: deactivated or retired. Validated entries: reversed. Drafts: discarded (kept, marked). Documents, matches, statement lines, TVA items, audit rows, export rows: append-only. Only draft lines and invoice items can be removed, and only while their draft is still being written.

**G8 Retention and personal data (CNDP, loi 09-08).**
- Accounting records are kept at least 10 years (RG_AUD_02). No role has a delete path to them, and none is added later without a new spec.
- Personal data is listed in `docs/PRIVACY.md`: what, why, who sees it, how long. Summary:

| Data | Purpose | Seen by | Kept |
|---|---|---|---|
| User name, email | sign-in, accountability | all roles (names), Sysadmin (emails) | 10 years (audit) |
| User IP, browser | security evidence | Auditor, Sysadmin | audit: 10 years; sessions: 90 days after end |
| Individual customer name, address, contact | invoicing | Accountant, FM, Auditor | 10 years |
| Party contact person, email, phone | invoicing, reminders | Accountant, FM, Auditor | 10 years |

- Minimisation: no national ID (CIN) field, no birth date, no free "notes" on individuals.
- Rights: access → `party_data` export (F11); rectification → party edit (audited); erasure → refused while the legal retention runs, and the message says so.
- Technical logs are not records: kept 90 days (P6).
- Filing the CNDP declaration is the company's duty; Sync supplies the inventory.

**G9 Look.** IBM Plex Sans and Mono, self-hosted. Ink on paper. Orange only for problems (blockers, overdue, broken). State is never shown by colour alone: always an icon or word too. Amounts right-aligned in tabular figures. Contrast meets WCAG AA.

**G10 One id, one test (D15).** Every "Done when" id has one test; every rule without an id is covered by a test of its section.

---

## 5. Core features (`core` schema)

### C1 — Sign-in and sessions · CDC §2, §3 · D13

What: email + password opens a session. The browser holds a short access token in memory and a refresh token in a cookie it cannot read from script.

Rules
- Passwords: bcrypt (pgcrypto, cost 12). Length 12 to 72 bytes UTF-8 (72 is bcrypt's limit: longer is refused, never silently cut). Must not equal the email.
- Wrong email or wrong password give the same message: "Email or password is wrong."
- 5 failures for one email from one IP within 15 minutes, or 20 for one email from anywhere, lock that email for 15 minutes from the last counted failure (so a stranger cannot lock a user out with 5 tries). Attempts during the lock are refused without counting. The count lives in its own small table (DATA-MODEL §3.2), not in the audit trail. The edge also limits login attempts per IP (P1).
- Success creates a session row and returns:
  - an **access token**: signed JWT, 10 minutes, claims `role`, `sub` (user id), `sid` (session id), `exp`; returned in the body; the UI keeps it in memory only;
  - a **refresh token**: 32 random bytes, sent as cookie `__Host-sync_rt` (HttpOnly, Secure, SameSite=Strict, Path=/); only its SHA-256 is stored.
- `refresh()` reads the cookie and requires header `Sync-Client: web` (forces a preflight for any cross-site caller). It succeeds while the session is active, idle less than 30 minutes since the last refresh, and less than 10 hours since sign-in. It rotates: a new refresh token replaces the old one, and the old one is remembered for 10 seconds.
- Every request runs the pre-request check: session active, user active, token role = user role. Otherwise `SYNC-AUTH-03` and the UI signs out.
- Session ends (revoked) on: logout; password change (all the user's other sessions); password reset by the Sysadmin, role change, deactivation (all sessions); the Sysadmin revoking one session; refresh-token reuse (below).
- A user created by the Sysadmin, or whose password was reset, must change it at first sign-in: until then the session can only call `change_password` and `logout`.
- Change password: old one required; new one must differ.
- Audited (category `security`): sign-in success, failure, lock, logout, password change, session revoked, refresh reuse. Routine refreshes are not audited; the session row keeps the last refresh time.

Edge cases
- *A failed login must be recorded, but a failed function rolls back its own writes.* → The login function does not raise on failure; it writes the audit row, sets HTTP 401 and returns normally.
- *Two tabs refresh at the same time.* → The UI serialises refresh across tabs (browser lock + broadcast, F1). If two calls still race, the second presents the old token within its 10-second grace: it gets a new access token for the same session, no rotation, no cookie change.
- *A stolen refresh cookie is used after the real user has refreshed.* → The old token arrives after its grace: the whole session is revoked, audited as `refresh_reuse`, and both the thief and the user must sign in again.
- *The Sysadmin changes Salma's role while she is signed in.* → Her sessions are revoked; her next request is refused; she signs in with the new role.
- *A locked user types the right password.* → Still refused until the lock ends; the message gives the time.
- *An 80-byte password.* → Refused: "Use at most 72 bytes." Never truncated.
- *A script on the page (XSS) could use the access token while the page is open.* → Known limit of any browser app. The strict CSP (P1) is the defence; tokens never touch localStorage, so nothing survives the page.

Done when
- `[C1-1]` correct login returns an access token whose role equals the user's role and whose expiry is at most 10 minutes, and sets a cookie that is HttpOnly, Secure and SameSite=Strict.
- `[C1-2]` 5 wrong passwords from one IP then the right one → refused; 6 security rows exist.
- `[C1-3]` deactivating a user makes their current access token fail on the next request.
- `[C1-4]` no column holds a plain password or a plain refresh token.
- `[C1-5]` without a token, only `login`, `refresh` and `logout` can be called.
- `[C1-6]` an old refresh token works once more within 10 seconds without rotating; after 10 seconds it revokes the session.
- `[C1-7]` refresh after 30 idle minutes, or 10 hours after sign-in → refused.
- `[C1-8]` a password over 72 bytes → refused.
- `[C1-9]` a session that must change its password can call only `change_password` and `logout`.
- `[C1-10]` after logout, the session's access token fails on the next request.
- `[C1-11]` the signed token matches the RFC 7515 HS256 test vectors and PostgREST accepts it.
- `[C1-12]` no app role can read the JWT secret, from a table or from a database setting.
- `[C1-14]` signing in again in the same browser revokes the previous session; its access token fails on the next request.
- `[C1-13]` 5 failures from another IP do not lock the user's own IP; 20 from anywhere do.

### C2 — Users and roles · CDC §2, §7 (Administrateur)

What: the Sysadmin creates users, sets one role, deactivates and reactivates, resets passwords, lists and revokes sessions, and reads the security log.

Rules
- No user is ever deleted.
- New user and password reset: the Sysadmin sets a temporary password; the user must change it (C1).
- Role change and deactivation need a reason (audited) and revoke all the user's sessions.
- The Sysadmin cannot change their own role or deactivate themselves. At least one active Sysadmin must always exist.
- The `system` user cannot sign in, cannot be edited, and only writes opening entries drafts (F8).
- Security log: sign-ins, failures, locks, refresh reuse, session revocations, user changes, and permission denials taken from the technical logs (P6). "Suspicious" = 3+ failures within 15 minutes for one email or one IP, any refresh reuse, or any permission denial.

Edge cases
- *The Sysadmin creates a second account for himself as Finance manager.* → The database cannot know two accounts are one person. Allowed, audited, visible to the Auditor. Documented as a known limit of any software control.
- *A user is deactivated while they have drafts.* → Drafts stay. Any accountant may discard a draft whose maker is inactive (audited).
- *A Finance manager's password is reset while a validation is running.* → The validation either commits whole or not at all; the next request is refused.

Done when
- `[C2-1]` Sysadmin reading `core.entry` → permission denied.
- `[C2-2]` a role change writes one audit row with the role before and after and the reason.
- `[C2-3]` Sysadmin changing their own role → refused.
- `[C2-4]` deactivating the last active Sysadmin → refused.
- `[C2-5]` a role change revokes every session of that user.
- `[C2-6]` the `system` user cannot sign in.

### C3 — Chart of accounts (CGNC) · RG_REF_01, RG_REF_02

What: the CGNC chart, seeded. Accountants and Finance managers add sub-accounts, edit labels, deactivate accounts.

Rules
- Number: digits only, 4 to 8 digits, first digit 1–8, unique (RG_REF_01). The number never changes; the label can (audited).
- Parent = the longest existing account number that is a prefix of the new one. A sub-account must have a parent and inherits `needs_party`.
- Only active leaf accounts (no sub-accounts) take lines ("postable").
- Collective accounts (3421 customers, 4411 suppliers, 4481 asset suppliers, 4421 customer advances, and their children) need a party on every line.
- No delete (RG_REF_02). Deactivation is refused while the account has a non-zero balance in the open year, or is used by an active template, a journal default or a bank account.

Edge cases
- *Add 61251 under 6125, which already has lines.* → Allowed. Old lines stay on 6125; new lines must go to sub-accounts. Reports roll up by prefix, so totals do not move.
- *A deactivated account in old reports.* → Still shown; it just takes no new lines.

Done when
- `[C3-1]` `9123`, `612`, `61A1` → refused.
- `[C3-2]` duplicate number → refused.
- `[C3-3]` posting to a non-postable or inactive account → refused.
- `[C3-4]` a line on 3421 without a party → refused at submit.
- `[C3-5]` deactivating an account with a balance, or used by an active template → refused.
- `[C3-6]` a sub-account of 4411 needs a party.

### C4 — Parties · CDC §8b, RG_REF_03

What: customers and suppliers.

Rules
- Fields: kind (customer / supplier / both), name, professional yes/no, ICE, IF, RC, address, city, contact name, email, phone, payment terms in days, active.
- ICE: exactly 15 digits with a valid mod-97 key, required when professional (RG_REF_03), unique among active parties.
- Payment terms (loi 69-21): default 60 days, allowed 0–120 by written agreement. 121–180 only with the reference of the sector decree that allows it (stored on the party).
- No delete. Deactivation is refused while the party has a non-zero balance on any collective account. Every edit audited with before/after.
- Individuals (non-professional): only what invoicing needs (G8).

Edge cases
- *Supplier without ICE.* → Only possible if marked non-professional. Its invoices give no TVA deduction (RG_TVA_02, F4/F6); the UI shows a badge.
- *Same ICE typed for a second party.* → Refused; the message names the existing party.

Done when
- `[C4-1]` professional party with a 14-digit ICE → refused.
- `[C4-2]` editing a party writes one audit row holding the old and new values.
- `[C4-3]` payment terms of 181 days → refused; 150 days without a sector decree → refused.
- `[C4-5]` a 15-digit ICE with a wrong key → refused.
- `[C4-4]` deactivating a party with a balance → refused.

### C5 — Company, journals, fiscal years, periods · CDC §8b, RG_REF_04

What: who the company is, the books, the calendar.

Rules — company
- One company row: name, legal form, address, city, ICE, IF, RC, TP, CNSS, capital, phone, email; mode `live` or `demo`. The Finance manager edits it (audited). The demo date exists only in demo mode (G3).

Rules — journals
- Seeded: `ACH` Purchases, `VTE` Sales, `BQ` Bank, `CAI` Cash, `OD` General, `AN` Opening (system only).
- The Finance manager creates journals (code 2–4 capitals, fixed) and edits labels. A bank or cash journal has a default account.
- An entry in a bank or cash journal must have at least one line on that journal's account or one of its sub-accounts.

Rules — fiscal years and periods
- The Finance manager opens the **first** fiscal year (1 to 24 months). Its monthly periods are created with it. Every later year is opened by the annual close (F8).
- Years never overlap, follow each other with no gap, and only one is open at a time (RG_REF_04, D7).
- Periods are calendar months cut at the year's edges: a year starting 15/03 has a first period 15/03–31/03. Periods never overlap and cover the year with no gap.

Edge cases
- *Opening 2026 while 2025 is open.* → Refused. The annual close closes 2025 and opens 2026 in one step.
- *First year of 18 months.* → Allowed (≤ 24); periods are still calendar months.

Done when
- `[C5-1]` opening a 12-month year creates 12 open periods.
- `[C5-2]` a second open year → refused.
- `[C5-3]` an overlapping year → refused.
- `[C5-4]` an entry in `BQ` without a line on its account → refused.
- `[C5-5]` setting a demo date while the company is in live mode → refused.
- `[C5-6]` a year starting 15/03 gets a first period 15/03–31/03 and a last one ending 14/03; two overlapping periods → refused.

### C6 — Rules as data: TVA rates, templates and the engine · RG_FAC_01, CDC §8a · D1

What: tax rates and posting patterns are rows. One engine turns a template + items into draft lines. The Finance manager edits the rules.

Rules — TVA rates
- TVA codes are data. Each has a label and a treatment: taxable, exempt with deduction, exempt without deduction, export, suspension, out of scope. Only taxable codes have a rate above 0. Rates are rows per code with a start date `valid_from`, so a code can follow the 2024–2026 steps (for example 14 % → 16 % → 18 % → 20 %). Seeded: `T20`, `T10`, `T14`, `T7`, `EXO_D`, `EXO`, `EXPORT`, `SUSP`, `HC`.
- The rate for a date = the row of that code with the latest `valid_from` on or before that date.
- A rate is never edited: a change is a new row. Its `valid_from` must fall after the end of the last closed period, so no closed month changes meaning. Future dates are fine.

Rules — templates
- A template has a code, label, journal and lines. Each line: side (D/C), account (fixed, or chosen by the user within an allowed prefix such as `6`), amount kind (`ht`, `tva`, `ttc`, `amount`), party needed yes/no.
- Publishing creates version n+1 and retires n. Retiring is allowed; drafts keep the version they used and still validate.
- At publish the template must balance by construction: debit kinds and credit kinds must match under `ttc = ht + tva`, and `amount` on both sides. Fixed accounts must be postable; prefixes must exist.
- Seeded templates are listed in DATA-MODEL §3.6.

Rules — engine
- Input: template, date, party, label, piece ref, document, and either `items` (each: HT, TVA code, chosen accounts) or one `amount`.
- Output lines:
  - one **base line** per (account, TVA code) for `ht` lines, summing the items; it carries the TVA code;
  - one **tax line** per TVA code with a rate above 0, for `tva` lines: tax = HT sum of that code × rate, rounded half-up once per code; it carries the TVA code;
  - one `ttc` line = all bases + all taxes (never rounded on its own, so the draft always balances);
  - `amount` lines take the amount.
- A line whose amount is 0 is not created (no tax line for a 0 % code; its base line stays, because the TVA return reports exempt, export and suspended sales in their own sections).
- Purchases may set the tax of a code to the amount printed on the supplier's invoice, within ±0,01 × the number of items of that code (each item's own rounding can drift at most half a centime).
- Purchases marked "not deductible" (supplier without ICE, RG_TVA_02), and items on an account excluded by CGI art. 106-I (prefixes stored as data, e.g. missions and receptions), put the tax into the base lines and create no tax line for it. With several base lines for one code, the tax is split by HT share, half-up; the last cent goes to the largest line.
- The engine never writes to the ledger. A dry run (preview) returns the lines and writes nothing.

Edge cases
- *No rate exists for the date.* → `SYNC-RULE-01`, naming the code and date.
- *User picks 7111 for an expense template whose prefix is `6`.* → Refused.
- *Rate changes on 1 July; a June invoice is entered on 3 July.* → Uses the June rate: the document date decides, not the typing date.
- *A Finance manager back-dates a new rate into a closed month.* → Refused.
- *A template is retired while drafts use it.* → They keep their version and validate normally.

Done when
- `[C6-1]` `PUR_EXP`, HT 2 250,00, T20 → lines 2 250,00 / 450,00 / 2 700,00, balanced.
- `[C6-2]` HT 0,25, T14 → TVA 0,04 (half-up), TTC 0,29.
- `[C6-3]` adding T20 = 0,22 from 2025-07-01 changes nothing for a June draft.
- `[C6-4]` an account outside the allowed prefix → refused.
- `[C6-5]` every rule change writes one audit row (category `rule`).
- `[C6-6]` two items at T20 and one at T10 → one tax line per code, each carrying its code; one base line per (account, code).
- `[C6-7]` a printed-tax override within tolerance is accepted; beyond it → refused.
- `[C6-8]` a rate whose `valid_from` falls in a closed period → refused.
- `[C6-9]` publishing an unbalanced template → refused.
- `[C6-10]` a not-deductible purchase posts TTC to the expense and has no 34552 line.
- `[C6-11]` a preview writes no row anywhere.
- `[C6-13]` a code with rate history 14 % (2023), 16 % (2024), 18 % (2025), 20 % (2026) gives the rate of each invoice's date.
- `[C6-12]` non-deductible tax of 100,01 over two equal base lines → 50,01 and 50,00; the draft balances.

### C7 — Drafts (maker side) · CDC §8c, RG_ECR_01, RG_ECR_05

What: accountants write drafts by hand, from a template, from a plugin (invoice, bank line, TVA return) or as a reversal (C9).

States

```
draft ──submit──▶ submitted ──validate──▶ posted
  ▲  ◀─withdraw──     │
  │                   └──reject (reason)──▶ rejected ──edit+submit──▶ submitted
  └─ discard (from draft or rejected) ──▶ discarded
```

Rules
- Only the maker edits, and only in `draft` or `rejected`. Each edit of the draft or its lines adds 1 to the draft's version.
- At most 500 lines per draft.
- An unbalanced draft can be saved (the screen shows the difference); it cannot be submitted.
- Submit runs every posting check of C8 except "who validates", plus every plugin draft check (C16). Blockers refuse; warnings are shown and kept.
- Piece ref is required to submit (RG_ECR_05). One document (PDF/JPG/PNG, ≤ 5 MB) can be attached.
- Same party + same piece ref already posted or pending → warning "possible duplicate", not a block.
- Drafts never count in official reports (RG_ETAT_01).

Edge cases
- *Draft dated in a closed month.* → Save works; submit is refused and the message names the first open period.
- *Draft dated after today.* → Submit refused (`SYNC-ECR-08`). Entries record what happened.
- *A second accountant tries to edit Salma's draft.* → No rows change (row security).
- *The maker edits the lines of an invoice's draft by hand.* → Submit is refused by the invoice plugin: lines must come from the invoice (F4).

Done when
- `[C7-1]` editing a line bumps the draft version by 1.
- `[C7-2]` a submitted draft cannot be edited by anyone.
- `[C7-3]` submitting an unbalanced draft → `SYNC-ECR-01`.
- `[C7-4]` another accountant's update touches 0 rows.
- `[C7-5]` submit lists every blocker from every plugin check, not just the first.
- `[C7-6]` a duplicate piece ref gives a warning, not a refusal.
- `[C7-7]` a draft with 501 lines → refused.

### C8 — Validation and posting (checker side) · RG_ECR_01–04, CDC §8c

What: the Finance manager opens a submitted draft and validates or rejects it (reason of at least 10 characters). Validation copies it into the ledger in one transaction: all or nothing.

The request carries the version the manager saw. Checks, in order (the first failure is the message; unlike submit, which lists every problem for the maker, validation is a gate and records one refusal code):
1. Caller is a Finance manager.
2. Draft is `submitted`.
3. Version still matches.
4. Caller is not the maker (user ids).
5. At least 2 lines; total debit = total credit (RG_ECR_01).
6. Every account postable and active; party present on collective accounts; bank/cash journals touch their account (C5).
7. Piece ref present.
8. Date ≤ today, inside an open period of the open fiscal year (RG_ECR_04).
9. If it is a reversal: the target is not already reversed, is not a reversal, is not an opening entry.
10. Plugin draft checks (blockers only), then plugin walls at insert (C16).

Then: next number for that journal and year, insert entry + lines, run the deferred checks (balance, plugin reactions, seal — C12, C16), mark draft `posted`, write audit.

Numbering (RG_ECR_03, D5): per journal, per fiscal year, from 1, no gaps. The number is given at validation, so numbers follow the order entries enter the ledger. Shown as `ACH-0004`.

Edge cases
- *Maker withdraws, edits and resubmits while the manager has the old version open.* → Refused: "This draft changed since you opened it. Reload it." (`SYNC-ECR-09`).
- *Two managers validate the same draft at the same second.* → One wins; the other gets "already validated".
- *Month closed between submit and validate.* → Refused; maker redates and resubmits.
- *Something fails after the number was taken.* → The whole transaction rolls back, counter included. No gap.
- *Kenza wrote a draft as Accountant, later became Finance manager.* → She still cannot validate it: the check compares user ids, not roles.
- *"Validate all" in the UI.* → Each draft goes through the same function; own, stale and blocked drafts are skipped and reported.
- *Opening entries drafted by the `system` user.* → The Finance manager validates them like any draft; maker ≠ checker holds.

Done when
- `[C8-1]` valid draft → entry with number = previous + 1; lines equal the draft's.
- `[C8-2]` stale version → refused.
- `[C8-3]` maker validating own draft → refused.
- `[C8-4]` UPDATE, DELETE, TRUNCATE on ledger tables → refused for every app role and for the engine role.
- `[C8-5]` a forced failure after numbering leaves the counter unchanged.
- `[C8-6]` a direct INSERT into ledger tables by any app or plugin role → permission denied.
- `[C8-7]` a refused validation leaves exactly one `refusal` audit row and no other change.

### C9 — Reversal · RG_ECR_02, CDC §8c · D4

What: an accountant picks a validated entry and requests its reversal. Sync creates a reversal draft that goes through maker-checker like any draft.

Rules
- Same journal as the original, same lines, debit and credit swapped, same TVA codes. Label "Reversal of ACH-0004". Linked to the original.
- Dated today, which by rule is in an open period: late corrections land in the current month, never in a closed one.
- Plugin draft checks run at request time: if a plugin refuses, no draft is created.
- The original never changes. "Reversed by ACH-0009" is computed from the link.

Edge cases
- *Reverse an entry that already has a reversal, posted or pending.* → Refused.
- *Reverse a reversal.* → Refused. Post the correct entry instead.
- *Reverse an opening entry (AN).* → Refused.
- *Reverse an entry from a closed month.* → Allowed; that is the point.
- *Reverse an entry with a matched line (invoice or bank).* → Refused until unmatched; the message names the match.
- *Reverse a customer invoice's entry.* → Refused: an issued invoice is cancelled by a credit note (F4).
- *Reverse an entry with TVA lines in a filed TVA period.* → Allowed: the reversal is dated today, outside the locked period, and lands in the current return.

Done when
- `[C9-1]` a reversal draft has swapped lines and the same totals.
- `[C9-2]` a second reversal of the same entry → refused.
- `[C9-3]` after posting, the trial balance equals the one before the original was posted.
- `[C9-4]` reversing an entry with an active match → refused, naming the match.

### C10 — Period lock and reopen · RG_ECR_04, RG_ETAT_04 · D6

What: the core part of closing. The Close screen (F8) shows the checklist on top.

Rules
- The Finance manager closes a month. Refused if: the month has not ended (`ends_on < core.today()` is required, so today always falls in an open period and a reversal dated today can always post); a draft (draft, submitted or rejected) is dated in it; an earlier month of the year is still open; any plugin close check reports a blocker.
- A closed month takes no new entry. The database refuses it, whatever the caller.
- Reopen (RG_ETAT_04): Finance manager only, reason required, only the most recently closed month, never inside a closed year. Audited. A reopened month keeps its TVA lock: TVA corrections go into a later return as `late` items.

Edge cases
- *Close and validate race on the same month.* → Row locks; whichever starts first wins, the other gets a clear refusal.
- *Reopen March while April is closed.* → Refused (would break the order of the books).

Done when
- `[C10-1]` an entry dated in a closed month → refused, even from the engine.
- `[C10-2]` close with a pending draft → refused; the message lists the drafts.
- `[C10-3]` reopen without a reason → refused; reopen of a non-latest month → refused.
- `[C10-4]` close blocked by a plugin check → refused; the message lists the plugin's blockers.
- `[C10-5]` closing the current month before its last day → refused.

### C11 — Audit trail · RG_AUD_01, RG_AUD_03, CDC §8f

What: one row per sensitive action: when, who, role, session, IP, action, object, values before and after, reason.

Recorded: sign-in events (C1); user and session changes; account, party, journal, company, rate, template, TVA setting, bank rule, checklist changes; draft create, edit, submit, withdraw, reject, discard; validate; reversal request; fiscal year open and close; period close and reopen; plugin actions (matching, statement import and void, TVA preparation, inbox dismiss); exports; refusals (below).

Rules
- Append-only, same walls as the ledger, chained (C12).
- The Auditor reads everything and filters by user, date, category, action, object. The Sysadmin reads only `security` and `admin`. Nobody else reads it.
- Password and token hashes never appear in before/after values.
- IP = the client address that Caddy writes into `X-Forwarded-For`. Caddy overwrites any value the client sent (P1).
- **Refusals:** when a role that is allowed to call a sensitive function is refused by a business rule (self-validation, stale version, closed period, plugin blocker…), one row is written with category `refusal`, the function, the object and the error code. The function undoes its own partial work and returns the error with its HTTP status. Calls by roles that lack the grant are stopped by PostgreSQL itself; they appear in the technical logs with the user id (P6) and in the security log as suspicious (C2).
- Draft editing errors (a field refused while typing) are not refusals and are not recorded.

Edge cases
- *Someone scripts thousands of refused calls to flood the trail.* → The per-IP limits at the edge (P1) cap the rate; every row stays, so the flood itself is evidence.

Done when
- `[C11-1]` each action in the list produces exactly one row with the right before/after (validation included: no second row from the draft's status change).
- `[C11-2]` UPDATE or DELETE on the audit table → refused.
- `[C11-3]` the Auditor sees all rows; the Accountant sees none; the Sysadmin sees only `security` and `admin`.
- `[C11-4]` a refused sensitive call → one `refusal` row, no other change.
- `[C11-5]` an `X-Forwarded-For` sent by the client is not the recorded IP.

### C12 — Integrity check (hash chains) · added (§12 A4) · D12

What: two chains. Every ledger entry gets a seal row, and every audit row carries its own link. Each link = SHA-256 of (previous link's hash + the row's canonical content). The Auditor presses "Check integrity"; Sync recomputes both chains and names the first broken link.

Why: database permissions stop the app and its users, not a database superuser. The chain does not prevent such an edit; it makes it visible.

Rules
- Ledger seal: written by a deferred check once all of the entry's lines exist, right after the check that proves the entry balances. Validation forces deferred checks to run before it returns, so a failure is still caught and recorded (C11). It covers the entry, every line (by line number), the attached document's SHA-256 and the meta.
- The first link hashes an empty previous hash (`coalesce(prev_hash, '')`), not `NULL`, which would make every hash `NULL`.
- Canonical content is built by **one** function used by both the writer and the checker, so the two cannot drift. Timestamps in UTC microseconds, amounts with exactly 2 decimals, JSON in PostgreSQL's normal form; the result does not depend on session settings.
- Writes to each chain are one at a time (transaction lock). The seal lock is always taken before the audit lock (validation seals, then audits), so the two never deadlock.
- **Chain head** = last seal id + its hash. It is printed on every export stamp (C15) and written into every backup manifest (P5), so copies of it live outside the database.
- The Auditor runs the check on demand; the nightly job runs it too (P6) and also checks that the heads it stored last time are still in the chain with the same hash. The Sysadmin sees only "ok" or "broken" and the time.

Edge cases
- *A superuser changes one amount.* → The check names that entry.
- *A superuser deletes the last entry and its seal.* → Nothing inside the database can notice a cut tail. It shows when the head is compared with one printed earlier (an export, a backup manifest). That is why heads leave the system.
- *A superuser rewrites the whole chain after editing.* → Same answer: only a head kept outside catches it.
- *A seal row is missing in the middle.* → Reported as a gap.

Done when
- `[C12-1]` fresh database → check passes.
- `[C12-2]` a superuser changes one amount → check names that entry.
- `[C12-3]` a superuser changes one audit row → check names that row.
- `[C12-4]` for 1 000 random entries, the stored seal equals the checker's recomputation.
- `[C12-5]` a deleted seal in the middle of the chain → reported as a gap (found by the broken `prev_hash` link; a skipped id from a rolled-back validation is not a gap).
- `[C12-7]` the first seal and the first audit row have a non-null hash.
- `[C12-6]` a chain rewritten from an earlier head → the nightly check fails against the stored head.

### C13 — Read models · RG_ETAT_01, CDC §3 performance

What: the shared views and functions every screen and report builds on.

Rules
- Ledger lines view: validated lines with entry ref, date, journal, party, TVA code, reversed flag, reversal flag.
- Balances: by account and by (account, party) for a date range; opening balance from the start of the fiscal year.
- Trial balance for a date range: per account, opening, debit, credit, closing; totals.
- Every report function takes an optional `upto_seal`: only entries whose seal id is up to it count. Seal ids follow commit order (one seal at a time, under the seal lock), so a pin taken at time t never gains an entry that commits later. Entry ids do not have this property: an entry can get id 41 and commit after 42. The ledger is append-only, so this replays the books exactly as they were at any export (C15).
- Official figures use validated entries only. A separate "preview with drafts" exists, always labelled, never exported.
- Target: trial balance for a year of 50 000 lines in under 1 second on the M1 (the CDC asks under 5 s).

Done when
- `[C13-1]` on demo data, total debit = total credit.
- `[C13-2]` performance test passes.
- `[C13-3]` a report with `upto_seal = N` ignores entries whose seal is above N, including an entry with a lower id that committed after the pin.

### C14 — Rebuild and demo data · CDC §5 (jeu de démonstration)

What: one command rebuilds everything from zero, with demo data that obeys every rule.

Rules
- `make reset`: removes the volumes, starts the services, applies all migrations (P3), loads the scenario, runs the database tests. Under 90 seconds.
- Demo data is created through the same functions users call: drafts by the demo accountant, validated by the demo finance manager, invoices, payments, statements, TVA returns and closes included. No raw insert into ledger, plugin or audit tables, so the seed itself proves the rules.
- Scenarios: `june` (default, matches the mockup) and `yearend` (demo step 9).
- The demo date is set by the loader only, with the company in demo mode (C5).

Done when
- `[C14-1]` reset from an empty machine ends with all tests green.
- `[C14-2]` in the demo data, no entry has maker = checker and every entry has a seal.
- `[C14-3]` the loader writes only through demo users' sessions: every audit row it causes has a session id.

### C15 — Export log and stamp · CDC §8a, §8e, §8f · D11

What: before any file leaves the system, the browser asks the database for a stamp. Data leaving is a sensitive action.

Rules
- `export_log(kind, params)` checks the role against the export matrix (F11), checks the parameters (period inside a known year, layout exists), writes one audit row (category `export`) and returns the stamp.
- The stamp holds: export id, generated at (real time), user name and role, kind, period, `upto_seal` (last seal id at that moment) and its hash, the chain head (C12).
- The file is then built only from data read with that `upto_seal`.
- Exports are official only: previews with drafts cannot be exported.
- A stamp is a trace, not a signature: anyone can regenerate the same file from the same stamp and compare.

Edge cases
- *Someone edits an exported Excel file and shows it as official.* → Regenerate from the stamp's export id; the figures differ.
- *New entries are validated while a long export builds.* → `upto_seal` pins the state; the file does not mix two states.
- *The tab is closed after the stamp, before the file is saved.* → The audit row stays: an attempt is still data leaving.

Done when
- `[C15-1]` each export kind is refused for every role outside its matrix row.
- `[C15-2]` the stamp's chain head equals the integrity check's head at that moment.
- `[C15-3]` one export call writes exactly one audit row with its parameters.

### C16 — Plugin contract (studs), enforced

What: each plugin owns one schema through its own database role, and reaches core only through the studs below. Grants make this a wall, not a promise.

Studs (the only ways in):
1. **Read** core through granted views and functions.
2. **Create drafts** with the engine (C6) or with explicit lines, always as the calling user, so maker-checker holds.
3. **Attach data** to a draft under its own key in `meta` (an invoice plugin writes `meta.inv`, never `meta.bank`). The meta is copied to the entry at validation.
4. **React** to a validation: a deferred AFTER INSERT trigger on `core.entry` that reads `NEW.meta`, run at a position declared in the plugin registry. It fires once all the entry's lines exist (validation forces deferred checks to run before it returns), so a reaction can use line ids.
5. **Refuse** a posting: a BEFORE INSERT trigger on `core.entry_line` or `core.entry` that raises a `SYNC-…` error.
6. **Check a draft**: register a function that returns blockers and warnings; it runs at submit, at validation and at reversal request.
7. **Block a close**: register a function that returns blockers for a month.

Never: add columns to core tables; INSERT, UPDATE or DELETE core rows directly; store a total that can be computed from `core.entry_line`; write another plugin's schema. A plugin may read another plugin's views only when DATA-MODEL §7 lists that dependency (example: TVA reads invoice matches).

Its own records follow the same walls when they are records: matches, statement lines, TVA items and checklist ticks are append-only.

Done when
- `[C16-1]` no plugin role has INSERT, UPDATE, DELETE or TRUNCATE on any core table (catalog test).
- `[C16-2]` a plugin writing `meta` under another plugin's key → refused.
- `[C16-3]` core migrations alone build a working database: all C tests pass with no plugin installed.
- `[C16-4]` no function in an app schema is executable by `PUBLIC`; each function's grants equal its Caller column.
- `[C16-5]` plugin reactions run in their declared order (invoice, bank, then TVA), whatever their names.

---

## 6. Platform (services around the database)

### P1 — Edge: Caddy · D16

What: the only door. TLS, security headers, limits, routing.

Rules
- Only Caddy publishes ports (443, and 80 redirecting to 443). Postgres, PostgREST and the jobs service sit on an internal network with no host port.
- TLS: Caddy's internal CA on the laptop; a real certificate when deployed on a domain. HSTS one year.
- Routes: `/api/*` → PostgREST (prefix removed); everything else → the built UI (hashed assets cached for a year, `index.html` never cached).
- `X-Forwarded-For` is set by Caddy, replacing anything the client sent.
- Headers on every response:
  - `Content-Security-Policy`: `default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; font-src 'self'; connect-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'`. If the PDF engine needs WebAssembly, `'wasm-unsafe-eval'` is added to `script-src` and nothing else. Never `'unsafe-inline'` or `'unsafe-eval'`.
  - `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Permissions-Policy: camera=(), microphone=(), geolocation=()`, `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Resource-Policy: same-origin`.
- Limits: request body 256 KB on `/api` (a 500-line draft or a long statement import fits), 6 MB on the one upload route `/api/rpc/document_upload` (the Inbox adds an item to an uploaded document; it has no upload of its own); per IP: 10 logins per minute, 30 refreshes per minute, 600 API calls per minute. Over the limit → 429. (Caddy is built with its rate-limit module, pinned.)

Done when
- `[P1-1]` the headers above are present on `/` and on `/api` responses.
- `[P1-2]` the 11th login in one minute from one IP → 429.
- `[P1-3]` Postgres and PostgREST ports are not reachable from the host.
- `[P1-4]` a body over the limit → 413.
- `[P1-5]` the CSP contains neither `'unsafe-inline'` nor `'unsafe-eval'`.

### P2 — Services, configuration, secrets

What: what runs, how it is configured, where secrets live.

Rules
- Compose services: `db` (PostgreSQL 16), `api` (PostgREST), `web` (Caddy + built UI), `jobs` (scheduler, P5–P6), and a one-shot `migrate`. Every image pinned by digest. Healthchecks; `api` waits for `db`, `web` for `api`.
- Secrets (JWT secret of at least 32 random bytes, database passwords) are Docker secret files, never baked into images or committed. `.env.example` lists names only.
- PostgREST: exposed schemas listed in DATA-MODEL §12; anonymous role `anon`; pre-request `core.check_request`; at most 5 000 rows per response (exports page through); OpenAPI follows privileges; plan output disabled.
- Database roles get statement timeouts (15 s for app roles, 60 s for jobs).
- Postgres: SCRAM passwords, logs as JSON (P6), tuned for 8 GB.

Done when
- `[P2-1]` the resolved Compose configuration contains no secret value.
- `[P2-2]` every app role has a statement timeout.
- `[P2-3]` every image reference is pinned by digest.

### P3 — Migrations · D14

What: the database is built only by migrations, applied by dbmate.

Rules
- `db/migrations/<timestamp>_<name>.sql`, forward only. Each runs in one transaction. A fix is a new migration; down sections stay empty.
- Reference data (CGNC accounts, journals, TVA rates, templates, statement layouts, command words, TVA settings) are migrations. Demo data is never a migration.
- The first migration (as superuser) creates roles and extensions. Everything else is owned by `sync_owner` or by a plugin's owner role.
- After migrating, `db/schema.sql` is dumped and committed; CI checks it matches.
- A lint step refuses migrations that DROP, UPDATE, DELETE or TRUNCATE ledger, audit or other append-only tables.

Done when
- `[P3-1]` on a fresh database, migrate then status → nothing pending.
- `[P3-2]` the committed `schema.sql` equals the dump of a fresh migrate.
- `[P3-3]` a migration with a DELETE on `core.entry_line` fails the lint.

### P4 — Tests and CI · D15

What: every rule is a test; red never merges.

Rules
- Database: pgTAP, one file per feature, test names start with their id.
- UI: Vitest for logic (number parsing G2, formatting, refresh coordinator, CSV mapping, export builders).
- End to end: Playwright, one spec per demo step (§8) plus a role-matrix smoke test, against the full stack with demo data.
- A traceability script lists every id in this file and every test name; any id without a test, or test with an unknown id, fails the build.
- GitHub Actions on every pull request: lint and type check, schema check (P3), database tests, UI tests, end-to-end tests, image build, dependency audit (high and above fails), secret scan. Branch protection on `main` requires all of them.

Done when
- `[P4-1]` the traceability script fails when an id has no test, and when a test names an unknown id.
- `[P4-2]` the 9 demo steps pass end to end.

### P5 — Backups and restore test · D17

What: scheduled backups, kept long enough, and proven restorable.

Rules
- Daily 01:30: a custom-format dump made with a read-all backup role (it bypasses row security, which is forced on every table; it writes nothing), without the JWT key's row (restored from the secret file), plus a manifest: time, size, SHA-256, both chain heads, entry count, trial-balance digest.
- Retention: 14 daily, 8 weekly, 24 monthly. After each annual close, a year-end backup kept at least 10 years (G8).
- Weekly restore test: restore the latest dump into a scratch database, run the integrity check there, compare heads, counts and digest with the manifest. Result recorded as a job run.
- `make backup`, `make restore FILE=…` (refuses a non-empty database without `FORCE=1`).
- Backups live on their own volume, files mode 0600. Off-site copies and encryption are the operator's duty in v1 (documented); built in v1.1.

Edge cases
- *A dump is cut short by a full disk.* → Its manifest checksum fails; the restore test marks it failed; the Sysadmin sees it on Home.
- *Restoring an old backup.* → Possible; the restored chain heads show exactly which state came back.

Done when
- `[P5-1]` backup then restore gives the same trial balance and chain heads.
- `[P5-2]` the restore test marks a corrupted dump as failed.
- `[P5-3]` retention pruning never removes a year-end backup.
- `[P5-4]` the backup succeeds with row security forced on every table, and the dump holds no JWT secret.

### P6 — Jobs and technical logs · CDC §8f

What: one scheduler runs the routine work; the Sysadmin reads technical logs inside the app.

Rules
- The `jobs` service runs: backup and restore test (P5), nightly integrity check (C12), log ingest every minute, purge of old sessions and old technical logs. Each run writes a job row: job, start, end, status, short detail (sizes, counts, heads — never book data).
- Logs ingested into `ops.tech_log`:
  - Caddy access and error log (JSON file);
  - Postgres log (JSON file), with the user id: the pre-request check puts it in the connection's application name;
  - the jobs' own output.
- Redaction at ingest: request path without query string; no headers except user agent; for Postgres only time, severity, SQL state, message, role and user id; never the statement text or parameters (Postgres is set to log no parameters).
- PostgREST's own process log stays on its standard output (read with `docker compose logs api`). Its request outcomes appear through Caddy and its SQL errors through Postgres.
- Technical logs are purged after 90 days. Audit rows are never purged.
- The Sysadmin reads logs and job runs; nobody writes them through the API.

Done when
- `[P6-1]` a request to `/api/…?email=eq.x` appears in the technical log without its query string.
- `[P6-2]` a permission-denied call appears with the caller's user id.
- `[P6-3]` every job run writes one row with its status.
- `[P6-4]` the purge removes technical logs older than 90 days and touches no audit row.

---

## 7. Features (one plugin each)

Each feature is one schema + one screen, plugged in through the studs (C16). Data in DATA-MODEL §8.

### F1 — Shell, users, security log, audit viewer, technical logs · CDC §8f, §9

What: everything around the books: sign-in, the frame, and the admin and audit screens.

Rules — shell
- Sign-in page; must-change-password page; "signed out" page that says why (idle, revoked, role changed).
- Access token in memory only. On page load the UI calls refresh (cookie) to get one. Refresh runs about 1 minute before expiry, only if the user did something in the last 30 minutes. One tab refreshes at a time (Web Locks); the new token is shared with the other tabs (BroadcastChannel).
- Rail by role (menus hide what a role cannot use; the database still refuses, G5):

| Role | Rail |
|---|---|
| Accountant | Home, Inbox, Journal, Invoices, Bank, TVA, Reports, Close, Settings (parties, accounts) |
| Finance manager | Home, Inbox, Journal (To validate), Invoices, Bank, TVA, Reports, Close, Settings |
| Auditor | Home, Journal, Invoices, Bank, TVA, Reports, Close, Audit, Integrity |
| Sysadmin | Home, Users, Security, Technical logs |

- Demo date badge (G3). Command bar (F10) on every page.
- Amount inputs follow G2 with a live preview; date inputs `dd/mm/yyyy`.
- Errors: the sentence from the database as is, the code in small text. 401 → sign-in; 403 → the sentence, no retry.

Rules — Settings
- Accountant: parties (C4) and sub-accounts (C3).
- Finance manager: the same, plus company profile (C5), journals, bank accounts (F5), TVA rates and settings (C6, F6), templates, bank rules (F5), close checklist items (F8).
- Each change shows who changed what and when.

Rules — Users (Sysadmin)
- List with role, active, last sign-in, open sessions. Create (temporary password), change role (reason), deactivate / reactivate (reason), reset password, list and revoke sessions.

Rules — Security log (Sysadmin)
- Filters: user, email, IP, date, event. Suspicious rows flagged (C2). Export (F11).

Rules — Audit viewer (Auditor; Sysadmin limited to security and admin)
- Filters: user, date range, category, action, object type and id. Detail shows before/after as a field-by-field difference and links to the object. Export of the filtered extract (F11).

Rules — Integrity (Auditor)
- "Check integrity" runs C12 and shows both chains: ok, or the first broken row with a link. Shows the current chain head to copy.

Rules — Technical logs (Sysadmin)
- Source (Caddy, Postgres, jobs), level, time range, text search. Read-only. A jobs panel: last backup, last restore test, last integrity check, each with time and status.

Edge cases
- *Page reload.* → The cookie gives a new access token silently; no token is ever in localStorage or sessionStorage.
- *Cookies blocked by the browser.* → Sign-in works for the page's lifetime; a reload asks to sign in again, and the sign-in page says why.
- *Two users in two tabs of the same browser.* → One browser profile holds one session: signing in as Kenza in tab B ends Salma's session; tab A shows "Signed in as someone else in this browser".

Done when
- `[F1-1]` each role sees exactly its rail items, and direct navigation to another role's page shows "not allowed".
- `[F1-2]` after a reload the user is still signed in, and localStorage and sessionStorage hold no token.
- `[F1-3]` 30 minutes without activity → signed out with the reason shown.
- `[F1-4]` Sysadmin pages never call a books endpoint (network assertion).
- `[F1-5]` the audit viewer shows the field-by-field difference for a party edit.
- `[F1-6]` the API offers no write path into technical logs or job runs.

### F2 — Inbox · CDC §8c · added (§12 A2)

What: documents come in, drafts and invoices go out. No OCR: the accountant reads the document and types the amounts; Sync does the rest.

Rules
- Upload PDF, JPG or PNG, at most 5 MB. The type is read from the file's first bytes, not from its name. The same file twice (same SHA-256) gives back the existing document and says when and by whom it came in.
- Item states: `new` → `drafted` (a live draft uses it) → `posted` (that draft is posted); `dismissed` (reason required) can be restored. Only dismiss and restore are stored; the others are computed.
- From an item the accountant:
  1. picks the party (search by name or ICE; or creates one, C4);
  2. gets a suggestion: the template used most in the party's last 3 posted entries, with the account last used ("Same template as your last 3 from this supplier");
  3. fills the amounts; sees a preview of the lines (C6 dry run);
  4. creates either a **supplier invoice** (F4, for any purchase on credit) or a **plain draft** (cash purchase, bank fee note…). The document is attached; the item is linked through `meta.inbox`.
- Viewer: images shown from a blob; PDFs drawn to a canvas with pdf.js. Uploaded files are never served inline as web pages: downloads are `attachment` with `nosniff`.

Edge cases
- *A PNG renamed `.pdf`.* → Stored as PNG; the name is kept but the type follows the bytes. A file that is none of the three → refused.
- *5 MB + 1 byte.* → Refused, before upload by the UI and again by the edge and the database.
- *Encrypted or broken PDF.* → Stored and attachable; the viewer says "Can't preview this file".
- *One document backs two drafts (invoice, then its payment).* → Allowed; the item shows both.
- *An item is dismissed and its draft is later discarded.* → It stays dismissed.

Done when
- `[F2-1]` a file whose first bytes are not PDF, JPEG or PNG → refused.
- `[F2-2]` uploading the same file twice → one document, one item.
- `[F2-3]` the suggestion is the most frequent template of the party's last 3 posted entries.
- `[F2-4]` the preview writes no row.
- `[F2-5]` the item state follows its draft: `drafted`, then `posted`.

### F3 — Journal · CDC §8c

What: the ledger and the drafts workspace: read, write, validate, reverse.

Rules
- Tabs: Entries (validated), Drafts (mine / all), To validate (Finance manager). Filters: journal, period or date range, account (number or prefix), party, status, amount range, text (label, piece ref, entry ref). Pages of 50 rows, keyset pagination.
- Entry panel: lines with TVA codes, maker and checker with times, piece viewer, seal status, reversal links, plugin links (invoice, bank match, TVA return), audit history (Auditor).
- T-account panel: one account over a period; opening balance, debits, credits, closing.
- Draft editor (maker, own drafts): header, line grid, balance bar ("Difference 120,00", orange), live problems list, "From template", attach document, submit / withdraw / discard. Drafts show "Number given at validation".
- Validation panel (Finance manager): opens the draft at its current version; Validate, or Reject with a reason of at least 10 characters. "Validate selected" calls the function once per draft and reports the skipped ones with why (own, changed, blocked).
- Reverse (Accountant): shows the mirror lines before confirming; plugin refusals are shown as returned.
- The Auditor reads everything and writes nothing.

Edge cases
- *The manager has a draft open; the maker withdraws it.* → Validate returns "changed" or "wrong state"; the panel reloads it.
- *A filter over 50 000 lines.* → Indexed; first page in under 1 second.

Done when
- `[F3-1]` filter by account prefix `61` returns only lines on accounts starting with 61.
- `[F3-2]` the T-account closing balance equals the trial balance for that account and range.
- `[F3-3]` "Validate selected" reports own and changed drafts as skipped, with the reason.
- `[F3-4]` reject without a reason → refused.
- `[F3-5]` an Auditor's session has no write action available, and the API refuses each one.

### F4 — Invoices, payments, matching · CDC §8d, RG_FAC_01–04, RG_TVA_02

What: customer invoices issued by Sync, supplier invoices received, credit notes, payments, matching, statuses, aged balance, party history.

Rules — invoices
- Kinds: `sale` (we issue), `sale_credit` (credit note we issue), `purchase` (supplier's invoice), `purchase_credit` (supplier's credit note).
- Header: party, invoice date (the document's date), due date (invoice date + party terms; editable within 0–120 days, up to 180 if the party has a sector decree), posting date (the entry's date; defaults to the invoice date, or the first open day if that month is closed), supplier's number (purchase kinds: required; unique per supplier among invoices not cancelled), notes.
- Items: description, quantity (> 0, 3 decimals), unit price (≥ 0), discount % (0–100), TVA code, account (sales: prefix `71`; purchases: prefix `6`). Asset purchases are booked as a `PUR_ASSET` draft (on 4481, with the party) from the Inbox, and matched like any party line. Item HT = quantity × unit price × (1 − discount), rounded half-up.
- Writing or changing an invoice regenerates its draft with the engine (C6): journal `VTE` or `ACH`, one base line per (account, code), one tax line per code, one TTC line on 3421 or 4411 with the party. The draft carries `meta.inv`.
- Purchases: tax per code may be set to the printed amount (tolerance C6). A supplier without ICE makes the invoice not deductible (RG_TVA_02): TTC goes to the expense, no 34552 line, a badge says why.
- The invoice is frozen once its draft is submitted; it can change again only if the draft is rejected or withdrawn.
- A sale invoice can be validated only if the company profile has ICE, IF, RC and address, and a professional customer has an ICE (CGI art. 145).
- Numbering (RG_FAC_02): sale invoices `FAC-2025-0006`, credit notes `AV-2025-0001`, gapless per fiscal year, given when the entry is validated. An invoice dated before the last numbered one gets a warning at submit, not a refusal: an invoice dated in a closed month must still be able to post (Q4).
- At numbering, the seller's and customer's details are saved with the invoice; a reprint uses them, so a later address change never alters an issued invoice.
- Credit notes reference one posted invoice of the same party. Items are copied and may be reduced (partial credit). The total credited can never exceed the invoice's TTC.
- An issued sale invoice is never reversed: it is cancelled by a credit note (C9 refuses the reversal). A purchase invoice's entry can be reversed (booking error); the invoice becomes `cancelled`.

Rules — payments and matching
- "Record payment" from one or more invoices of one party: template `CUST_PAY`/`SUPP_PAY` (bank) or `CUST_PAY_CASH`/`SUPP_PAY_CASH`; amount defaults to the open amount; method (transfer, cheque, card, cash, bill of exchange); the planned allocation is stored in `meta.inv`. When the payment entry is validated, the matches are created.
- Payment evidence (CGI art. 106-II): every payment records its method and proof: cheque number, transfer reference, bill number, or for an offset the signed agreement attached. Cash is only possible on a cash journal. The TVA return and the relevé des déductions read the method from this record, never from the journal alone.
- Manual matching (lettrage): the accountant picks debit and credit lines of the same party on the same collective account and an amount. Partial matching is allowed; no line can be matched beyond its amount.
- Unmatching adds a row that points at the match; nothing is edited. A reason is required.
- Matching never changes a balance: it writes no ledger line.
- Lines of opening entries (AN), of reversed entries and of reversals cannot be matched.
- Customer advance (acompte) received before the invoice: "Record advance" uses `CUST_ADVANCE` (bank → 4421, the full amount, with its TVA code). When the invoice exists, "Apply advance" posts `ADVANCE_APPLY` (4421 → 3421, same party), and that line is matched to the invoice like a payment.
- Cash paid to one supplier above 5 000 MAD TTC in a day or 50 000 MAD in a month → warning on the payment draft: the TVA above the limit will not be deductible (CGI art. 106-II, applied in F6).

Rules — statuses (RG_FAC_04, computed, never stored)
- `draft`, `submitted`, `rejected`, `discarded` (from the draft); then `open`, `partly paid`, `paid`, `overdue` (open and due date before today, with days late), `credited` (fully credited), `cancelled` (purchase entry reversed).

Rules — aged balance and history
- Aged balance as of a date, customers (3421) or suppliers (4411, 4481), per party: not due, 1–30, 31–60, 61–90, 91–120, over 120 days past due (the last two follow loi 69-21), and unapplied payments or credits. Each party's total equals its balance on the collective account at that date.
- Open items live across fiscal years: a 2026 payment matches a 2025 invoice line. Opening entry lines on collective accounts never take part (F8).
- Party history: invoices, payments, open amount, average days to pay over 12 months, templates used.

Edge cases
- *Customer pays more than the open amount.* → The rest stays unapplied on the party and shows in the aged balance; it can be matched later.
- *One transfer pays two invoices, the second partly.* → One payment entry, two matches.
- *Invoice dated in a closed month or a locked TVA period.* → Posting date moves to the first day that is both in an open month and after the last TVA lock; the invoice date stays as printed.
- *Invoice to an individual.* → Allowed; no ICE printed.
- *The supplier's number is reused by the same supplier.* → Refused, unless the earlier invoice is cancelled.
- *Credit note above what remains to credit.* → Refused, with the remaining amount.
- *Matching lines of two different parties.* → Refused.
- *Total invoice of 0.* → Refused.
- *A supplier invoice mixes supplies and an asset.* → The supplies become the purchase invoice; the asset part a `PUR_ASSET` draft on the same document. The duplicate-piece warning (C7) is expected and shown.
- *Quantity 0,333 at 3,00.* → Item HT 1,00 (0,999 rounded half-up, per item).

Done when
- `[F4-1]` a sale invoice with T20 and T10 items → one base line per (account, code), one 4455 line per code, one 3421 TTC line with the party.
- `[F4-2]` invoice numbers are given at validation; a rejected invoice validated later leaves no gap.
- `[F4-3]` an invoice cannot change once its draft is submitted.
- `[F4-4]` a payment with a planned allocation creates the matches at validation; the invoice becomes `paid`.
- `[F4-5]` a partial payment → `partly paid` with the right open amount.
- `[F4-6]` an overpayment shows as unapplied in the aged balance.
- `[F4-7]` aged balance per party = party balance on 3421 (and 4411) at the same date.
- `[F4-8]` reversing a sale invoice's entry → refused, naming the credit note path.
- `[F4-9]` a credit note above the remaining amount → refused.
- `[F4-10]` a supplier without ICE → no 34552 line; TTC on the expense.
- `[F4-11]` a duplicate supplier number → refused.
- `[F4-12]` `overdue` follows the due date and `core.today()`.
- `[F4-13]` validating a sale invoice while the company ICE is missing → refused.
- `[F4-14]` unmatching adds a row and leaves the match row unchanged.
- `[F4-15]` submitting FAC dated 10/06 after FAC-0006 dated 12/06 → warning, not refusal.
- `[F4-16]` changing a customer's address after numbering leaves the invoice PDF unchanged.
- `[F4-18]` a cheque payment without its number → refused at submit; a compensation without the signed agreement → refused.
- `[F4-17]` an advance applied to an invoice: 3421 shows the invoice settled by the advance plus the balance payment; 4421 is back to 0.

### F5 — Bank · added (§12 A1)

What: bank statement lines come in and are matched to ledger lines on the bank account; the reconciliation report proves both agree.

Rules — accounts and import
- Bank account (Finance manager): an account under 514 (5141 or a sub-account of it), its journal, bank name, RIB (24 digits, key checked modulo 97).
- At most 1 000 lines per import; the screen splits a longer file into consecutive statements by date.
- Import a CSV statement with a saved profile per bank: delimiter, encoding, date format, decimal separator, header rows, columns (date, label, reference, and either one signed amount or both a debit and a credit column). The file is parsed in the browser and every row is checked again in the database.
- The accountant types the statement's opening and closing balances from the bank's document. Import is refused if opening + lines ≠ closing, if the dates overlap another statement of that account, or if the opening differs from the previous statement's closing.
- Statement lines never change. A wrong import is voided whole (reason); voided lines are kept and ignored. Voiding is refused while any of its lines is matched.

Rules — matching
- A match group joins statement lines and ledger lines on that bank account with equal sums (money in on the statement = debit on the account). One-to-one, one-to-many, many-to-one.
- A line is in at most one active group. Unmatching adds a row (reason).
- Suggestions: same amount within ±5 days first, then bank rules.
- An unmatched statement line can become a draft: the bank rules (Finance manager: label pattern → template and account) prefill template, date and amount; `meta.bank` carries the line; when the entry is validated the match is created.
- An entry and its reversal can be matched together as a zero group, so neither stays "unmatched".

Rules — reconciliation and close
- Reconciliation as of a date: statement balance, ledger balance, unmatched ledger lines, unmatched statement lines; the equation ledger balance + unmatched statement lines − unmatched ledger lines = statement balance is shown and must hold.
- Close check `bank_matched`: a month closes only if each active bank account has a statement reaching the month end and no unmatched statement line dated in or before the month. Unmatched ledger lines (cheques not yet cashed) are allowed and listed.

Edge cases
- *A cheque written in June is cashed in July.* → At June close it is an unmatched ledger line: allowed, listed in the reconciliation.
- *A bank fee with no entry yet.* → "Create draft" from the line; it matches itself when validated.
- *Statements from 15/06 to 15/07.* → Coverage rule is met for June.
- *File with `1 234,50` and comma separators.* → Profile says comma decimal; G2 parsing; preview before import.
- *A matched ledger line's entry is reversed.* → Refused while matched (C9).

Done when
- `[F5-1]` a RIB with a wrong key → refused.
- `[F5-2]` an import whose lines don't lead from opening to closing → refused.
- `[F5-3]` overlapping statement dates on one account → refused.
- `[F5-4]` a match group with unequal sums → refused.
- `[F5-5]` a line already in an active group cannot join another.
- `[F5-6]` a draft made from a statement line is matched automatically when validated.
- `[F5-7]` the reconciliation equation holds on the demo data.
- `[F5-8]` an unmatched statement line dated in the month blocks the month close.
- `[F5-9]` voiding a statement with a matched line → refused.
- `[F5-10]` a profile with a debit column and no credit column → refused.

### F6 — TVA · CDC §8a, RG_TVA_01–05

What: settings, returns, drill-down, validation and lock, filing, payment, deadlines, deduction rules.

Rules — settings (Finance manager, rules as data)
- Regime: `encaissements` (legal default) or `débits` (option). A change applies from the first day of a later month.
- Periodicity: monthly or quarterly. A change applies from the start of a fiscal year. Quarterly is refused when last year's taxable sales reached 1 000 000 MAD (monthly is then mandatory).
- Regime: switching to `débits` is an option the company must have declared to the tax administration; the setting asks for the declaration's date and keeps it.
- Deadline rule: return filed and paid by the last day of the month after the period (data, editable if the law changes).
- Cash limits for deduction: 5 000 MAD TTC per day and 50 000 MAD per month, per supplier (CGI art. 106-II), with `valid_from`, and what is lost above them: the whole TVA of the payment (default) or only the share above the limit. See §15.
- Excluded expenses (CGI art. 106-I): account prefixes whose TVA is never deductible, as data.
- Account roles: 4455 collected, 34552 deductible goods and services, 34551 deductible assets, 4456 TVA due, 3456 TVA credit.

Rules — what a return counts (items)
- An **item** is one source of TVA with a date, a code, a base and a tax: either a ledger line or a payment match.
- Collected, regime `débits`: tax lines on 4455 (and their base lines), by entry date.
- Collected, regime `encaissements`: payment matches on sale invoices, by payment date. Tax = matched amount × the invoice's tax / its TTC, per code, net of credit notes already matched to it. Matches against credit notes are not cash and are not items. Unmatches and refunds count negative.
- Deductible, both regimes (CGI art. 101: the right arises in the month of payment): payment matches on purchase invoices, pro-rata as above, by payment date.
- Customer advances: TVA is due when an advance is received. The advance's 4421 line is an item at its payment date (tax = amount × rate / (1 + rate)). Applying it to the invoice is a transfer, not a payment, so it adds nothing; later payments count pro-rata as usual. The invoice's TVA is declared once in total.
- Entries with tax lines and no collective account line (cash sale, cash purchase, bank fee with TVA) were paid on the spot: their tax lines are items at the entry date, in both regimes.
- Cash limit: on cash payments to one supplier above the limits, the deductible tax is lost (whole, or above the limit, per the setting); it is listed as not deductible, and Sync proposes a draft moving it to an expense (`TVA_NONDED`).
- One year limit (CGI art. 101): a deductible item not declared within 12 months after its payment month is `expired`: listed, not counted.
- An invoice's TVA is declared once. A regime change applies only to invoices dated from its start; invoices before it stay under the old regime until they are settled. (Transition items for open invoices: v1.1, §14.)
- Credit: the last validated return's credit is carried in. Net = collected − deductible − credit carried. Above 0 → TVA due; below 0 → new credit.

Rules — returns
- TVA periods are calendar months (or quarters), whatever the fiscal year: a fiscal year starting 15/03 still files a March return covering 01/03–31/03.
- A return covers one month or one quarter, per the settings in force. It can be prepared only once the period is over. The accountant prepares it: Sync lists every item not yet in a validated return and dated up to the period end. Items from earlier periods are labelled `late` (this is also how a missed invoice is caught up: it lands in the next return). Under encaissements, payments on customer or supplier accounts that are not matched to an invoice are listed as a warning: their TVA is missing until they are matched.
- Preparing creates the return and its settlement draft (journal `OD`, dated the period's last day):
  D 4455 collected · C 34552 / 34551 deductible · C 3456 credit carried · then C 4456 due, or D 3456 new credit. A negative figure flips its line's side.
- "Refresh" rebuilds the draft from the current items.
- Validation = the Finance manager validates the settlement draft (maker-checker). In the same transaction the TVA plugin stores the item list of the return, checks that its totals equal the settlement lines, and locks the period.
- **Lock:** after validation, any new ledger line on a TVA account, or carrying a TVA code, dated inside the period → refused (`SYNC-TVA-01`). The same check runs at submit, so the maker learns it before the manager does.
- Drill-down: each figure → its items → entry, invoice or match.
- Return document (F11), with the relevé des déductions (CGI art. 112: one row per deductible item with the supplier's IF and ICE, invoice, description of the goods or services, HT, TVA, payment method and date): the official form's sections: sales by rate (base, tax), exempt sales, deductions on goods and services, deductions on assets, credit carried, TVA due or credit.
- **Filing:** validating is not filing. After filing on SIMPL, the accountant records the filing date and the receipt number. Until then the return is `validated`, not `filed`.
- Payment: "Record payment" creates a `TVA_PAY` draft (D 4456 / C bank) linked to the return.
- Status (computed): `preparing`, `submitted`, `validated`, `filed`, `paid`; `late` if not filed by the deadline or not paid by it.
- Deadline alert: Home and TVA show the next return due and the days left; orange from 7 days before, and when late.
- Close check `tva_filed`: monthly → the month's return is validated (locked); quarterly → at the quarter's last month, the quarter's return is validated. Filing is tracked apart, with its own deadline and `late` flag, so December can close in the first days of January without waiting for the filing deadline. A stub period (not ending on a month's last day) has no TVA check.

Edge cases
- *Encaissements: a June invoice paid on 3 July.* → July return.
- *A June payment matched only in July, after June is filed.* → The item is dated in June, so it goes into July's return labelled `late`.
- *A match is undone after its return was filed.* → A negative item in the next return; a new match is a new positive item.
- *Débits: a June invoice posted in July because June was closed.* → The entry date decides: July return.
- *Figures change between prepare and validate (a payment was validated meanwhile).* → Validation refused: "TVA figures changed since prepared; refresh the return."
- *Cash purchase of 7 000 MAD TTC from one supplier in a day.* → Default (`whole`): all its TVA is not deductible, listed and proposed for `TVA_NONDED`. With `excess`: tax × 2 000 / 7 000 is lost.
- *Advance of 12 000 TTC at T20 in May, invoice of 30 000 TTC in June, balance paid in July.* → May: 2 000 tax; July: 3 000 tax; total 5 000, declared once.
- *Customs, prorata for mixed activity.* → Not in v1 (§14).

Done when
- `[F6-1]` débits: June tax lines on 4455 make the June collected figure, by code.
- `[F6-2]` encaissements: a June invoice paid in July is in the July return, pro-rata.
- `[F6-3]` deduction falls in the month of payment, in both regimes.
- `[F6-4]` a supplier without ICE gives no deduction (RG_TVA_02).
- `[F6-5]` cash payments above 5 000 MAD a day to one supplier → deduction lost per the `over_limit` setting; the lost tax is listed.
- `[F6-6]` a carried credit reduces the TVA due; a negative net becomes a new credit.
- `[F6-7]` after validation, a TVA line dated in the period → refused.
- `[F6-8]` an item in a validated return is never offered again.
- `[F6-9]` late items appear in the next return, labelled `late`.
- `[F6-10]` figures changed between prepare and validate → validation refused.
- `[F6-11]` an advance's TVA is in the return of its payment month, and is not counted again when its invoice is paid.
- `[F6-12]` the deadline is the last day of the month after the period; `late` if not filed by it.
- `[F6-13]` the month close is blocked until the period's return is validated; filing is not required to close.
- `[F6-14]` the settlement entry balances and its 4456 line equals the TVA due.
- `[F6-15]` a deductible item more than 12 months after its payment month → `expired`, not counted.
- `[F6-16]` after a regime change no invoice's TVA is counted twice.
- `[F6-17]` quarterly periodicity with last year's sales ≥ 1 000 000 MAD → refused.
- `[F6-18]` an item on an account excluded by 106-I gives no deduction.
- `[F6-19]` preparing the current month before it ends → refused.
- `[F6-20]` an unmatched customer payment in the period is listed as a warning when preparing.
- `[F6-21]` the return export includes the relevé des déductions, one row per deductible item.
- `[F6-23]` a deductible item paid by an entry with no payment record is listed as `no_evidence` and not counted; after `payment_evidence_add` it counts in the next return.
- `[F6-22]` export, exempt with deduction and suspension sales appear in their own sections.

### F7 — Reports · CDC §8e, RG_ETAT_01, RG_ETAT_02

What: general ledger, journal report, trial balance, CPC, bilan; year N and N−1.

Rules
- All built on the read models (C13). Official = validated entries only. "Preview with drafts" is labelled "Preview — not official" and cannot be exported.
- One fiscal year at a time; a range crossing two years is refused.
- Trial balance: level (class, 2, 3, 4 digits, full account), date range; opening, debit, credit, closing; totals.
- General ledger: account range and dates; running balance; each line links to its entry.
- Journal report (livre-journal): one journal and a date range, entries in number order, totals.
- CPC and bilan follow the CGNC model layouts, stored as data and seeded by migration; the app cannot edit them (§12 X9). Accounts map to rubrics by prefix (longest prefix wins), so a new sub-account inherits its parent's rubric.
- Reclassification by sign: each party's balance on a collective account is placed by its own sign (a customer with a credit balance goes to the liabilities rubric for customer advances, never netted against other customers); a bank account with a credit balance goes to treasury liabilities.
- The bilan's assets show gross, depreciation and provisions, and net.
- Before the year is closed, the bilan's "Résultat net de l'exercice" equals the CPC result.
- The N−1 column comes from the previous, closed year; empty for a first year.
- If assets ≠ liabilities, the bilan shows a blocking alert listing the cause (a balance on an unmapped prefix) and refuses export (RG_ETAT_02).

Edge cases
- Livre d'inventaire (loi 9-88): for a closed year, the closing balance of every account, the bilan and the CPC in one export (`inventory_book`).
- *A balance on a class 8 account (allowed by RG_REF_01, mapped nowhere).* → Blocking alert naming the account.
- *A report while opening entries are pending.* → Banner "Opening entries not posted yet"; figures shown as they are.

Done when
- `[F7-1]` trial balance: total debit = total credit, and closing debits = closing credits.
- `[F7-2]` every seeded postable account maps to exactly one rubric.
- `[F7-3]` the demo bilan balances, and its result line equals the CPC result.
- `[F7-4]` a customer with a credit balance appears in liabilities, not netted.
- `[F7-5]` a preview with drafts is labelled and its export is refused.
- `[F7-6]` the journal report lists entries in number order with no gap.
- `[F7-7]` the N−1 column equals the closed year's own figures.
- `[F7-8]` a range across two fiscal years → refused.
- `[F7-9]` the livre d'inventaire of a closed year equals its closing trial balance, bilan and CPC.

### F8 — Close · CDC §8e, RG_ETAT_03, RG_ETAT_04

What: the month track (a checklist on top of C10) and the annual close.

Rules — month track
- For each month, one checklist: no drafts dated in it (core); earlier months closed (core); bank covered and matched (F5); TVA filed when due (F6); manual items.
- Manual items are data (Finance manager): label, scope (month or year), active. Examples: "Cash counted", "Payroll booked", "Stock counted" (year), "Depreciation booked" (year), "Corporate tax booked" (year).
- Accountant or Finance manager ticks or unticks an item with an optional note. Each tick is a new row; the latest row wins. Audited.
- Each blocker links to the screen that fixes it. The Finance manager closes; reopen per C10.

Rules — annual close (Finance manager)
- Allowed only when: every month of the year is closed; no draft is dated in the year; the bilan balances; every TVA return of the year is validated; every year-scope manual item is ticked.
- One transaction:
  1. the year becomes `closed`;
  2. the next year (12 months, starting the next day) is created and opened with its periods;
  3. the opening entries draft is built by the `system` user and submitted (the function that does this only builds `AN` drafts from the closed year, and takes no lines from any caller): journal `AN`, dated the new year's first day, one line per balance-sheet account (classes 1–5) with a non-zero closing balance, except collective accounts, which get one line per party with a non-zero balance instead (never both), and the result (classes 6–7) on 1181 "Résultats nets en instance d'affectation".
- The Finance manager validates the AN draft (maker = `system`). If it is rejected, "Rebuild" builds it again from the closed year; since that year cannot change, the lines come out the same.
- Before the year closes, drafts dated in the next year can be written and saved; they can be submitted once the year is open. In practice December closes in the first days of January, once its TVA return is validated.
- Until AN is posted: the new year's reports show a banner, and its first month cannot close.
- A closed year never reopens in v1. A mistake found later is fixed by an entry in the open year.
- Result allocation after the shareholders' meeting is an ordinary draft by the accountant (1181 → reserves, retained earnings, dividends); the checklist reminds it.

Edge cases
- *A loss year.* → 1181 on the debit side.
- *A party whose invoices and payments net to 0 at year end.* → No AN line; its open items, if any, still show through their original lines.
- *The close fails halfway (a bug, a lost connection).* → Nothing changes: both years stay as they were.

Done when
- `[F8-1]` each blocker is listed with its link, and the database refuses the close while any remains.
- `[F8-2]` tick, untick, tick → three rows; the state is the latest.
- `[F8-3]` annual close with an open month or a missing TVA return → refused.
- `[F8-4]` AN lines equal the closing balances of classes 1–5: per account, and per party on collective accounts (no account-level line there); the result is on 1181.
- `[F8-5]` a failure during the annual close leaves both years unchanged.
- `[F8-6]` after AN is posted, the new year's opening trial balance equals the closed year's closing bilan accounts.
- `[F8-7]` the aged balance is the same before and after the annual close.
- `[F8-8]` the new year's first month cannot close before AN is posted.

### F9 — Home · CDC §2, §8e

What: one page per role with what matters today. All figures computed, official only.

Rules
- Accountant and Finance manager: revenue, expenses and result (month and year to date, with last month and the same month last year); cash (class 51); receivables; payables; overdue invoices (count, amount); next TVA deadline; to-do (Accountant: rejected and waiting drafts; Finance manager: drafts to validate, months ready to close).
- 4-week cash projection: today's cash, then per week: + open customer invoices due that week (overdue ones in week 1, flagged), − open supplier invoices due that week, − TVA due if its deadline falls in that week. Ending cash per week; a negative week is orange. Labelled "Projection from due dates — not official".
- Auditor: last integrity check result, recent refusals, reopenings and reversals, discarded drafts.
- Sysadmin: failed sign-ins in 24 hours, locks, suspicious events, active sessions, last backup, restore test and integrity status. No book figure.

Edge cases
- *First year, no N−1.* → Comparisons hidden, not zero.
- *Demo date.* → Every "today", "overdue" and "this week" follows `core.today()`.

Done when
- `[F9-1]` each card equals the matching report figure (revenue = class 71 in the CPC for the range; cash = class 51 in the trial balance).
- `[F9-2]` week 1 of the projection includes overdue receivables, flagged.
- `[F9-3]` the Sysadmin home calls no books endpoint.
- `[F9-4]` the TVA card turns orange 7 days before the deadline.

### F10 — Command bar · added (§12 A6)

What: one box (⌘K / Ctrl K) to find anything and to start common entries by typing.

Rules
- Search: entries by ref, invoices by number, parties by name or ICE, accounts by number or label, screens by name. Results respect the caller's rights.
- Commands (Accountant): `paid <supplier> <amount> [date] [cash]`, `received <customer> <amount> [date]`, `fee <amount> [date]`, `invoice <customer> <amount> [code]`. French words work too (`payé`, `reçu`, `frais`, `facture`). The words are data.
- The parser is a deterministic grammar in the browser (unit-tested); the words are data read from the database. The database re-checks the amount and finds the party by name similarity before it proposes anything. Amounts follow G2; dates: `today`, `yesterday`, `dd/mm`, `dd/mm/yyyy`.
- A command returns a proposal (template, party, amount, date, and for payments an open invoice of the same amount to match), shown as a preview. Nothing is written until the accountant confirms; then the normal draft or invoice path runs (C7, F4).

Edge cases
- *`paid Al Baraka 2,700.50`.* → Refused: both a comma and a dot (G2).
- *Two parties match the name.* → A short list to choose from.
- *No party matches.* → Offer to create it.
- *Unknown first word.* → Treated as a search.
- *An Auditor types a command.* → Search only.

Done when
- `[F10-1]` `paid Al Baraka 2700` → a `SUPP_PAY` proposal with that party and 2 700,00; nothing written.
- `[F10-2]` `2,700.5` and `2,700` → refused; `2,7` → parsed as 2,70 and shown.
- `[F10-3]` an open invoice of the same amount is proposed for matching.
- `[F10-4]` an Auditor cannot create anything from the bar.
- `[F10-5]` French words give the same proposals as English ones.

### F11 — Exports · CDC §7, §8a, §8e, §8f · D11

What: Excel and PDF files built in the browser from the same functions as the screens, and a full-ledger CSV.

Rules
- Engines: ExcelJS (Excel) and @react-pdf/renderer (PDF), loaded only when an export starts. Fonts: the self-hosted IBM Plex files, embedded.
- Flow: choose kind and parameters → `export_log` (C15) → stamp → read data with the stamp's `upto_seal` → build → download as `sync_<kind>_<period>_<export id>.<ext>`.
- Every PDF page has the stamp in its footer (export id, generated at, by, period, chain head short form). Every Excel file has a `Stamp` sheet and the same values in its document properties.
- Excel: amounts are numbers with 2-decimal format; text from data is always written as text, never as a formula. CSV: a cell starting with `=`, `+`, `-`, `@`, tab or carriage return is prefixed with `'`.
- A PDF is limited to 5 000 lines; above, Sync offers Excel or CSV.

| Kind | Formats | Accountant | Finance manager | Auditor | Sysadmin |
|---|---|---|---|---|---|
| Trial balance | PDF, Excel | ✓ | ✓ | ✓ | – |
| General ledger | PDF, Excel | ✓ | ✓ | ✓ | – |
| Journal report | PDF, Excel | ✓ | ✓ | ✓ | – |
| CPC, bilan | PDF, Excel | ✓ | ✓ | ✓ | – |
| TVA return | PDF, Excel | ✓ | ✓ | ✓ | – |
| Aged balance | PDF, Excel | ✓ | ✓ | ✓ | – |
| Bank reconciliation | PDF, Excel | ✓ | ✓ | ✓ | – |
| Invoice / credit note | PDF | ✓ | ✓ | ✓ | – |
| Full ledger | CSV | ✓ | ✓ | ✓ | – |
| Livre d'inventaire | PDF, Excel | ✓ | ✓ | ✓ | – |
| Party data (CNDP access) | PDF | – | ✓ | – | – |
| Audit trail extract | PDF, Excel | – | – | ✓ | – |
| Security log | Excel | – | – | – | ✓ |

- Invoice PDF carries every mention of CGI art. 145: seller name, legal form, address, ICE, IF, RC, TP; customer name, address and ICE (professional); number and date; items with quantity, unit price and HT; TVA per rate; TTC; due date and payment terms; a credit note also names the invoice it credits. A second export of the same invoice is marked "Copy".

Edge cases
- *50 000-line general ledger.* → Excel works (a few seconds); PDF refused with the suggestion; CSV is fastest.
- *A label like `=HYPERLINK(...)`.* → Stays text in Excel and CSV.

Done when
- `[F11-1]` every export kind calls `export_log` before reading data (network assertion).
- `[F11-2]` two files from the same stamp have identical figures.
- `[F11-3]` a label `=1+1` stays text in Excel and in CSV.
- `[F11-4]` the invoice PDF contains every art. 145 mention.
- `[F11-5]` the Sysadmin can export only the security log.
- `[F11-6]` a PDF over 5 000 lines → refused with the Excel/CSV suggestion.

---

## 8. Demo script → features

| Step | Shows | Needs |
|---|---|---|
| 1 | Sysadmin: security log, a suspicious lock, technical logs, backup status | C1, C2, C11, F1, P5, P6 |
| 2 | Supplier invoice from the Inbox; accountant submits, manager validates | F2, F4, C6–C8 |
| 3 | A mistake fixed by reversal | C9, F3 |
| 4 | Customer invoice, payment matched, aged balance | F4 |
| 5 | TVA return prepared, validated, locked | F6 |
| 6 | CPC → bilan, exported to PDF with its stamp | F7, F11, C15 |
| 7 | Month closed from its checklist | C10, F8, F5 |
| 8 | Auditor: read-only, audit trail, integrity check, audit extract | C11, C12, F1, F11 |
| 9 | Annual close and opening entries (`yearend` scenario) | F8 |

Each step is one Playwright spec (P4).

---

## 9. Not a feature, but required

- `docs/PRIVACY.md`: the personal data inventory (G8). Written.
- `docs/DECISIONS.md`: the decisions D1–D17 cited in this file. Written.
- `docs/design/`: use case, class and sequence diagrams in Mermaid (CDC §5). To write.
- `docs/MANUAL.md`: user manual per role (CDC §5). To write.
- Final report: outside the repo (CDC §5).

---

## 10. Build order (slices)

One slice = migration(s) + screen + every Done-when of its ids green. The next slice starts only then.

| Slice | Content |
|---|---|
| S0 | Platform skeleton: P1, P2, P3, P4 (empty app, CI green) |
| S1 | Sign-in and users: C1, C2, C11, audit chain of C12, F1 (shell, users, security) |
| S2 | Referentials: C3, C4, C5 |
| S3 | Rules and drafts: C6, C7, C16 |
| S4 | Ledger: C8, C9, seal of C12, C13, F1 integrity |
| S5 | Journal screen: F3 |
| S6 | Periods: C10, F8 month track |
| S7 | Inbox: F2 |
| S8 | Invoices: F4 |
| S9 | Bank: F5 |
| S10 | TVA: F6 |
| S11 | Reports and exports: F7, C15, F11 |
| S12 | Annual close: F8 |
| S13 | Home: F9 |
| S14 | Command bar: F10 |
| S15 | Operations: P5, P6, F1 audit viewer and technical logs |
| S16 | Demo scenarios, C14, the 9 Playwright steps |

---

## 11. CDC traceability

| CDC rule | Sync | Enforced by |
|---|---|---|
| RG_REF_01 | C3 | check constraint |
| RG_REF_02 | C3 | no DELETE grant, FK |
| RG_REF_03 | C4 | check constraint |
| RG_REF_04 | C5 | unique index, function |
| RG_ECR_01 | C7, C8 | function + deferred trigger |
| RG_ECR_02 | C8, C9 | grants + triggers |
| RG_ECR_03 | C8 | counter table |
| RG_ECR_04 | C8, C10 | trigger |
| RG_ECR_05 | C7, C8 | function + NOT NULL |
| RG_FAC_01 | C6, F4 | engine |
| RG_FAC_02 | F4 | counter table, trigger |
| RG_FAC_03–04 | F4 | triggers, views |
| RG_TVA_02 | F4, F6 | engine, draft check |
| RG_TVA_01, 03–05 | F6 | functions, triggers, views |
| RG_ETAT_01 | C13, F7 | views |
| RG_ETAT_02 | F7 | function, export refusal |
| RG_ETAT_03 | F8 | function |
| RG_ETAT_04 | C10 | function |
| RG_AUD_01 | C11 | triggers, functions |
| RG_AUD_02 | G8, C11, P5 | append-only, no delete path, year-end backups |
| RG_AUD_03 | C11, §3 | grants, row security |
| RG_AUD_04 | G8, C4 | inventory, minimisation |
| Hashed passwords | C1 | bcrypt |
| RBAC | §3 | database roles + row security |
| HTTPS | P1 | Caddy TLS, HSTS |
| ACID | C8, F8 | one transaction |
| < 5 s reports | C13 | index + test |
| Backup | P5 | scheduled dumps + restore test |
| Exports (§8a, §8e, §8f) | C15, F11 | stamp + audit |
| Technical logs (§8f) | P6, F1 | ingest + read-only screen |
| Interoperability (§7) | F11 | Excel, CSV |

---

## 12. Changes to the CDC (flagged)

Changed
- **X1 Exports.** Back in (D11). Added on top: a stamp with the chain head on every file.
- **X2 Who edits rules.** CDC gives TVA rates and journals to the Accountant. Sync: Finance manager (D1).
- **X3 Numbering order.** RG_ECR_03 "chronological" is read as the order entries enter the ledger (validation), not the date printed on the document (D5). Both are stored and immutable.
- **X4 Stricter closing.** Drafts block a month close, not only the year close. Months close in order; only the latest reopens (D6).
- **X5 One open year.** RG_REF_04 kept strictly (D7); real firms often work on two years in January.
- **X6 Sysadmin sees no books** (D2). CDC is silent; chosen for separation of duties.
- **X7 Payment terms.** Default 60 days, maximum 120; up to 180 only with a sector decree reference: loi 69-21.
- **X8 Technical logs.** Caddy, Postgres and job logs are in the app; PostgREST's own process log stays on its standard output (P6).
- **X9 Statement layouts.** CPC and bilan layouts are seeded data, changed only by migration, not in the app.
- **X10 Year close is final.** No year reopen in v1; corrections go into the open year.

Added (not in the CDC)
- **A1 Bank screen.** CDC lists bank reconciliation as future work. Sync imports CSV statements and matches by hand with suggestions.
- **A2 Inbox.** Document → draft or invoice through a template. No OCR.
- **A3 Posting templates** as data, plus the engine.
- **A4 Hash chains** (C12).
- **A5 Cash projection** on Home.
- **A6 Command bar.**
- **A7 Demo date** setting.
- **A8 Opening journal** `AN`.
- **A9 Report preview with drafts**, always labelled (RG_ETAT_01).
- **A10 Credit notes** (needed to cancel an issued invoice lawfully).
- **A11 Refusals in the audit trail** (C11).
- **A12 Reproducible exports** (`upto_seal`, C13, C15).
- **A15 Invoice snapshot** at numbering (F4).
- **A13 TVA deduction limits and exclusions** (CGI art. 101, 106-I, 106-II), advances, filing record.
- **A14 Plugin walls as database roles** (C16).

CDC §5 deliverables: §9.

---

## 13. Changes to the mockup

- **Account numbers follow the CGNC**: customers 3421 (mockup 4411), suppliers 4411 (4111), bank 5141 (5121), transport 6142 (6143), TVA recoverable 34552 (3455), water and power 6125 (6126), vehicle 2340 (2111). Labels in French.
- **Sysadmin cannot validate, close or see the books.** "Only an admin can reopen it" becomes "Only a finance manager can reopen it, with a reason."
- **The Finance manager does not reverse.** The accountant requests the reversal; the manager validates it. The reversal stays in the original's journal (mockup used OD).
- **Audit log** in the menu only for Auditor and Sysadmin.
- **Inbox "learned from your last 3 documents"** becomes "same template as your last 3 from this supplier" (computed from history; the file is not read).
- **Drafts have no number.** The mockup's draft "Acme FAC-0006" becomes "Acme — number given at validation"; validated invoices read `FAC-2025-0006`.
- **Reports draft toggle** labelled "Preview — not official".
- **Numbers** shown as `2 700,00`.
- **Demo date badge** on every screen when a demo date is set.
- **Fictional demo names**: real brands are replaced (DATA-MODEL §11).

---

## 14. Not in v1 (known v1.1 list)

Second factor at sign-in · signed PDFs · structured e-invoicing (CGI art. 145-IX) · OCR · automatic bank feeds · multi-currency · fixed-asset register and depreciation schedules · TVA prorata for mixed activity · corrective TVA returns for a filed period · TVA transition items on a regime change · customs imports · migration lint for destructive column changes on append-only tables · JWT key rotation without downtime · TVA withholding (RAS, art. 117) · late-payment penalties and the loi 69-21 declaration · ESG, financing table and ETIC statements · several companies · two open years · year reopen · off-site encrypted backups · Trusted Types in the CSP · cash count reconciliation · merging duplicate parties · corporate tax computation.

---

## 15. Open questions (to confirm with an accountant before the slice that needs them)

| # | Question | Default in this spec | Slice |
|---|---|---|---|
| Q2 | Cash over the 106-II limit: is the whole TVA of the payment lost, or only the share above the limit? | whole (setting `over_limit`) | S10 |
| Q3 | Under `débits`, is TVA on an advance due when received? | yes, both regimes | S10 |
| Q4 | Must sale invoice numbers follow invoice dates (CGI art. 145)? | warning only (F4) | S8 |
| Q6 | Which operations of a small company fall under TVA withholding (RAS TVA, CGI art. 117, since LF 2024)? | none handled in v1 | S10 |
| Q7 | Should 106-I eligibility be judged per transaction (nature of the purchase, use) rather than per account prefix? | prefix list + per-invoice "not deductible" flag | S10 |
| Q8 | Which 106-II exceptions apply (purchases of agricultural products from farmers, others)? | none: limits apply to every supplier | S10 |
| Q9 | Which art. 108 cases allow quarterly returns below 1 M MAD (new, seasonal, occasional taxpayers)? | quarterly allowed below 1 M MAD; first year follows the setting | S10 |
| Q10 | Loi 69-21: does the company fall in scope (sales threshold), and must deadlines run from delivery for some sales? | in scope; 60/120 days from the invoice date | S2 |
| Q5 | Which accounts belong in the 106-I exclusion list? | missions and receptions only | S10 |
