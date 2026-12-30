# Sync — Decision log

"Where" names sections (G, R, C, P, F; see the README) and changes listed in `docs/CDC.md` (X). A decision changes only with a new entry that names the one it replaces.

| Id | Decision | Why | Where |
|---|---|---|---|
| D1 | The Finance manager edits accounting rules (TVA rates, templates, TVA settings, bank rules, checklist). | Rules decide the money; the person who approves entries owns them. | R, C6, X2 |
| D2 | The Sysadmin edits no rules and reads no books. | Whoever controls accounts and passwords must not also control the money. | R, X6 |
| D3 | Only Accountants write drafts; Finance managers validate or reject. | Maker-checker by role, not only by person. | R, C7, C8 |
| D4 | A validated entry is fixed only by a reversal draft, which goes through maker-checker. | The ledger is append-only; corrections stay visible. | C9 |
| D5 | Entry numbers are given at validation, in ledger order. | No gaps from rejected or discarded drafts. | C8, X3 |
| D6 | Drafts block a month close; months close in order; only the latest reopens. | The books of a closed month never move. | C10, X4 |
| D7 | One open fiscal year at a time. | RG_REF_04 kept strictly; two open years is v1.1. | C5, X5 |
| D8 | Amounts shown `2 700,00`; input with comma or dot, never both. | Moroccan usage; no ambiguous amounts. | G2 |
| D9 | Business "today" from `core.today()` (demo date or real date); timestamps always real. | Demo scenarios without faking the audit clock. | G3 |
| D10 | Not recorded yet. | — | — |
| D11 | Exports are back in, each with a stamp tied to the state of the books. | CDC asks for exports; a stamp makes a file checkable. | C15, F11, X1 |
| D12 | Hash chains on the ledger and the audit trail are required. | Makes a superuser's edit visible. | C12 |
| D13 | 10-minute access token in memory plus a rotating refresh cookie. | Nothing usable left in browser storage; reuse is detected. | C1 |
| D14 | The database is built only by forward migrations (dbmate). | One reproducible path to every schema. | P3 |
| D15 | One "Done when" id, one test; CI checks both ways. | Every rule is proven, none silently dropped. | G10, P4 |
| D16 | Caddy is the only door: TLS, headers, limits. | One place for edge security. | P1 |
| D17 | Daily backups with a manifest, weekly restore test. | A backup counts only once it has been restored. | P5 |
| D18 | Build docs and core SQL are split by area, one file each; rule text lives only there, SQL keeps the id. | A builder or reviewer reads one area, not the whole spec; code is compared with a text it does not contain. | G0, P3 |
| D19 | The screens are in English and French, picked on any page. The code and the database stay in English; `web/src/core/fr.ts` and `fr.database.ts` hold the French. | One place to correct a word; a text with no French fails a test, and what is typed in the books is never translated. | F1 |
