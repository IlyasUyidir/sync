# Sync — Specification

Version 0.5.0 (implementation contract). Source: CDC "COMP_2026" v1.0 (13 Oct 2026, Gouvernance des SI).
Schema: `docs/DATA-MODEL.md` · Decisions: `docs/DECISIONS.md` (D1–D17) · Personal data: `docs/PRIVACY.md`.

---

## 0. Contract

- Everything in this file is v1 and gets built. Nothing outside it is built. New ideas go to `docs/SPEC-v1.1.md`; §14 lists the known ones.
- Each feature has **Rules** and **Done when**. Edge cases are Done-when lines.
- Each Done-when id (`[C8-2]`) is exactly one test whose name starts with that id. CI fails if an id has no test or a test names an unknown id (P4). A rule without an id is covered by a test of its section (G10).
- Id families: `G` global, `C` core (database), `P` platform, `F` feature plugin. CDC rule ids (`RG_ECR_01`…) are kept.
- A line starting *Why:* protects a rule that looks simplifiable. Keep the rule as written.
- Error codes: DATA-MODEL §10. Function names, arguments and callers: DATA-MODEL §4 and §8.
- Deviations from the CDC: §12. Open legal points: §15 (the default applies until answered).

---

## 1. Scope

Web accounting for one small Moroccan company: CGNC double entry, maker-checker, append-only ledger corrected by reversals, invoices, payments and matching, bank reconciliation, TVA returns, CPC and bilan, period and year closing, audit trail, hash chains, stamped exports.

---

## 2. Terms

| Sync | French (CDC) | Meaning |
|---|---|---|
| Entry | Écriture | One accounting event, made of lines |
| Line | Ligne | One account + one amount, debit or credit |
| Draft | Brouillon | Entry being written; editable |
| Ledger | Grand livre | Validated entries; append-only |
| Validate | Valider | Approve a draft into the ledger |
| Maker / checker | Saisie / validation | Writer / approver; never the same user |
| Reversal | Contre-passation | Mirror entry that cancels another |
| Journal | Journal | Book of an entry (ACH, VTE, BQ…) |
| Period | Période | One month (cut at the year's edges) |
| Fiscal year | Exercice | Usually 12 periods |
| Close | Clôture | Lock a period or a year |
| Piece / piece ref | Pièce / n° de pièce | Document behind an entry / its number |
| Party | Tiers | Customer or supplier |
| Invoice / credit note | Facture / avoir | Sale or purchase document / its cancellation |
| Matching | Lettrage | Linking payments to invoices |
| Open item | Pièce non lettrée | Line not fully matched |
| Aged balance | Balance âgée | Open items by days late |
| Statement line | Ligne de relevé | One movement on a bank statement |
| Reconciliation | Rapprochement | Bank statement vs ledger |
| TVA return | Déclaration de TVA | TVA declared and paid for a period |
| Settlement entry | Écriture de liquidation | Moves declared TVA to TVA due |
| Opening entries | À-nouveaux (AN) | First entry of a year |
| Template | Modèle d'écriture | Which accounts move for an event |
| Seal | Scellé | Chain row of one ledger entry |
| Stamp | Cachet d'export | Trace printed on every exported file |

- **CGNC**: Moroccan chart of accounts; first digit = class (1 equity … 7 income, 8 special).
- **ICE**: 15-digit company id. **IF** tax id. **RC** trade register. **TP** taxe professionnelle.
- **HT / TVA / TTC**: before tax / tax / with tax. **CPC**: income statement. **Bilan**: balance sheet.
- **Encaissements** (legal default): TVA on sales due when paid. **Débits** (option): due when invoiced.
- **Collective account**: 3421 customers, 4411 suppliers, 4481 asset suppliers, 4421 customer advances, and their sub-accounts; every line on them names a party.

---

## 3. Roles

One role per user. ✓ allowed, – refused by the database.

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
| Audit trail: read / export | – | – | ✓ all | ✓ `security` + `admin` |
| Integrity check | – | – | ✓ | status only |
| Users, sessions | – | – | – | ✓ |
| Technical logs, job status | – | – | – | ✓ |

- D1: the Finance manager edits accounting rules. D2: the Sysadmin edits no rule and reads no book. D3: only Accountants write drafts; Finance managers only validate or reject.
- Exception: the opening entries draft is written by the non-login `system` user (F8).

---

## 4. Global rules

**G1 Money.** `numeric(14,2)`, MAD. Never floating point. Rates `numeric(5,4)`. Rounding half-up to 2 decimals, once, where this spec says. Every total, balance and tax is computed by the database; the UI only displays.

**G2 Number format (D8).** Display `2 700,00`, negative `−2 700,00`. Input: digits, spaces, one decimal separator (comma or dot), at most 2 decimals. Refused: both a comma and a dot; a separator followed by exactly three digits (`2,700`, `2.700`: thousands or decimals?). Accepted: `2,70`, `2 700`. The UI shows the parsed amount before saving.

**G3 Dates and time (D9).** Display `29/06/2025`; zone Africa/Casablanca. Business "today" = `core.today()`: the demo date if set, else the real date. Timestamps (`validated_at`, audit `at`, sessions, token expiry) always use the real clock. The demo date is set only by the demo loader, only in demo mode, never through the API. When set, every screen shows a "Demo date 29/06/2025" badge.

**G4 Language.** UI in English. CGNC account labels and statement rubrics in official French.

**G5 The database is the wall.** Every rule is enforced in PostgreSQL. UI checks are comfort only. A user calling the API by hand gets the same refusals.
- Every app table has `ENABLE` and `FORCE ROW LEVEL SECURITY`. *Why FORCE:* `SECURITY DEFINER` functions run as the table owner, which bypasses non-forced policies; those functions check the caller themselves with `core.me()`.

**G6 Errors.** Every refusal has a code (`SYNC-ECR-01`) and one plain English sentence saying what to do. The UI shows the sentence as is, the code in small text.

**G7 Nothing official is deleted.** Accounts, parties, users, journals, templates: deactivated or retired. Validated entries: reversed. Drafts: discarded (kept, marked). Documents, matches, statement lines, TVA items, audit rows, export rows: append-only. Only draft lines and invoice items are deleted, and only while their draft is `draft` or `rejected`.

**G8 Retention and personal data (CNDP, loi 09-08).**
- Accounting records kept at least 10 years (RG_AUD_02). No role has a delete path to them; none is added without a new spec.
- Inventory, minimisation (no CIN, birth date or free notes on individuals) and rights (access, rectification, erasure refused while retention runs): `docs/PRIVACY.md`.
- Technical logs are not records: 90 days (P6). Filing the CNDP declaration is the company's duty.

**G9 Look.** IBM Plex Sans and Mono, self-hosted. Ink on paper. Orange only for problems (blockers, overdue, broken). State never by colour alone: always an icon or a word too. Amounts right-aligned, tabular figures. Contrast WCAG AA.

**G10 One id, one test (D15).** Every Done-when id has one test; every rule without an id is covered by a test of its section.

---

## 5. Core (`core` schema)

### C1 — Sign-in and sessions · CDC §2, §3 · D13

Rules
- Passwords: bcrypt (pgcrypto, cost 12). 12 to 72 bytes UTF-8; over 72 refused, never truncated (bcrypt's limit). Must differ from the email.
- Unknown email and wrong password give the same code and message (`SYNC-AUTH-01`).
- Lock: 5 failures for one (email, IP) in 15 minutes, or 20 for one email from anywhere → the email is locked 15 minutes from the last counted failure (`SYNC-AUTH-02`, message gives the end time). Attempts during a lock are refused and not counted. Counters live in `core.login_guard`. *Why not count audit rows:* a primary-key lookup, and no audit-lock contention to decide a lock. The edge also rate-limits logins per IP (P1).
- `login()` never raises on failure: it writes the audit row, sets HTTP 401 and returns normally. *Why:* a raised error rolls back the function's own writes, and the failure would go unrecorded.
- Success: revokes the session matching the browser's current refresh cookie (`superseded`), creates a session row, returns an **access token** (HS256 JWT, 10 minutes, claims `role`, `sub` = user id, `sid` = session id, `exp`; in the body; kept in memory by the UI) and sets a **refresh token** (32 random bytes, cookie `__Host-sync_rt`, HttpOnly, Secure, SameSite=Strict, Path=/; only its SHA-256 is stored).
- The JWT secret is the row of `core.jwt_key`, readable only by `sync_engine`, written by `migrate` from the Docker secret file. *Why not a database setting:* any role can read a setting with `current_setting()` and sign itself a token for any role.
- `refresh()`: reads the cookie and requires header `Sync-Client: web` (forces a CORS preflight for cross-site callers). Succeeds while the session is active, idle under 30 minutes since the last refresh, and under 10 hours since sign-in. Rotates the refresh token. The previous token is accepted for 10 seconds after rotation (grace): new access token, same session, no rotation, no cookie. After the grace: the whole session is revoked (`refresh_reuse`) and 401. The session row is locked `FOR UPDATE`, so concurrent refreshes run one after the other.
- `check_request()` runs before every request: session active, user active, token role = user role, else `SYNC-AUTH-03` (the UI signs out). Without a token only `login`, `refresh`, `logout` are callable.
- Revocation: logout; password change (the user's other sessions); password reset by the Sysadmin, role change, deactivation (all sessions); Sysadmin revokes one session; refresh reuse; a new sign-in in the same browser (`superseded`).
- A new user, or one whose password was reset, must change it: until then the session can call only `change_password` and `logout` (`SYNC-AUTH-05`). `change_password` needs the old password; the new one must differ.
- Audited (category `security`): sign-in success, failure, lock, logout, password change, session revoked, refresh reuse. Routine refreshes are not audited; the session row keeps `last_refresh_at`.
- Known limit: a script injected in the page (XSS) can use the in-memory access token while the page is open. Defences: strict CSP (P1-5), no token in browser storage (F1-2).

Done when
- `[C1-1]` correct login returns an access token whose role equals the user's role and whose expiry is at most 10 minutes, and sets a cookie that is HttpOnly, Secure and SameSite=Strict.
- `[C1-2]` 5 wrong passwords from one IP then the right one → refused; 6 `security` rows exist.
- `[C1-3]` deactivating a user makes their current access token fail on the next request.
- `[C1-4]` no column holds a plain password or a plain refresh token.
- `[C1-5]` without a token, only `login`, `refresh` and `logout` can be called.
- `[C1-6]` an old refresh token works once more within 10 seconds without rotating; after 10 seconds it revokes the session and writes one `refresh_reuse` row.
- `[C1-7]` refresh after 30 idle minutes, or 10 hours after sign-in → refused.
- `[C1-8]` a password over 72 bytes (e.g. 80) → refused with "Use at most 72 bytes".
- `[C1-9]` a session that must change its password can call only `change_password` and `logout`.
- `[C1-10]` after logout, the session's access token fails on the next request.
- `[C1-11]` the signed token matches the RFC 7515 HS256 test vectors and PostgREST accepts it.
- `[C1-12]` no app role can read the JWT secret, from a table or from a database setting.
- `[C1-13]` 5 failures from another IP do not lock the user's own IP; 20 from anywhere do.
- `[C1-14]` signing in again in the same browser revokes the previous session; its access token fails on the next request.
- `[C1-15]` two concurrent `refresh()` calls with the same token → both return an access token for the same session; exactly one rotation happens.
- `[C1-16]` during a lock, the right password → `SYNC-AUTH-02` with the end time, and the failure counters do not change.
- `[C1-17]` an unknown email and a wrong password return the same code and message.
- `[C1-18]` `refresh()` without header `Sync-Client: web` → refused.

### C2 — Users and roles · CDC §2, §7 (Administrateur)

Rules
- No user is ever deleted. The Sysadmin creates users (temporary password), sets one role, deactivates and reactivates, resets passwords, lists and revokes sessions, reads the security log.
- Role change and deactivation need a reason (audited) and revoke all the user's sessions.
- The Sysadmin cannot change their own role or deactivate themselves (`SYNC-USR-01`). At least one active Sysadmin always exists (`SYNC-USR-02`).
- The `system` user cannot sign in, cannot be edited (`SYNC-USR-03`), and only writes opening entries drafts (F8).
- Security log: sign-ins, failures, locks, refresh reuse, session revocations, user changes, and permission denials from the technical logs (P6). Suspicious = 3+ failures in 15 minutes for one email or one IP, any refresh reuse, any permission denial.
- Known limit: two accounts held by one person cannot be detected; they are allowed and audited (C2-7).

Done when
- `[C2-1]` Sysadmin reading `core.entry` → permission denied.
- `[C2-2]` a role change writes one audit row with the role before and after and the reason.
- `[C2-3]` Sysadmin changing their own role → refused.
- `[C2-4]` deactivating the last active Sysadmin → refused.
- `[C2-5]` a role change revokes every session of that user; their current access token fails on the next request.
- `[C2-6]` the `system` user cannot sign in.
- `[C2-7]` the Sysadmin creating a Finance manager account writes one `admin` audit row that the Auditor can read.
- `[C2-8]` a deactivated maker's drafts stay; another accountant can discard them (audited); while the maker is active, another accountant's discard → refused.
- `[C2-9]` a Finance manager's password is reset while their validation runs → the validation commits whole; the manager's next request → `SYNC-AUTH-03`.

### C3 — Chart of accounts (CGNC) · RG_REF_01, RG_REF_02

Rules
- Seeded CGNC chart. Accountants and Finance managers add sub-accounts, edit labels (audited), deactivate accounts.
- Number: digits only, 4 to 8 digits, first digit 1–8, unique (RG_REF_01). The number never changes.
- Parent = the longest existing account number that is a prefix of the new one. A sub-account must have a parent and inherits `needs_party`.
- Postable = active and no sub-account. Only postable accounts take lines.
- Collective accounts and their sub-accounts need a party on every line.
- Reports roll up by prefix.
- No delete (RG_REF_02). Deactivation refused while the account has a non-zero balance in the open year, or is used by an active template, a journal default or an active bank account.

Done when
- `[C3-1]` `9123`, `612`, `61A1` → refused.
- `[C3-2]` duplicate number → refused.
- `[C3-3]` posting to a non-postable or inactive account → refused.
- `[C3-4]` a line on 3421 without a party → refused at submit.
- `[C3-5]` deactivating an account with a balance, or used by an active template → refused.
- `[C3-6]` a sub-account of 4411 needs a party.
- `[C3-7]` adding 61251 under 6125, which has lines → allowed; old lines stay on 6125; the prefix-6125 total is unchanged; a new line on 6125 → refused.
- `[C3-8]` a deactivated account still appears in reports for ranges where it has lines.

### C4 — Parties · CDC §8b, RG_REF_03

Rules
- Fields: kind (customer / supplier / both), name, professional yes/no, ICE, IF, RC, address, city, contact name, email, phone, payment terms in days, sector decree ref, active.
- ICE: 15 digits with a valid mod-97 key; required when professional (RG_REF_03); unique among active parties.
- A party without ICE must be non-professional. Its purchases give no TVA deduction (RG_TVA_02, F4, F6); the UI shows a badge.
- Payment terms (loi 69-21): default 60 days; 0–120 allowed; 121–180 only with the sector decree reference stored on the party.
- No delete. Deactivation refused while the party has a non-zero balance on any collective account. Every edit audited with before and after.
- Individuals: only the fields invoicing needs (G8).

Done when
- `[C4-1]` professional party with a 14-digit ICE → refused.
- `[C4-2]` editing a party writes one audit row holding the old and new values.
- `[C4-3]` payment terms of 181 days → refused; 150 days without a sector decree → refused.
- `[C4-4]` deactivating a party with a balance → refused.
- `[C4-5]` a 15-digit ICE with a wrong key → refused.
- `[C4-6]` an ICE already used by an active party → refused; the message names that party.

### C5 — Company, journals, fiscal years, periods · CDC §8b, RG_REF_04

Rules — company
- One row: name, legal form, address, city, ICE, IF, RC, TP, CNSS, capital, phone, email; mode `live` or `demo`. The Finance manager edits it (audited) except `mode` and `demo_today`. Demo date only in demo mode (G3).

Rules — journals
- Seeded: `ACH` Purchases, `VTE` Sales, `BQ` Bank, `CAI` Cash, `OD` General, `AN` Opening (system only).
- The Finance manager creates journals (code 2–4 capitals, never changes) and edits labels. A bank or cash journal has a default account.
- An entry in a bank or cash journal has at least one line on that journal's account or one of its sub-accounts.

Rules — fiscal years and periods
- The Finance manager opens the **first** fiscal year only (1 to 24 months), with its periods. Every later year is opened by the annual close (F8).
- Years never overlap, follow each other with no gap, one open at a time (RG_REF_04, D7).
- Periods are calendar months cut at the year's edges (a year from 15/03 starts with 15/03–31/03 and ends with 01/03–14/03). No overlap, no gap.

Done when
- `[C5-1]` opening a 12-month year creates 12 open periods.
- `[C5-2]` a second open year (2026 while 2025 is open) → refused.
- `[C5-3]` an overlapping year → refused.
- `[C5-4]` an entry in `BQ` without a line on its account → refused.
- `[C5-5]` setting a demo date while the company is in live mode → refused.
- `[C5-6]` a year starting 15/03 gets a first period 15/03–31/03 and a last one ending 14/03; two overlapping periods → refused.
- `[C5-7]` a first year of 18 months → allowed, with calendar-month periods; 25 months → refused.
- `[C5-8]` `fiscal_year_open` when a fiscal year already exists → refused.

### C6 — Rules as data: TVA codes and rates, templates, engine · RG_FAC_01, CDC §8a · D1

Rules — TVA codes and rates
- Codes are data. Treatment: taxable, exempt with deduction, exempt without deduction, export, suspension, out of scope. Only taxable codes have a rate above 0. Seeded: `T20`, `T10`, `T14`, `T7`, `EXO_D`, `EXO`, `EXPORT`, `SUSP`, `HC`.
- Rates are rows per code with `valid_from`, so a code follows reform steps (14 % → 16 % → 18 % → 20 %). Rate for a date = the code's row with the latest `valid_from` on or before that date. The document date decides, not the typing date.
- A rate row is never edited; a change is a new row whose `valid_from` is after the end of the last closed period. Future dates are fine.

Rules — templates
- Code, label, journal, lines. Each line: side D/C; account fixed, the journal's account, or chosen by the user under an allowed prefix (`6`); amount kind `ht`, `tva`, `ttc` or `amount`; party needed yes/no.
- Publishing creates version n+1 and retires n. Drafts keep the version they used and still validate.
- At publish the template balances by construction (debit kinds match credit kinds under `ttc = ht + tva`; `amount` on both sides); fixed accounts are postable; prefixes exist.
- Seeded templates: DATA-MODEL §3.6.

Rules — engine
- Input: template, date, party, label, piece ref, document, and either `items` (HT, TVA code, chosen accounts) or one `amount`.
- Output:
  - one base line per (account, TVA code) for `ht` lines, summing items, carrying the code;
  - one tax line per code with rate > 0 for `tva` lines: tax = HT sum of the code × rate, rounded half-up once per code, carrying the code;
  - one `ttc` line = all bases + all taxes (never rounded on its own, so the draft balances);
  - `amount` lines take the amount.
- Zero lines are not created (no tax line for a 0 % code; its base line stays, for the return's exempt, export and suspension sections).
- Purchases may set a code's tax to the supplier's printed amount, within ±0,01 × number of items of that code.
- Not deductible (supplier without ICE, RG_TVA_02; or item account under a CGI art. 106-I prefix, stored as data): purchase templates only; the tax goes into the code's base lines, no tax line. Several base lines: split by HT share, half-up; the last cent goes to the largest line (first by line order on a tie).
- The engine never writes to the ledger. A preview writes nothing.

Done when
- `[C6-1]` `PUR_EXP`, HT 2 250,00, T20 → lines 2 250,00 / 450,00 / 2 700,00, balanced.
- `[C6-2]` HT 0,25, T14 → TVA 0,04 (half-up), TTC 0,29.
- `[C6-3]` T20 = 0,22 added from 2025-07-01, then a June-dated draft built on 3 July → uses the June rate.
- `[C6-4]` an account outside the allowed prefix (7111 where `6` is expected) → refused.
- `[C6-5]` every rule change writes one audit row (category `rule`).
- `[C6-6]` two items at T20 and one at T10 → one tax line per code, each carrying its code; one base line per (account, code).
- `[C6-7]` a printed-tax override within tolerance → accepted; beyond it → refused.
- `[C6-8]` a rate whose `valid_from` falls in a closed period → refused.
- `[C6-9]` publishing an unbalanced template → refused.
- `[C6-10]` a not-deductible purchase posts TTC to the expense and has no 34552 line.
- `[C6-11]` a preview writes no row anywhere.
- `[C6-12]` non-deductible tax of 100,01 over two equal base lines → 50,01 and 50,00; the draft balances.
- `[C6-13]` rate history 14 % (2023), 16 % (2024), 18 % (2025), 20 % (2026) → each invoice gets its date's rate.
- `[C6-14]` no rate for the code and date → `SYNC-RULE-01` naming the code and the date.
- `[C6-15]` a template retired while a draft uses its version → the draft keeps that version and validates.

### C7 — Drafts (maker) · CDC §8c, RG_ECR_01, RG_ECR_05

States
```
draft ──submit──▶ submitted ──validate──▶ posted
  ▲  ◀─withdraw──     │
  │                   └──reject (reason)──▶ rejected ──edit+submit──▶ submitted
  └─ discard (from draft or rejected) ──▶ discarded
```

Rules
- Sources: by hand, from a template, from a plugin (invoice, bank line, TVA return), as a reversal (C9).
- Only the maker edits, only in `draft` or `rejected`. Each edit of the draft or its lines adds 1 to its version.
- At most 500 lines.
- An unbalanced draft can be saved (UI shows the difference), not submitted.
- Submit runs every C8 check except "who validates" and every plugin draft check (C16), and lists all problems. Blockers refuse; warnings are returned and kept.
- Piece ref required to submit (RG_ECR_05). One document (PDF/JPG/PNG, ≤ 5 MB) can be attached.
- Same party + same piece ref already posted or pending → warning "possible duplicate".
- Drafts never count in official reports (RG_ETAT_01).

Done when
- `[C7-1]` editing a line bumps the draft version by 1.
- `[C7-2]` a submitted draft cannot be edited by anyone.
- `[C7-3]` submitting an unbalanced draft → `SYNC-ECR-01`.
- `[C7-4]` another accountant's update of the draft touches 0 rows.
- `[C7-5]` submit lists every blocker from every plugin check, not just the first.
- `[C7-6]` a duplicate piece ref gives a warning, not a refusal.
- `[C7-7]` a draft with 501 lines → refused.
- `[C7-8]` a draft dated in a closed month saves; its submit → `SYNC-ECR-06` naming the first open period.
- `[C7-9]` a draft dated after today → submit refused with `SYNC-ECR-08`.

### C8 — Validation and posting (checker) · RG_ECR_01–04, CDC §8c

Rules
- The Finance manager validates, or rejects with a reason of at least 10 characters. Validation copies the draft into the ledger in one transaction.
- The request carries the draft version the manager saw. Checks in this order; the first failure is the refusal. *Why first-only:* validation is a gate that records one refusal code (C11); submit is the maker's to-do list and lists all.
  1. caller is a Finance manager;
  2. draft is `submitted`;
  3. version matches (`SYNC-ECR-09`);
  4. caller is not the maker, compared by user id (`SYNC-PERM-02`);
  5. at least 2 lines; total debit = total credit (RG_ECR_01);
  6. every account postable and active; party on collective accounts; bank/cash journals touch their account (C5);
  7. piece ref present;
  8. date ≤ today, inside an open period of the open fiscal year (RG_ECR_04);
  9. reversal: target not already reversed, not a reversal, not an opening entry;
  10. plugin draft checks (blockers only), then plugin walls at insert (C16).
- Then: next number for (journal, fiscal year); insert entry and lines; run the deferred checks (balance, plugin reactions, seal — C12, C16) before returning; mark the draft `posted`; one audit row.
- Numbering (RG_ECR_03, D5): per journal and fiscal year, from 1, no gaps, given at validation (numbers follow ledger order). Shown `ACH-0004`. *Why a counter row, not a sequence:* a sequence keeps a number taken by a rolled-back transaction, leaving a gap; a counter row rolls back with the transaction.
- "Validate all" in the UI calls the same function per draft; own, stale and blocked drafts are skipped and reported (F3-3).

Done when
- `[C8-1]` valid draft → entry with number = previous + 1; lines equal the draft's.
- `[C8-2]` stale version (maker withdrew, edited, resubmitted) → `SYNC-ECR-09`.
- `[C8-3]` maker validating own draft → refused.
- `[C8-4]` UPDATE, DELETE, TRUNCATE on ledger tables → refused for every app role and for the engine role.
- `[C8-5]` a forced failure after numbering leaves the counter unchanged.
- `[C8-6]` a direct INSERT into ledger tables by any app or plugin role → permission denied.
- `[C8-7]` a refused validation leaves exactly one `refusal` audit row and no other change.
- `[C8-8]` two concurrent validations of one draft → one entry; the other gets `SYNC-ECR-10`.
- `[C8-9]` the month closes between submit and validate → validation refused with `SYNC-ECR-06`.
- `[C8-10]` a maker later promoted to Finance manager still cannot validate their own draft.
- `[C8-11]` an opening entries draft made by `system` validates with maker = `system`, checker = the Finance manager.

### C9 — Reversal · RG_ECR_02, CDC §8c · D4

Rules
- An accountant requests the reversal of a validated entry; Sync creates a reversal draft that goes through maker-checker.
- Same journal, same lines with debit and credit swapped, same TVA codes. Label "Reversal of ACH-0004". Linked to the original.
- Dated today, which is always in an open period (C10): late corrections land in the current month.
- Plugin draft checks run at request (mode `reverse`): if one blocks, no draft is created.
- The original never changes. "Reversed by" is computed from the link.
- Refused: target already reversed or with a pending reversal (`SYNC-ECR-11`); target is a reversal or an opening entry (`SYNC-ECR-12`); a line of the target is matched, invoice or bank (`SYNC-INV-10`, names the match); target is a sale invoice or credit note entry (F4).

Done when
- `[C9-1]` a reversal draft has swapped lines and the same totals.
- `[C9-2]` reversing an entry that has a posted or pending reversal → refused.
- `[C9-3]` after posting, the trial balance equals the one before the original was posted.
- `[C9-4]` reversing an entry with an active match → refused, naming the match.
- `[C9-5]` reversing a reversal → refused.
- `[C9-6]` reversing an opening entry → refused.
- `[C9-7]` reversing an entry from a closed month → a draft dated today, which validates.
- `[C9-8]` reversing an entry with TVA lines in a locked TVA period → validates (dated today); its lines are items of the current return.

### C10 — Period lock and reopen · RG_ECR_04, RG_ETAT_04 · D6

Rules
- The Finance manager closes a month. Refused if: the month has not ended (`ends_on < core.today()` required; *why:* today then always falls in an open period, so a reversal dated today can always post); any draft (draft, submitted, rejected) is dated in it; an earlier month of the year is open; any plugin close check reports a blocker.
- A closed month takes no new entry, whatever the caller.
- Reopen (RG_ETAT_04): Finance manager, reason required, only the most recently closed month, never inside a closed year. Audited. A reopened month keeps its TVA lock: TVA corrections go into a later return as `late` items.
- Close and validation on the same month take row locks; whichever starts first wins.

Done when
- `[C10-1]` an entry dated in a closed month → refused, even from the engine.
- `[C10-2]` close with a pending draft → refused; the message lists the drafts.
- `[C10-3]` reopen without a reason → refused; reopening March while April is closed → refused.
- `[C10-4]` close blocked by a plugin check → refused; the message lists the plugin's blockers.
- `[C10-5]` closing the current month before its last day → refused.
- `[C10-6]` a validation waiting on a month that a concurrent close then closes → `SYNC-ECR-06`; a close waiting on a validation then succeeds with the entry posted.

### C11 — Audit trail · RG_AUD_01, RG_AUD_03, CDC §8f

Rules
- One row per sensitive action: time, user, role, session, IP, action, object, before, after, reason.
- Recorded: sign-in events (C1); user and session changes; account, party, journal, company, rate, template, TVA setting, bank rule, checklist changes; draft create, edit, submit, withdraw, reject, discard; validate; reversal request; fiscal year open and close; period close and reopen; plugin actions (matching, statement import and void, TVA preparation, inbox dismiss); exports; refusals.
- Append-only with the ledger's walls; chained (C12).
- Read: the Auditor reads all (filters user, date, category, action, object); the Sysadmin reads only `security` and `admin`; nobody else.
- Password and token hashes never appear in before/after.
- IP = the address Caddy writes into `X-Forwarded-For`, replacing any client value (P1).
- Refusals: a role allowed to call a sensitive function but refused by a business rule → one `refusal` row (function, object, error code); the function undoes its own work, returns the error with its HTTP status, and returns normally so the row commits (DATA-MODEL §4.1). Calls by roles without the grant are stopped by PostgreSQL and appear in technical logs (P6) and the security log (C2).
- Field errors while editing a draft are not refusals and are not recorded.
- Flooding with refused calls is capped by the edge rate limits (P1-6); every row stays as evidence.

Done when
- `[C11-1]` each action in the list produces exactly one row with the right before/after (validation included: no second row from the draft's status change).
- `[C11-2]` UPDATE or DELETE on the audit table → refused.
- `[C11-3]` the Auditor sees all rows; the Accountant sees none; the Sysadmin sees only `security` and `admin`.
- `[C11-4]` a refused sensitive call → one `refusal` row, no other change.
- `[C11-5]` an `X-Forwarded-For` sent by the client is not the recorded IP.

### C12 — Integrity check (hash chains) · §12 A4 · D12

Rules
- Two chains: one seal row per ledger entry; one link per audit row. Link = SHA-256(previous hash + the row's canonical content). *Why:* grants stop the app, not a database superuser; the chain makes a superuser's edit visible.
- The seal is written by a deferred check after all the entry's lines exist and after the balance check. It covers the entry, every line by line number, the document's SHA-256 and the meta.
- The first link hashes `coalesce(prev_hash, '')`. *Why:* `NULL || x` is `NULL` in SQL, so every hash would be `NULL`.
- One canonical function builds the content for both writer and checker. Timestamps in UTC microseconds, amounts with exactly 2 decimals, JSON in PostgreSQL's normal form; independent of session settings.
- Writes to each chain are serialised by a transaction lock. Lock order: seal, then audit. *Why:* validation seals then audits; one fixed order means no deadlock.
- Gaps are found by broken `prev_hash` links, never by id order (a rolled-back validation skips an id).
- Chain head = last seal id + its hash. Printed on every export stamp (C15) and in every backup manifest (P5). *Why:* a deleted tail or a rewritten chain is only caught by comparing with a head kept outside the database.
- The Auditor runs the check on demand; the nightly job runs it and checks that its previously stored heads are still in the chain with the same hash. The Sysadmin sees only ok/broken and the time.

Done when
- `[C12-1]` fresh database → check passes.
- `[C12-2]` a superuser changes one amount → the check names that entry.
- `[C12-3]` a superuser changes one audit row → the check names that row.
- `[C12-4]` for 1 000 random entries, the stored seal equals the checker's recomputation.
- `[C12-5]` a seal deleted in the middle → reported as a gap; a skipped id from a rolled-back validation → not a gap.
- `[C12-6]` a chain rewritten from an earlier head → the nightly check fails against the stored head.
- `[C12-7]` the first seal and the first audit row have a non-null hash.
- `[C12-8]` a superuser deletes the last entry and its seal → the in-database check passes; the comparison with a previously stored head fails.

### C13 — Read models · RG_ETAT_01, CDC §3 performance

Rules
- Ledger lines view: validated lines with entry ref, date, journal, party, TVA code, reversed flag, reversal flag, seal id.
- Balances by account and by (account, party) for a date range; opening balance from the start of the fiscal year.
- Trial balance for a date range: per account opening, debit, credit, closing; totals.
- Every report function takes an optional `upto_seal`: only entries whose seal id ≤ it count. *Why seal id, not entry id:* seals are written one at a time under the seal lock, so seal order = commit order; an entry can get id 41 and commit after 42.
- Official figures use validated entries only. "Preview with drafts" exists, always labelled, never exported.
- Performance: trial balance for a year of 50 000 lines under 1 second on the M1 (CDC: under 5 s).

Done when
- `[C13-1]` on demo data, total debit = total credit.
- `[C13-2]` the performance target is met.
- `[C13-3]` a report with `upto_seal = N` ignores entries sealed above N, including an entry with a lower id that committed after the pin.

### C14 — Rebuild and demo data · CDC §5

Rules
- `make reset`: remove volumes, start services, apply migrations (P3), load the scenario, run the database tests. Under 90 seconds.
- Demo data goes through the functions users call, as the demo users' sessions (DATA-MODEL §11): drafts by the demo accountant, validated by the demo finance manager; invoices, payments, statements, TVA returns and closes included. No raw insert into ledger, plugin or audit tables.
- Scenarios: `june` (default) and `yearend` (demo step 9). Demo date set by the loader only, company in demo mode (C5).

Done when
- `[C14-1]` reset from an empty machine ends with all tests green.
- `[C14-2]` in the demo data, no entry has maker = checker and every entry has a seal.
- `[C14-3]` every audit row caused by the loader has a session id.

### C15 — Export log and stamp · CDC §8a, §8e, §8f · D11

Rules
- Before any file leaves, the browser calls `export_log(kind, params)`: checks the role against the export matrix (F11), checks the parameters (period inside a known year, layout exists, no drafts), writes one `export` audit row, returns the stamp.
- Stamp: export id, generated at (real time), user name and role, kind, period, `upto_seal` (last seal id now) and its hash, chain head (C12).
- The file is built only from data read with that `upto_seal`. *Why:* entries validated while a long export builds would otherwise mix two states.
- The audit row stays even if no file is saved (the attempt is data leaving).
- A stamp is a trace, not a signature: anyone regenerates the file from the stamp and compares (an edited file then differs).

Done when
- `[C15-1]` each export kind is refused for every role outside its matrix row.
- `[C15-2]` the stamp's chain head equals the integrity check's head at that moment.
- `[C15-3]` one export call writes exactly one audit row with its parameters, whether or not a file is built.

### C16 — Plugin contract (studs) · enforced by grants

Rules
- Each plugin owns one schema through its own database role and reaches core only through the studs:
  1. **Read** core through granted views and functions.
  2. **Create drafts** with the engine (C6) or explicit lines, always as the calling user (maker-checker holds).
  3. **Attach data** to a draft under its own `meta` key only (invoice plugin writes `meta.inv`). Meta is copied to the entry at validation.
  4. **React** to a validation: deferred AFTER INSERT constraint trigger on `core.entry`, reading `NEW.meta`, at the position declared in the registry; runs after all lines exist, so it can use line ids.
  5. **Refuse** a posting: BEFORE INSERT trigger on `core.entry_line` or `core.entry` raising a `SYNC-…` error.
  6. **Check a draft**: a registered function returning blockers and warnings; runs at submit, validation and reversal request.
  7. **Block a close**: a registered function returning blockers for a month.
- Never: add columns to core tables; write core rows directly; store a total computable from `core.entry_line`; write another plugin's schema. Read another plugin's views only where DATA-MODEL §7 lists the dependency.
- A plugin's records (matches, statement lines, TVA items, checklist ticks…) are append-only like core records.
- Reaction order is set by number (`m_10_inv`, `m_20_bank`, `m_30_tva`). *Why:* deferred triggers fire in name order; TVA reads the matches the invoice reaction creates.

Done when
- `[C16-1]` no plugin role has INSERT, UPDATE, DELETE or TRUNCATE on any core table (catalog test).
- `[C16-2]` a plugin writing `meta` under another plugin's key → refused.
- `[C16-3]` core migrations alone build a working database: all C tests pass with no plugin installed.
- `[C16-4]` no function in an app schema is executable by `PUBLIC`; each function's grants equal its Caller column.
- `[C16-5]` plugin reactions run in their declared order (invoice, bank, then TVA), whatever their names.

---

## 6. Platform

### P1 — Edge: Caddy · D16

Rules
- Only Caddy publishes ports: 443, and 80 redirecting to 443. Postgres, PostgREST and jobs are on an internal network with no host port.
- TLS: Caddy's internal CA on the laptop; a real certificate on a domain. HSTS one year.
- Routes: `/api/*` → PostgREST (prefix stripped); everything else → built UI (hashed assets cached one year, `index.html` never cached).
- `X-Forwarded-For` set by Caddy, replacing any client value.
- Headers on every response:
  - `Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; font-src 'self'; connect-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'`. If the PDF engine needs WebAssembly, add `'wasm-unsafe-eval'` to `script-src` and nothing else. Never `'unsafe-inline'` or `'unsafe-eval'`.
  - `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Permissions-Policy: camera=(), microphone=(), geolocation=()`, `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Resource-Policy: same-origin`.
- Limits: body 256 KB on `/api` (fits a 500-line draft or a 1 000-line statement import); 6 MB on `/api/rpc/document_upload` only. Per IP: 10 logins/min, 30 refreshes/min, 600 API calls/min; over → 429. Caddy built with its rate-limit module (pinned in STACK.md).

Done when
- `[P1-1]` the headers above are present on `/` and on `/api` responses.
- `[P1-2]` the 11th login in one minute from one IP → 429.
- `[P1-3]` Postgres and PostgREST ports are not reachable from the host.
- `[P1-4]` a body over the limit → 413.
- `[P1-5]` the CSP contains neither `'unsafe-inline'` nor `'unsafe-eval'`.
- `[P1-6]` the 601st API call in one minute from one IP → 429.

### P2 — Services, configuration, secrets

Rules
- Compose services: `db` (PostgreSQL 16), `api` (PostgREST), `web` (Caddy + built UI), `jobs` (scheduler, P5–P6), one-shot `migrate`. Every image pinned by digest. Healthchecks; `api` waits for `db`, `web` for `api`.
- Secrets (JWT secret ≥ 32 random bytes, database passwords) are Docker secret files; never in images or git. `.env.example` lists names only.
- PostgREST: exposed schemas per DATA-MODEL §12; anonymous role `anon`; pre-request `core.check_request`; max 5 000 rows per response (exports page through); OpenAPI follows privileges; plan output disabled.
- Statement timeouts: app roles 15 s, jobs 60 s.
- Postgres: SCRAM passwords, JSON logs (P6), tuned for 8 GB.

Done when
- `[P2-1]` the resolved Compose configuration contains no secret value.
- `[P2-2]` every app role has a statement timeout.
- `[P2-3]` every image reference is pinned by digest.

### P3 — Migrations · D14

Rules
- dbmate, `db/migrations/<timestamp>_<name>.sql`, forward only, one transaction each. A fix is a new migration; down sections stay empty.
- Reference data (CGNC accounts, journals, TVA codes and rates, templates, statement layouts, command words, TVA settings, checklist items) are migrations. Demo data never is.
- The first migration (superuser) creates roles and extensions. Everything else is owned by `sync_owner` or a plugin owner role.
- After migrating, `db/schema.sql` is dumped and committed; CI checks it matches.
- Lint refuses migrations that DROP, UPDATE, DELETE or TRUNCATE ledger, audit or other append-only tables.

Done when
- `[P3-1]` on a fresh database, migrate then status → nothing pending.
- `[P3-2]` the committed `schema.sql` equals the dump of a fresh migrate.
- `[P3-3]` a migration with a DELETE on `core.entry_line` fails the lint.

### P4 — Tests and CI · D15

Rules
- Database: pgTAP, one file per feature, test names start with their id.
- UI logic: Vitest (G2 parsing, formatting, refresh coordinator, CSV mapping, export builders, command parser).
- End to end: Playwright, one spec per demo step (§8) plus a role-matrix smoke test, against the full stack with demo data.
- Traceability script: every id in this file ↔ every test name.
- GitHub Actions on every pull request: lint and type check, schema check (P3), database tests, UI tests, end-to-end tests, image build, dependency audit (high and above fails), secret scan. Branch protection on `main` requires all.

Done when
- `[P4-1]` the traceability script fails when an id has no test, and when a test names an unknown id.
- `[P4-2]` the 9 demo steps pass end to end.

### P5 — Backups and restore test · D17

Rules
- Daily 01:30: custom-format dump by the backup role, without the data of `core.jwt_key` (restored from the secret file by `migrate`), plus a manifest: time, size, SHA-256, both chain heads, entry count, trial-balance digest.
- The backup role has `pg_read_all_data`, `BYPASSRLS`, no write grant. *Why BYPASSRLS:* RLS is forced on every table and `pg_read_all_data` does not bypass it; `pg_dump` fails on any table whose policies would hide rows.
- Retention: 14 daily, 8 weekly, 24 monthly. After each annual close, a year-end backup kept at least 10 years (G8).
- Weekly restore test: restore the latest dump into a scratch database, run the integrity check there, compare heads, counts and digest with the manifest; result recorded as a job run.
- `make backup`; `make restore FILE=…` refuses a non-empty database without `FORCE=1`.
- Own volume, files mode 0600. Off-site copies and encryption: operator's duty in v1 (§14).

Done when
- `[P5-1]` backup then restore gives the same trial balance and chain heads.
- `[P5-2]` the restore test marks a corrupted or truncated dump as failed; the Sysadmin home shows it.
- `[P5-3]` retention pruning never removes a year-end backup.
- `[P5-4]` the backup succeeds with row security forced on every table, and the dump holds no JWT secret.
- `[P5-5]` restoring an older dump gives back exactly the chain heads of its manifest.

### P6 — Jobs and technical logs · CDC §8f

Rules
- The `jobs` service runs: backup and restore test (P5), nightly integrity check (C12), log ingest every minute, purge. Each run writes one job row: job, start, end, status, short detail (sizes, counts, heads — never book data).
- Ingested into `ops.tech_log`: Caddy access and error log (JSON), Postgres log (JSON, user id from the connection's application name set by `check_request`), the jobs' own output.
- Redaction at ingest: path without query string; no header except user agent; for Postgres only time, severity, SQL state, message, role, user id; never statement text or parameters.
- PostgREST's process log stays on its standard output (`docker compose logs api`); its request outcomes come through Caddy, its SQL errors through Postgres.
- Purge: technical logs and ended sessions older than 90 days, stale `login_guard` rows. Audit rows are never purged.
- The Sysadmin reads logs and job runs; nobody writes them through the API.

Done when
- `[P6-1]` a request to `/api/…?email=eq.x` appears in the technical log without its query string.
- `[P6-2]` a permission-denied call appears with the caller's user id.
- `[P6-3]` every job run writes one row with its status.
- `[P6-4]` the purge removes technical logs older than 90 days and touches no audit row.

---

## 7. Features (one plugin each; data in DATA-MODEL §8)

### F1 — Shell, settings, users, security log, audit viewer, integrity, technical logs · CDC §8f, §9

Rules — shell
- Pages: sign-in; must-change-password; signed-out page stating why (idle, revoked, role changed, signed in as someone else).
- Access token in memory only. On page load the UI calls refresh to get one. Refresh about 1 minute before expiry, only if the user acted in the last 30 minutes. One tab refreshes at a time (Web Locks); the new token goes to the other tabs (BroadcastChannel).
- Rail by role (menus hide what a role cannot use; the database still refuses, G5):

| Role | Rail |
|---|---|
| Accountant | Home, Inbox, Journal, Invoices, Bank, TVA, Reports, Close, Settings (parties, accounts) |
| Finance manager | Home, Inbox, Journal (To validate), Invoices, Bank, TVA, Reports, Close, Settings |
| Auditor | Home, Journal, Invoices, Bank, TVA, Reports, Close, Audit, Integrity |
| Sysadmin | Home, Users, Security, Technical logs |

- Demo date badge (G3). Command bar (F10) on every page.
- Amount inputs per G2 with live preview; date inputs `dd/mm/yyyy`.
- Errors: the database sentence as is, code in small text. 401 → sign-in; 403 → the sentence, no retry.

Rules — settings
- Accountant: parties (C4), sub-accounts (C3).
- Finance manager: same, plus company (C5), journals, bank accounts (F5), TVA rates and settings (C6, F6), templates, bank rules (F5), checklist items (F8).
- Each setting shows who changed what and when.

Rules — admin and audit screens
- Users (Sysadmin): list with role, active, last sign-in, open sessions; create, change role (reason), deactivate / reactivate (reason), reset password, list and revoke sessions.
- Security log (Sysadmin): filters user, email, IP, date, event; suspicious rows flagged (C2); export (F11).
- Audit viewer (Auditor; Sysadmin limited to `security` and `admin`): filters user, date range, category, action, object type and id; detail shows before/after field by field with a link to the object; export of the filtered extract (F11).
- Integrity (Auditor): "Check integrity" runs C12; shows both chains ok or the first broken row with a link; shows the current chain head to copy.
- Technical logs (Sysadmin): filters source, level, time range, text; read-only. Jobs panel: last backup, restore test, integrity check, each with time and status.

Done when
- `[F1-1]` each role sees exactly its rail items; direct navigation to another role's page shows "not allowed".
- `[F1-2]` after a reload the user is still signed in, and localStorage and sessionStorage hold no token.
- `[F1-3]` 30 minutes without activity → signed out with the reason shown.
- `[F1-4]` Sysadmin pages never call a books endpoint (network assertion).
- `[F1-5]` the audit viewer shows the field-by-field difference for a party edit.
- `[F1-6]` the API offers no write path into technical logs or job runs.
- `[F1-7]` with cookies blocked, sign-in works until a reload; after the reload the sign-in page says why.
- `[F1-8]` signing in as another user in tab B → tab A shows "Signed in as someone else in this browser".

### F2 — Inbox · CDC §8c · §12 A2

Rules
- Upload PDF, JPG or PNG, at most 5 MB (the UI also refuses larger files before upload, for comfort). Type from the first bytes, never from the name or the client. Same file twice (same SHA-256) → the existing document, with when and by whom it came in.
- Item states: `new` → `drafted` (a live draft uses it) → `posted` (that draft is posted); `dismissed` (reason ≥ 3 characters) can be restored. Only dismiss and restore are stored; the rest is computed. A dismissed item stays dismissed whatever happens to its drafts.
- From an item the accountant: picks or creates the party (search name or ICE); gets a suggestion (the template used most in the party's last 3 posted entries, with the account last used: "Same template as your last 3 from this supplier"); fills amounts; sees the line preview (C6); creates a **supplier invoice** (F4, any purchase on credit) or a **plain draft** (cash purchase, fee note…). The document is attached; the item is linked through `meta.inbox`.
- One document may back several drafts (invoice, then its payment); the item lists them all.
- Viewer: images from a blob; PDFs drawn to a canvas with pdf.js. Files are never served inline as pages: downloads are `attachment` with `nosniff`.
- No OCR.

Done when
- `[F2-1]` a file whose first bytes are not PDF, JPEG or PNG → refused.
- `[F2-2]` uploading the same file twice → one document, one item.
- `[F2-3]` the suggestion is the most frequent template of the party's last 3 posted entries.
- `[F2-4]` the preview writes no row.
- `[F2-5]` the item state follows its draft: `drafted`, then `posted`.
- `[F2-6]` a PNG named `.pdf` → stored as `image/png`, name kept.
- `[F2-7]` a file of 5 242 881 bytes → `SYNC-DOC-02` from the database.
- `[F2-8]` an encrypted or broken PDF → stored and attachable; the viewer shows "Can't preview this file".
- `[F2-9]` one document attached to an invoice draft and a payment draft → the item lists both.
- `[F2-10]` a dismissed item whose draft is later discarded → still `dismissed`.

### F3 — Journal · CDC §8c

Rules
- Tabs: Entries (validated), Drafts (mine / all), To validate (Finance manager). Filters: journal, period or date range, account (number or prefix), party, status, amount range, text (label, piece ref, entry ref). Pages of 50, keyset pagination, indexed.
- Entry panel: lines with TVA codes, maker and checker with times, piece viewer, seal status, reversal links, plugin links (invoice, bank match, TVA return), audit history (Auditor).
- T-account panel: one account over a period; opening, debits, credits, closing.
- Draft editor (maker, own drafts): header, line grid, balance bar ("Difference 120,00", orange), live problems list, "From template", attach document, submit / withdraw / discard. Drafts show "Number given at validation".
- Validation panel (Finance manager): opens the draft at its current version; Validate, or Reject with a reason ≥ 10 characters. "Validate selected" calls the function once per draft and reports skipped drafts with why (own, changed, blocked). A refusal reloads the draft.
- Reverse (Accountant): shows the mirror lines before confirming; plugin refusals shown as returned.
- The Auditor reads everything and writes nothing.

Done when
- `[F3-1]` filter by account prefix `61` returns only lines on accounts starting with 61.
- `[F3-2]` the T-account closing balance equals the trial balance for that account and range.
- `[F3-3]` "Validate selected" reports own and changed drafts as skipped, with the reason.
- `[F3-4]` reject without a reason → refused.
- `[F3-5]` an Auditor's session has no write action available, and the API refuses each one.
- `[F3-6]` validating a draft the maker has withdrawn → `SYNC-ECR-10`, and the panel reloads it.
- `[F3-7]` first page of a filter over 50 000 lines in under 1 second.

### F4 — Invoices, payments, matching · CDC §8d, RG_FAC_01–04, RG_TVA_02

Rules — invoices
- Kinds: `sale`, `sale_credit` (credit note we issue), `purchase`, `purchase_credit`.
- Header: party; invoice date (document's date); due date (invoice date + party terms; editable 0–120 days, up to 180 with the party's sector decree); posting date (entry date; default = invoice date, or if that is in a closed month or locked TVA period, the first day that is both in an open month and after the last TVA lock); supplier's number (purchase kinds: required, unique per supplier among non-cancelled invoices); notes.
- Items: description, quantity (> 0, 3 decimals), unit price (≥ 0), discount % (0–100), TVA code, account (sales under `71`, purchases under `6`). Item HT = quantity × unit price × (1 − discount), rounded half-up per item. Invoice total must be above 0.
- Asset purchases: a `PUR_ASSET` draft (on 4481 with the party) from the Inbox, matched like any party line. A document mixing supplies and an asset gives a purchase invoice plus a `PUR_ASSET` draft; the duplicate-piece warning is expected.
- Writing or changing an invoice regenerates its draft with the engine (C6): journal `VTE` or `ACH`, base line per (account, code), tax line per code, one TTC line on 3421 or 4411 with the party; `meta.inv`. Lines edited by hand are refused at submit (`SYNC-INV-05`).
- Purchases: tax per code may be the printed amount (C6 tolerance). Supplier without ICE → not deductible: TTC on the expense, no 34552 line, badge.
- The invoice freezes when its draft is submitted; editable again only after reject or withdraw.
- A sale validates only if the company has ICE, IF, RC and address, and a professional customer has an ICE (CGI art. 145). An individual customer needs no ICE; none is printed.
- Numbering (RG_FAC_02): `FAC-2025-0006`, credit notes `AV-2025-0001`, gapless per fiscal year, given at validation. A sale dated before the last numbered one of its series → warning at submit, not refusal (Q4: a sale dated in a closed month must still post).
- At numbering, seller and customer details are snapshotted; reprints use the snapshot.
- A credit note references one posted invoice of the same party; items copied, may be reduced; total credited never exceeds the invoice TTC.
- A sale invoice entry is never reversed: cancelled by a credit note (`SYNC-INV-04`). A purchase invoice entry can be reversed; the invoice becomes `cancelled`.

Rules — payments and matching
- "Record payment" from one or more invoices of one party: `CUST_PAY` / `SUPP_PAY` (bank) or `CUST_PAY_CASH` / `SUPP_PAY_CASH`; amount defaults to the open amount; planned allocation in `meta.inv`; matches created when the payment entry is validated.
- Payment evidence (CGI art. 106-II): method (transfer, cheque, card, bill, compensation, cash) and proof: cheque number, transfer reference, bill number, or for compensation the signed agreement attached. Cash only on a cash journal; bank journals need a non-cash method. TVA reads the method from this record, never from the journal. A payment posted by hand gets its record through `payment_evidence_add` (audited; refused if one exists).
- Manual matching: debit and credit lines of the same party on the same collective account, with an amount. Partial allowed; never beyond a line's remaining amount.
- Unmatching adds a row pointing at the match, with a reason. Nothing is edited.
- Matching writes no ledger line and never changes a balance.
- Not matchable: lines of opening entries, of reversed entries, of reversals.
- Advance (acompte): "Record advance" posts `CUST_ADVANCE` (bank → 4421, full amount, with its TVA code). When the invoice exists, "Apply advance" posts `ADVANCE_APPLY` (4421 → 3421, same party); that line is matched to the invoice like a payment.
- Cash to one supplier above 5 000 MAD TTC a day or 50 000 MAD a month → warning on the payment draft: TVA above the limit will not be deductible (applied in F6).
- An overpayment stays unapplied on the party, shown in the aged balance, matchable later.

Rules — statuses (computed, never stored; RG_FAC_04)
- From the draft: `draft`, `submitted`, `rejected`, `discarded`. After posting: `open`, `partly paid`, `paid`, `overdue` (open and due date before `core.today()`, with days late), `credited`, `cancelled`.

Rules — aged balance and history
- Aged balance as of a date, customers (3421) or suppliers (4411, 4481), per party: not due, 1–30, 31–60, 61–90, 91–120, over 120 days past due, plus unapplied payments or credits. Each party's total = its balance on the collective account at that date.
- Open items live across fiscal years (a 2026 payment matches a 2025 invoice line). Opening entry lines never take part.
- Party history: invoices, payments, open amount, average days to pay over 12 months, templates used.

Done when
- `[F4-1]` a sale with T20 and T10 items → one base line per (account, code), one 4455 line per code, one 3421 TTC line with the party.
- `[F4-2]` invoice numbers are given at validation; a rejected invoice validated later leaves no gap.
- `[F4-3]` an invoice cannot change once its draft is submitted.
- `[F4-4]` a payment with a planned allocation creates the matches at validation; the invoice becomes `paid`.
- `[F4-5]` a partial payment → `partly paid` with the right open amount.
- `[F4-6]` an overpayment shows as unapplied in the aged balance.
- `[F4-7]` aged balance per party = party balance on 3421 (and 4411) at the same date.
- `[F4-8]` reversing a sale invoice's entry → refused, naming the credit note path.
- `[F4-9]` a credit note above the remaining amount → refused, with the remaining amount.
- `[F4-10]` a supplier without ICE → no 34552 line; TTC on the expense.
- `[F4-11]` a duplicate supplier number for one supplier → refused.
- `[F4-12]` `overdue` follows the due date and `core.today()`.
- `[F4-13]` validating a sale while the company ICE is missing → refused.
- `[F4-14]` unmatching adds a row and leaves the match row unchanged.
- `[F4-15]` submitting a sale dated 10/06 after FAC-0006 dated 12/06 → warning, not refusal.
- `[F4-16]` changing a customer's address after numbering leaves the invoice PDF unchanged.
- `[F4-17]` an advance applied to an invoice: 3421 shows the invoice settled by the advance plus the balance payment; 4421 is back to 0.
- `[F4-18]` a cheque payment without its number → refused at submit; a compensation without the signed agreement → refused.
- `[F4-19]` an invoice draft whose lines were edited by hand → submit refused with `SYNC-INV-05`.
- `[F4-20]` one transfer paying two invoices, the second partly → one payment entry, two matches; statuses `paid` and `partly paid`.
- `[F4-21]` an invoice dated in a closed month or a locked TVA period → posting date = first day in an open month after the last TVA lock; invoice date unchanged.
- `[F4-22]` a sale to an individual validates without ICE; its PDF prints no customer ICE.
- `[F4-23]` a supplier number reused after the earlier invoice was cancelled → allowed.
- `[F4-24]` matching lines of two different parties → `SYNC-INV-08`.
- `[F4-25]` an invoice with total 0 → `SYNC-INV-11`.
- `[F4-26]` one document giving a purchase invoice and a `PUR_ASSET` draft → both submit; the duplicate-piece warning is shown.
- `[F4-27]` quantity 0,333 at 3,00 → item HT 1,00.

### F5 — Bank · §12 A1

Rules — accounts and import
- Bank account (Finance manager): account 5141 or a postable sub-account of it, its journal, bank name, RIB (24 digits, mod-97 key).
- CSV import with a saved profile per bank: delimiter, encoding, date format, decimal separator, header rows, columns (date, label, reference, and either one signed amount or both debit and credit). Parsed in the browser (G2 rules for amounts, preview before import); every row checked again in the database.
- At most 1 000 lines per import; the UI splits a longer file into consecutive statements by date.
- The accountant types opening and closing balances from the bank's document. Refused if opening + lines ≠ closing, if dates overlap another statement of the account, or if opening ≠ previous statement's closing.
- Statement lines never change. A wrong import is voided whole (reason); voided lines kept and ignored. Void refused while any line is matched.

Rules — matching
- A match group joins statement lines and ledger lines on that bank account with equal sums (money in = debit on the account): one-to-one, one-to-many, many-to-one.
- A line is in at most one active group. Unmatching adds a row (reason).
- Suggestions: same amount within ±5 days first, then bank rules.
- An unmatched statement line can become a draft: bank rules (Finance manager: label pattern → template and account) prefill template, date, amount; `meta.bank` carries the line; the match is created at validation.
- An entry and its reversal can form a zero group, so neither stays unmatched.

Rules — reconciliation and close
- Reconciliation as of a date: statement balance, ledger balance, unmatched ledger lines, unmatched statement lines; ledger balance + unmatched statement lines − unmatched ledger lines = statement balance, shown and required.
- Close check `bank_matched`: each active bank account has a statement reaching the month end and no unmatched statement line dated in or before the month. Unmatched ledger lines (uncashed cheques) are allowed and listed.

Done when
- `[F5-1]` a RIB with a wrong key → refused.
- `[F5-2]` an import whose lines don't lead from opening to closing → refused.
- `[F5-3]` overlapping statement dates on one account → refused.
- `[F5-4]` a match group with unequal sums → refused.
- `[F5-5]` a line already in an active group cannot join another.
- `[F5-6]` a draft made from a statement line (bank fee with no entry yet) is matched automatically when validated.
- `[F5-7]` the reconciliation equation holds on the demo data.
- `[F5-8]` an unmatched statement line dated in the month blocks the month close.
- `[F5-9]` voiding a statement with a matched line → refused.
- `[F5-10]` a profile with a debit column and no credit column → refused.
- `[F5-11]` a June cheque cashed in July → June closes; the cheque is listed as an unmatched ledger line in the June reconciliation.
- `[F5-12]` a statement 15/06–15/07 meets the coverage rule for June.
- `[F5-13]` a profile with comma decimals parses `1 234,50` as 1 234,50 (Vitest).

### F6 — TVA · CDC §8a, RG_TVA_01–05

Rules — settings (Finance manager, data)
- Regime `encaissements` (default) or `débits` (option; the declaration date to the tax administration is required and kept). A change applies from the first day of a later month.
- Periodicity monthly or quarterly; a change applies from a fiscal year start. Quarterly refused when last year's taxable sales reached 1 000 000 MAD (`SYNC-TVA-06`).
- Deadline rule: filed and paid by the last day of the month after the period (data).
- Cash limits for deduction (CGI art. 106-II): 5 000 MAD TTC per day and 50 000 MAD per month, per supplier, with `valid_from`; loss above them `whole` (default: all the payment's TVA) or `excess` (only the share above). See Q2.
- Excluded expenses (CGI art. 106-I): account prefixes, data.
- Account roles: 4455 collected, 34552 deductible goods and services, 34551 deductible assets, 4456 TVA due, 3456 TVA credit.

Rules — items (what a return counts)
- An item = one source of TVA with date, code, base, tax: a ledger line or a payment match.
- Collected, `débits`: tax lines on 4455 and their base lines, by entry date.
- Collected, `encaissements`: payment matches on sale invoices, by payment date; tax = matched amount × invoice tax / invoice TTC, per code, net of credit notes matched to it. Matches against credit notes are not items. Unmatches and refunds count negative.
- Deductible, both regimes (CGI art. 101): payment matches on purchase invoices, pro-rata as above, by payment date.
- Advances: TVA due when received. The advance's 4421 line is an item at its payment date (tax = amount × rate / (1 + rate)). Applying it is a transfer, not an item. Advance tax + later payment tax = invoice tax, declared once.
- Entries with tax lines and no collective account line (cash sale, cash purchase, bank fee) are items at the entry date, in both regimes.
- Cash limit exceeded → the deductible tax is lost per the setting, listed as not deductible; Sync proposes a `TVA_NONDED` draft.
- A deductible item paid by an entry without a payment record → `no_evidence`, not counted until `payment_evidence_add`.
- A deductible item not declared within 12 months after its payment month → `expired`, listed, not counted.
- An invoice's TVA is declared once. A regime change applies to invoices dated from its start; older invoices stay under the old regime until settled.
- Credit: the last validated return's credit is carried in. Net = collected − deductible − credit carried; > 0 TVA due, < 0 new credit.

Rules — returns
- TVA periods are calendar months or quarters, whatever the fiscal year.
- A return covers one month or quarter per the settings in force; prepared only once the period is over. Preparing lists every item not in a validated return and dated up to the period end; earlier ones are labelled `late` (this is how a missed invoice is caught up). Under encaissements, unmatched customer or supplier payments in the period are listed as a warning.
- Preparing creates the return and its settlement draft (journal `OD`, dated the period end): D 4455 collected · C 34552 / 34551 deductible · C 3456 credit carried · then C 4456 due or D 3456 new credit. A negative figure flips its line's side. "Refresh" rebuilds the draft.
- Validation = the Finance manager validates the settlement draft. In the same transaction the TVA plugin stores the return's items, checks their totals equal the settlement lines (`SYNC-TVA-03` if not), and locks the period.
- Lock: any new ledger line on a TVA account or carrying a TVA code, dated in a locked period → `SYNC-TVA-01`. Same check at submit. Accounts 4456 and 3456 are not walled.
- Drill-down: figure → items → entry, invoice or match.
- Return document (F11) with the relevé des déductions (CGI art. 112: per deductible item supplier IF and ICE, invoice, description of goods or services, HT, TVA, payment method and date) and the official sections: sales by rate, exempt sales, deductions on goods and services, on assets, credit carried, TVA due or credit.
- Filing: validating is not filing. After filing on SIMPL the accountant records the filing date and receipt number; until then the return is `validated`.
- Payment: "Record payment" creates a `TVA_PAY` draft linked to the return.
- Status (computed): `preparing`, `submitted`, `validated`, `filed`, `paid`; `late` if not filed or not paid by the deadline.
- Deadline alert on Home and TVA: next return due and days left; orange from 7 days before, and when late.
- Close check `tva_filed`: monthly → the month's return validated; quarterly → at the quarter's last month, the quarter's return validated. Filing not required (December closes in early January). A stub period has no TVA check.
- Not in v1: customs imports, prorata (§14).

Done when
- `[F6-1]` débits: June tax lines on 4455 make the June collected figure, by code.
- `[F6-2]` encaissements: a June invoice paid on 3 July is in the July return, pro-rata.
- `[F6-3]` deduction falls in the month of payment, in both regimes.
- `[F6-4]` a supplier without ICE gives no deduction (RG_TVA_02).
- `[F6-5]` cash payments of 7 000 MAD TTC in a day to one supplier, setting `whole` → all their TVA lost and listed, `TVA_NONDED` proposed.
- `[F6-6]` a carried credit reduces the TVA due; a negative net becomes a new credit.
- `[F6-7]` after validation, a TVA line dated in the period → refused.
- `[F6-8]` an item in a validated return is never offered again.
- `[F6-9]` a June payment matched in July after June is validated → in July's return, labelled `late`.
- `[F6-10]` figures changed between prepare and validate → validation refused.
- `[F6-11]` advance 12 000 TTC at T20 in May, invoice 30 000 TTC in June, balance paid in July → May tax 2 000, July tax 3 000, total 5 000; nothing counted twice.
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
- `[F6-22]` export, exempt-with-deduction and suspension sales appear in their own sections.
- `[F6-23]` a deductible item paid by an entry with no payment record is `no_evidence` and not counted; after `payment_evidence_add` it counts in the next return.
- `[F6-24]` a match undone after its return was validated → a negative item in the next return.
- `[F6-25]` débits: a June invoice posted in July (June closed) → in the July return.
- `[F6-26]` the 7 000 MAD cash case with setting `excess` → lost tax = tax × 2 000 / 7 000.

### F7 — Reports · CDC §8e, RG_ETAT_01, RG_ETAT_02

Rules
- Built on C13. Official = validated only. "Preview with drafts" labelled "Preview — not official", not exportable.
- One fiscal year at a time; a range across two years → refused.
- Trial balance: level (class, 2, 3, 4 digits, full account), date range; opening, debit, credit, closing; totals.
- General ledger: account range and dates; running balance; each line links to its entry.
- Journal report (livre-journal): one journal, date range, entries in number order, totals.
- Livre d'inventaire (loi 9-88): for a closed year, the closing balance of every account, the bilan and the CPC in one export (`inventory_book`).
- CPC and bilan: CGNC model layouts, seeded by migration, not editable in the app (§12 X9). Accounts map to rubrics by longest prefix, so a sub-account inherits its parent's rubric.
- Reclassification by sign: each party's balance on a collective account is placed by its own sign (a customer in credit goes to customer advances in liabilities, never netted); a bank account in credit goes to treasury liabilities.
- Bilan assets show gross, depreciation and provisions, net.
- Before the year closes, the bilan's "Résultat net de l'exercice" = the CPC result.
- N−1 column from the previous closed year; empty for a first year.
- Assets ≠ liabilities → blocking alert naming the cause (balance on an unmapped prefix, e.g. class 8) and export refused (RG_ETAT_02).
- While opening entries are pending: banner "Opening entries not posted yet"; figures shown as they are.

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
- `[F7-10]` a balance on a class 8 account → blocking alert naming the account; export → `SYNC-REP-02`.
- `[F7-11]` reports of a year whose opening entries are pending show the banner.

### F8 — Close · CDC §8e, RG_ETAT_03, RG_ETAT_04

Rules — month track
- Per month, one checklist: no drafts dated in it (core); earlier months closed (core); bank covered and matched (F5); TVA return validated when due (F6); manual items.
- Manual items are data (Finance manager): label, scope (month or year), active. Seeded examples: "Cash counted", "Payroll booked", "Stock counted" (year), "Depreciation booked" (year), "Corporate tax booked" (year).
- Accountant or Finance manager ticks or unticks an item with an optional note. Each tick is a new row; the latest wins. Audited.
- Each blocker links to the screen that fixes it. The Finance manager closes; reopen per C10.

Rules — annual close (Finance manager)
- Allowed only when: every month of the year closed; no draft dated in the year; bilan balances; every TVA return of the year validated; every year-scope item ticked.
- One transaction: (1) the year becomes `closed`; (2) the next year (12 months from the next day) is created and opened with its periods; (3) the `system` user builds and submits the AN draft: journal `AN`, dated the new year's first day; one line per balance-sheet account (classes 1–5) with a non-zero closing balance, except collective accounts, which get one line per party with a non-zero balance instead (never both); the result (classes 6–7) on 1181 "Résultats nets en instance d'affectation". The function only builds AN drafts from the closed year and takes no lines from any caller.
- The Finance manager validates the AN draft (maker = `system`). Rejected → "Rebuild" builds it again; the closed year cannot change, so the lines come out the same.
- Before the year closes, drafts dated in the next year can be saved, and submitted once that year is open.
- Until AN is posted: the new year's reports show a banner (F7-11) and its first month cannot close.
- A closed year never reopens in v1; a later mistake is fixed in the open year.
- Result allocation after the shareholders' meeting is an ordinary accountant draft (1181 → reserves, retained earnings, dividends); the checklist reminds it.

Done when
- `[F8-1]` each blocker is listed with its link, and the database refuses the close while any remains.
- `[F8-2]` tick, untick, tick → three rows; the state is the latest.
- `[F8-3]` annual close with an open month or a missing TVA return → refused.
- `[F8-4]` AN lines equal the closing balances of classes 1–5: per account, and per party on collective accounts (no account-level line there); the result is on 1181.
- `[F8-5]` a failure during the annual close leaves both years unchanged.
- `[F8-6]` after AN is posted, the new year's opening trial balance equals the closed year's closing bilan accounts.
- `[F8-7]` the aged balance is the same before and after the annual close.
- `[F8-8]` the new year's first month cannot close before AN is posted.
- `[F8-9]` a loss year → the 1181 line is on the debit side.
- `[F8-10]` a party whose lines net to 0 at year end gets no AN line; its open items still show through their original lines.

### F9 — Home · CDC §2, §8e

Rules
- All figures computed, official only, following `core.today()`.
- Accountant and Finance manager: revenue, expenses, result (month and year to date, vs last month and the same month last year); cash (class 51); receivables; payables; overdue invoices (count, amount); next TVA deadline; to-do (Accountant: rejected and waiting drafts; Finance manager: drafts to validate, months ready to close).
- 4-week cash projection: today's cash, then per week + open customer invoices due that week (overdue ones in week 1, flagged), − open supplier invoices due that week, − TVA due if its deadline falls in that week; ending cash per week; a negative week is orange. Labelled "Projection from due dates — not official".
- Auditor: last integrity result, recent refusals, reopenings, reversals, discarded drafts.
- Sysadmin: failed sign-ins in 24 hours, locks, suspicious events, active sessions, last backup, restore test, integrity status. No book figure.
- First year: comparisons hidden, not shown as zero.

Done when
- `[F9-1]` each card equals the matching report figure (revenue = class 71 in the CPC for the range; cash = class 51 in the trial balance).
- `[F9-2]` week 1 of the projection includes overdue receivables, flagged.
- `[F9-3]` the Sysadmin home calls no books endpoint.
- `[F9-4]` the TVA card turns orange 7 days before the deadline.
- `[F9-5]` in a first year, comparison values are null (hidden), not 0.
- `[F9-6]` with a demo date, the projection weeks start from `core.today()`.

### F10 — Command bar · §12 A6

Rules
- ⌘K / Ctrl K on every page. Search: entries by ref, invoices by number, parties by name or ICE, accounts by number or label, screens by name; results respect the caller's rights.
- Commands (Accountant only): `paid <supplier> <amount> [date] [cash]`, `received <customer> <amount> [date]`, `fee <amount> [date]`, `invoice <customer> <amount> [code]`; French `payé`, `reçu`, `frais`, `facture`. Words are data (`cmd.word`).
- Parser: deterministic grammar in the browser, unit-tested. Amounts per G2; dates `today`, `yesterday`, `dd/mm`, `dd/mm/yyyy`. The database re-checks the amount and finds the party by name similarity.
- A command returns a proposal (template, party, amount, date, and for payments an open invoice of the same amount to match), shown as a preview. Nothing is written until the accountant confirms; then the normal draft or invoice path runs (C7, F4).
- Two matching parties → a short list. No match → offer to create it. Unknown first word → a search. Auditor → search only.

Done when
- `[F10-1]` `paid Al Baraka 2700` → a `SUPP_PAY` proposal with that party and 2 700,00; nothing written.
- `[F10-2]` `2,700.5`, `2,700.50` and `2,700` → refused; `2,7` → parsed as 2,70 and shown.
- `[F10-3]` an open invoice of the same amount is proposed for matching.
- `[F10-4]` an Auditor cannot create anything from the bar.
- `[F10-5]` French words give the same proposals as English ones.
- `[F10-6]` a name matching two parties → both offered.
- `[F10-7]` a name matching no party → offer to create it.
- `[F10-8]` an unknown first word → treated as a search.

### F11 — Exports · CDC §7, §8a, §8e, §8f · D11

Rules
- Engines: ExcelJS (Excel), @react-pdf/renderer (PDF), loaded only when an export starts; self-hosted IBM Plex fonts embedded. Full ledger as CSV.
- Flow: kind and parameters → `export_log` (C15) → stamp → read data with the stamp's `upto_seal` → build → download `sync_<kind>_<period>_<export id>.<ext>`.
- Every PDF page footer: export id, generated at, by, period, chain head short form. Every Excel file: a `Stamp` sheet and the same values in document properties.
- Excel: amounts are numbers with a 2-decimal format; text from data always written as text, never as a formula. CSV: a cell starting with `=`, `+`, `-`, `@`, tab or carriage return is prefixed with `'`.
- PDF limited to 5 000 lines; above, Sync offers Excel or CSV.
- Invoice PDF carries every CGI art. 145 mention: seller name, legal form, address, ICE, IF, RC, TP; customer name, address, ICE (professional); number and date; items with quantity, unit price, HT; TVA per rate; TTC; due date and payment terms; a credit note names the invoice it credits. A second export of one invoice is marked "Copy".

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

Done when
- `[F11-1]` every export kind calls `export_log` before reading data (network assertion).
- `[F11-2]` two files from the same stamp have identical figures, even with entries validated in between.
- `[F11-3]` a label `=1+1` (or `=HYPERLINK(...)`) stays text in Excel and in CSV.
- `[F11-4]` the invoice PDF contains every art. 145 mention.
- `[F11-5]` the Sysadmin can export only the security log.
- `[F11-6]` a PDF over 5 000 lines (e.g. a 50 000-line general ledger) → refused with the Excel/CSV suggestion.
- `[F11-7]` a 50 000-line general ledger exports to Excel and to CSV.

---

## 8. Demo steps (one Playwright spec each, P4-2)

| Step | Shows | Ids |
|---|---|---|
| 1 | Sysadmin: security log, a suspicious lock, technical logs, backup status | C1, C2, C11, F1, P5, P6 |
| 2 | Supplier invoice from the Inbox; accountant submits, manager validates | F2, F4, C6–C8 |
| 3 | A mistake fixed by reversal | C9, F3 |
| 4 | Customer invoice, payment matched, aged balance | F4 |
| 5 | TVA return prepared, validated, locked | F6 |
| 6 | CPC → bilan, exported to PDF with its stamp | F7, F11, C15 |
| 7 | Month closed from its checklist | C10, F8, F5 |
| 8 | Auditor: read-only, audit trail, integrity check, audit extract | C11, C12, F1, F11 |
| 9 | Annual close and opening entries (`yearend`) | F8 |

---

## 9. Required deliverables (not features)

- `docs/PRIVACY.md` (G8): written. `docs/DECISIONS.md`: written.
- `docs/design/`: use case, class and sequence diagrams in Mermaid (CDC §5). To write.
- `docs/MANUAL.md`: user manual per role (CDC §5). To write.
- Final report: outside the repo.

---

## 10. Build order (slices)

One slice = migration(s) + screen + every Done-when of its ids green; the next starts only then.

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
- **X1** Exports back in (D11), each with a stamp and chain head.
- **X2** Rules (TVA rates, journals) edited by the Finance manager, not the Accountant (D1).
- **X3** RG_ECR_03 "chronological" = ledger (validation) order; document date also stored (D5).
- **X4** Drafts block a month close; months close in order; only the latest reopens (D6).
- **X5** One open fiscal year, strictly (D7).
- **X6** The Sysadmin sees no books (D2).
- **X7** Payment terms: default 60, max 120, up to 180 with a sector decree (loi 69-21).
- **X8** Technical logs in the app; PostgREST's own process log stays on stdout (P6).
- **X9** CPC and bilan layouts are seeded data, changed only by migration.
- **X10** A closed year never reopens in v1.

Added
- **A1** Bank screen (CSV import, matching). **A2** Inbox (no OCR). **A3** Posting templates and engine. **A4** Hash chains (C12). **A5** Cash projection (F9). **A6** Command bar (F10). **A7** Demo date (G3). **A8** Opening journal `AN`. **A9** Report preview with drafts, labelled. **A10** Credit notes. **A11** Refusals in the audit trail (C11). **A12** Reproducible exports (`upto_seal`). **A13** TVA deduction limits and exclusions (CGI 101, 106-I, 106-II), advances, filing record. **A14** Plugin walls as database roles (C16). **A15** Invoice snapshot at numbering (F4).

CDC §5 deliverables: §9.

---

## 13. Mockup

The mockup is a visual reference only. Where it differs from this spec (account numbers, who may reverse, validate or reopen, draft numbers, labels), this spec wins.

---

## 14. Not in v1

Second factor at sign-in · signed PDFs · structured e-invoicing (CGI art. 145-IX) · OCR · automatic bank feeds · multi-currency · fixed-asset register and depreciation schedules · TVA prorata for mixed activity · corrective TVA returns for a filed period · TVA transition items on a regime change · customs imports · migration lint for destructive column changes on append-only tables · JWT key rotation without downtime · TVA withholding (RAS, art. 117) · late-payment penalties and the loi 69-21 declaration · ESG, financing table and ETIC statements · several companies · two open years · year reopen · off-site encrypted backups · Trusted Types in the CSP · cash count reconciliation · merging duplicate parties · corporate tax computation.

---

## 15. Open questions (confirm with an accountant before the slice)

| # | Question | Default in this spec | Slice |
|---|---|---|---|
| Q2 | Cash over the 106-II limit: is the whole TVA of the payment lost, or only the share above the limit? | whole (setting `over_limit`) | S10 |
| Q3 | Under `débits`, is TVA on an advance due when received? | yes, both regimes | S10 |
| Q4 | Must sale invoice numbers follow invoice dates (CGI art. 145)? | warning only (F4) | S8 |
| Q5 | Which accounts belong in the 106-I exclusion list? | missions and receptions only | S10 |
| Q6 | Which operations of a small company fall under TVA withholding (RAS TVA, CGI art. 117, since LF 2024)? | none handled in v1 | S10 |
| Q7 | Should 106-I eligibility be judged per transaction (nature of the purchase, use) rather than per account prefix? | prefix list + per-invoice "not deductible" flag | S10 |
| Q8 | Which 106-II exceptions apply (purchases of agricultural products from farmers, others)? | none: limits apply to every supplier | S10 |
| Q9 | Which art. 108 cases allow quarterly returns below 1 M MAD (new, seasonal, occasional taxpayers)? | quarterly allowed below 1 M MAD; first year follows the setting | S10 |
| Q10 | Loi 69-21: does the company fall in scope (sales threshold), and must deadlines run from delivery for some sales? | in scope; 60/120 days from the invoice date | S2 |
