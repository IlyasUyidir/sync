# Sync — CDC companion

Source: CDC "COMP_2026" v1.0 (13 Oct 2026, Gouvernance des SI).
Builders read only `docs/build/`. This file is for people: how Sync answers the CDC, where it departs from it, and what is still open.

## Scope

Web accounting for one small Moroccan company: CGNC double entry, maker-checker, append-only ledger corrected by reversals, invoices, payments and matching, bank reconciliation, TVA returns, CPC and bilan, period and year closing, audit trail, hash chains, stamped exports.

## Glossary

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
- **ICE**: 15-digit company id. **IF**: tax id. **RC**: trade register. **TP**: taxe professionnelle.
- **HT / TVA / TTC**: before tax / tax / with tax. **CPC**: income statement. **Bilan**: balance sheet.
- **Encaissements** (legal default): TVA on sales due when paid. **Débits** (option): due when invoiced.
- **Collective account**: 3421 customers, 4411 suppliers, 4481 asset suppliers, 4421 customer advances, and their sub-accounts; every line on them names a party.

## CDC traceability

Section ids are those of `docs/build/INDEX.md`.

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
| RG_AUD_03 | C11, R | grants, row security |
| RG_AUD_04 | G8, C4 | inventory, minimisation |
| Hashed passwords | C1 | bcrypt |
| RBAC | R | database roles + row security |
| HTTPS | P1 | Caddy TLS, HSTS |
| ACID | C8, F8 | one transaction |
| < 5 s reports | C13 | index + test (target 1 s) |
| Backup | P5 | scheduled dumps + restore test |
| Exports (§8a, §8e, §8f) | C15, F11 | stamp + audit |
| Technical logs (§8f) | P6, F1 | ingest + read-only screen |
| Interoperability (§7) | F11 | Excel, CSV |

## Changes to the CDC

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

## Open questions

Confirm with an accountant before the slice. Until answered, the default is what the rule in `docs/build/` says.

| # | Question | Default | Rule | Slice |
|---|---|---|---|---|
| Q2 | Cash over the 106-II limit: is the whole TVA of the payment lost, or only the share above the limit? | whole (`over_limit`) | F6.5 | S10 |
| Q3 | Under `débits`, is TVA on an advance due when received? | yes, both regimes | F6.14 | S10 |
| Q4 | Must sale invoice numbers follow invoice dates (CGI art. 145)? | warning only | F4.20 | S8 |
| Q5 | Which accounts belong in the 106-I exclusion list? | missions and receptions only | F6.6 | S10 |
| Q6 | Which operations of a small company fall under TVA withholding (RAS TVA, CGI art. 117, since LF 2024)? | none handled in v1 | — | S10 |
| Q7 | Should 106-I eligibility be judged per transaction (nature of the purchase, use) rather than per account prefix? | prefix list + per-invoice "not deductible" flag | F4.15, F6.6 | S10 |
| Q8 | Which 106-II exceptions apply (purchases of agricultural products from farmers, others)? | none: limits apply to every supplier | F6.5 | S10 |
| Q9 | Which art. 108 cases allow quarterly returns below 1 M MAD (new, seasonal, occasional taxpayers)? | quarterly allowed below 1 M MAD; first year follows the setting | F6.3 | S10 |
| Q10 | Loi 69-21: does the company fall in scope (sales threshold), and must deadlines run from delivery for some sales? | in scope; 60/120 days from the invoice date | C4.7, F4.3 | S2 |

## Not in v1

New ideas go to `docs/SPEC-v1.1.md`.

Second factor at sign-in · signed PDFs · structured e-invoicing (CGI art. 145-IX) · OCR · automatic bank feeds · multi-currency · fixed-asset register and depreciation schedules · TVA prorata for mixed activity · corrective TVA returns for a filed period · TVA transition items on a regime change · customs imports · migration lint for destructive column changes on append-only tables · JWT key rotation without downtime · TVA withholding (RAS, art. 117) · late-payment penalties and the loi 69-21 declaration · ESG, financing table and ETIC statements · several companies · two open years · year reopen · off-site encrypted backups · Trusted Types in the CSP · cash count reconciliation · merging duplicate parties · corporate tax computation.

## Known limits

- A script injected in the page (XSS) can use the in-memory access token while the page is open. Defences: strict CSP (P1), no token in browser storage (F1).
- Two accounts held by one person cannot be detected; they are allowed and audited.
- A stamp is a trace, not a signature: anyone regenerates the file from the stamp and compares; an edited file then differs.
- Grants stop the app, not a database superuser; the hash chains make a superuser's edit visible, and only a chain head kept outside the database catches a deleted tail.
- Filing the CNDP declaration is the company's duty (`docs/PRIVACY.md`).

## Required deliverables (not features)

- `docs/PRIVACY.md`, `docs/DECISIONS.md`: written.
- `docs/design/`: use case, class and sequence diagrams in Mermaid (CDC §5). To write.
- `docs/MANUAL.md`: user manual per role (CDC §5). To write.
- Final report: outside the repo.

## Build order (slices)

One slice = migration(s) + screen + every test of its sections green; the next starts only then.

| Slice | Content |
|---|---|
| S0 | Platform skeleton: P1, P2, P3, P4 (empty app, CI green) |
| S1 | Sign-in and users: C1, C2, C11, audit chain of C12, F1 (shell, users, security) |
| S2 | Referentials: C3, C4, C5 |
| S3 | Rules and drafts: C6, C7, C16, C17 |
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
