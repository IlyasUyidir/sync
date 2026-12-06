# Sync — Data model

Status: draft 0.4.2. Covers the whole of v1. For review.
Rules referenced here are specified in `docs/SPEC.md` v0.4.2 (ids `G`, `C`, `P`, `F`).

---

## 1. Big picture

```
 browser ── React (Vite) · shows, previews, never decides
    │  HTTPS
 ┌──▼───────────────┐
 │ Caddy  (web)     │  TLS · headers · CSP · rate limits · sets X-Forwarded-For
 └──┬───────────┬───┘
    │ /api      │ /  (built UI)
 ┌──▼────────┐
 │ PostgREST │  API generated from the schemas below
 └──┬────────┘
    │ SET ROLE <role from token>
 ┌──▼─────────────────────────────────────────────────────────────┐
 │ PostgreSQL 16                                                   │
 │  core  ── the plate: users, sessions, accounts, parties,        │
 │           journals, years, periods, rules, documents, drafts,   │
 │           LEDGER (entry, entry_line, entry_seal), audit, exports │
 │  inbox · inv · bank · tva · rep · close · home · cmd            │
 │           ── plugins: own schema, own owner role, studs only    │
 │  ops   ── technical logs and job runs                           │
 └──▲─────────────────────────────────────────────────────────────┘
    │ psql / pg_dump
 ┌──┴──────┐
 │ jobs    │  backups · restore test · integrity · log ingest · purge
 └─────────┘
```

Four ideas carry everything:
1. **Append-only ledger.** `core.entry`, `core.entry_line`, `core.entry_seal` accept INSERT and SELECT, nothing else. Drafts live apart in editable tables.
2. **One table of lines.** Every balance, report, TVA figure and aged balance is a view or function over `core.entry_line`. No stored totals.
3. **Rules as data.** TVA rates, templates, TVA settings, bank rules, statement layouts, checklist items, command words are rows.
4. **Lego plate.** Each plugin is a schema owned by its own role; grants allow only the studs (§7).

---

## 2. Database roles

| Role | Login | Used by | Can |
|---|---|---|---|
| `sync_owner` | no | migrations | owns core and ops objects |
| `sync_engine` | no | owner of core write functions | INSERT+SELECT on ledger, seals, audit, exports, documents; UPDATE on drafts, periods, years, counters, users, sessions |
| `sync_inbox`, `sync_inv`, `sync_bank`, `sync_tva`, `sync_rep`, `sync_close`, `sync_home`, `sync_cmd` | no | plugin owners | own their schema; studs only (§7) |
| `authenticator` | yes | PostgREST | switch to the four token roles and `anon` |
| `anon` | no | no token | `login`, `refresh`, `logout` |
| `accountant`, `finance_manager`, `auditor`, `sysadmin` | no | token roles | SPEC §3 |
| `sync_ops` | yes | jobs service | INSERT on `ops` tables, purge function, `verify_integrity` |
| `sync_backup` | yes | jobs service | `pg_read_all_data`, `BYPASSRLS`, CREATEDB (restore test) |

Walls around every append-only table (each is enough to stop the app):
- **Grants:** no runtime role has UPDATE, DELETE or TRUNCATE. Only the owning function role has INSERT.
- **Triggers:** `BEFORE UPDATE OR DELETE` (row) and `BEFORE TRUNCATE` (statement) raise `SYNC-ECR-00`. They also stop owners, which are never used at runtime.
- **Hash chains** (C12): detect what a superuser could still do.

Write functions are `SECURITY DEFINER`, owned by `sync_engine` (core) or the plugin's role, with `SET search_path = <schema>, pg_temp`. Each starts with `core.me()` (user id and role from the token, checked against the database).

Function privileges (PostgreSQL grants EXECUTE to `PUBLIC` on every new function by default):
- The first migration runs `ALTER DEFAULT PRIVILEGES FOR ROLE <r> REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC` for `sync_owner`, `sync_engine` and every plugin owner role, and `REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA <s> FROM PUBLIC` after each schema's migration.
- Each function is then granted to exactly the roles in its "Caller" column (§4, §8). *Plugin only* functions are granted to the named plugin roles, never to a token role.
- Catalog test `[C16-4]`: no function in an app schema is executable by `PUBLIC`, and every grant matches the Caller column.

Transaction locks (advisory, `pg_advisory_xact_lock`), always taken in this order: `seal` → `audit`. `draft_approve` takes the seal lock at step 5 (z_seal) and the audit lock after it; no function takes the seal lock while holding the audit lock. A lint test greps the functions for the order.

Statement timeouts: app roles 15 s, `sync_ops` and `sync_backup` 60 s (P2); `pg_dump` sets its own session timeout to 0.

Why `BYPASSRLS`: every app table has `FORCE ROW LEVEL SECURITY` (§5), and `pg_read_all_data` does not bypass it. `pg_dump` turns row security off for its session and fails on any table whose policies would hide rows, unless its role bypasses RLS. The role has no write grant anywhere, so the attribute only widens what it can read, which is already everything.

The dump skips the contents of `core.jwt_key` (`--exclude-table-data=core.jwt_key`): the secret stays in the Docker secret file, and `migrate` writes it back on restore. A backup file therefore never carries a key that signs tokens.

---

## 3. Core tables

Notation: SQL-like. `→` = foreign key. Tables a user writes have `created_at timestamptz default now()` and `created_by uuid → core.app_user` (omitted below).

### 3.1 Company and clock

```sql
core.company                                   -- exactly one row
  id            smallint pk check (id = 1)
  name          text not null
  legal_form    text null                      -- 'SARL', 'SA', 'SARL AU', …
  address, city, phone, email   text null
  ice           char(15) null check (core.ice_ok(ice))
  if_number, rc_number, tp_number, cnss_number   text null
  capital       numeric(14,2) null
  mode          text not null default 'live' check (mode in ('live','demo'))
  demo_today    date null
  check (mode = 'demo' or demo_today is null)  -- C5-5

core.today() returns date   -- coalesce(demo_today, (now() at time zone 'Africa/Casablanca')::date)
```

- Column grants: only `sync_owner` (demo loader) can write `mode` and `demo_today`. The Finance manager updates the other columns through `company_update`.
- `core.company_ready_for_sales()` returns the missing fields (F4-13).

### 3.2 Users and sessions

```sql
type core.app_role as enum ('accountant','finance_manager','auditor','sysadmin','system')

core.app_user
  id                    uuid pk default gen_random_uuid()
  email                 text not null           -- unique index on lower(email)
  full_name             text not null
  role                  core.app_role not null
  password_hash         text not null           -- crypt(pw, gen_salt('bf', 12)); '!' for system
  must_change_password  bool not null default true
  password_changed_at   timestamptz null
  active                bool not null default true

core.session
  id                 uuid pk default gen_random_uuid()
  user_id            uuid → core.app_user not null
  refresh_hash       bytea not null unique       -- sha256 of the current refresh token
  prev_refresh_hash  bytea null                  -- previous one, accepted until rotated_at + 10 s
  rotated_at         timestamptz null
  created_at         timestamptz not null default clock_timestamp()
  last_refresh_at    timestamptz not null default clock_timestamp()
  expires_at         timestamptz not null        -- created_at + 10 h
  must_change_password bool not null
  revoked_at         timestamptz null
  revoked_reason     text null check (revoked_reason in
                     ('logout','password_change','password_reset','role_change',
                      'deactivated','admin','refresh_reuse','superseded'))
  ip                 inet null
  user_agent         text null check (length(user_agent) <= 200)
index on session (user_id) where revoked_at is null

core.login_guard                               -- one row per (email, IP) that failed recently
  email_lower     text
  ip              inet                        -- 0.0.0.0 = the per-email row
  pk (email_lower, ip)
  failures        smallint not null           -- failures in the current window
  window_start    timestamptz not null
  locked_until    timestamptz null
```

- `system` is one non-login user that writes opening entries drafts and nothing else.
- Nobody but `sync_engine` reads `password_hash` or `*_hash` columns. Other roles read names through `core.user_directory (id, full_name, role, active)`.
- "Active session" = `revoked_at is null and expires_at > now() and last_refresh_at > now() - 30 min`.
- `core.login_guard` is written only by `login()` (`sync_engine`). It replaces counting `audit_log` rows: a lookup by primary key, and no audit-lock contention to decide a lock.
- `superseded`: `login()` reads the `__Host-sync_rt` cookie it receives; if it matches an active session, that session is revoked (`superseded`) before the new one is created and its cookie set (F1 edge case). A cookie that matches nothing is ignored.

### 3.3 Chart of accounts

```sql
core.account
  number       text pk check (number ~ '^[1-8][0-9]{3,7}$')   -- RG_REF_01
  label        text not null
  class        smallint generated always as (left(number,1)::smallint) stored
  parent       text → core.account null    -- set by trigger: longest existing prefix
  needs_party  bool not null default false -- 3421…, 4411…, 4481… and children
  active       bool not null default true
```

- `core.is_postable(number)` = active and no child account.
- Insert trigger: numbers longer than 4 digits need an existing parent; a child inherits `needs_party`.
- No DELETE grant (RG_REF_02). Deactivation checks: balance in the open year ≠ 0; used by an active template line, a journal default or an active bank account (C3-5).

### 3.4 Parties

```sql
core.party
  id                  uuid pk default gen_random_uuid()
  kind                text not null check (kind in ('customer','supplier','both'))
  name                text not null
  is_professional     bool not null default true
  ice                 char(15) null check (core.ice_ok(ice))
  if_number, rc_number          text null
  address, city, contact_name, email, phone   text null
  payment_terms_days  int  not null default 60 check (payment_terms_days between 0 and 180)
  sector_decree_ref   text null                  -- the decree that allows > 120 days (loi 69-21)
  active              bool not null default true
  check (not is_professional or ice is not null)                 -- RG_REF_03
  check (payment_terms_days <= 120 or sector_decree_ref is not null)
unique index on (ice) where active and ice is not null
```

- Deactivation refused while `core.party_balance(party_id, today)` ≠ 0 on any collective account (C4-4).
- `core.ice_ok(ice)`: null, or 15 digits with `ice::numeric % 97 = 0` (the 2 last digits are a mod-97 key over the first 13). Used by `core.company` and `core.party`.

### 3.5 Journals, fiscal years, periods

```sql
core.journal
  code         text pk check (code ~ '^[A-Z]{2,4}$')
  label        text not null
  kind         text not null check (kind in ('purchases','sales','bank','cash','general','opening'))
  account_no   text → core.account null
  system_only  bool not null default false      -- true for AN
  active       bool not null default true
  check ((kind in ('bank','cash')) = (account_no is not null))

core.fiscal_year
  id         serial pk
  label      text unique not null              -- '2025'
  starts_on  date not null
  ends_on    date not null
  status     text not null default 'open' check (status in ('open','closed'))
  closed_at timestamptz, closed_by uuid
  check (ends_on > starts_on and ends_on < starts_on + interval '24 months')
  exclude using gist (daterange(starts_on, ends_on, '[]') with &&)
unique index on (status) where status = 'open'                     -- RG_REF_04

core.period
  id              serial pk
  fiscal_year_id  int → core.fiscal_year not null
  starts_on, ends_on  date not null
  status          text not null default 'open' check (status in ('open','closed'))
  closed_at timestamptz, closed_by uuid
  check (ends_on >= starts_on)
  unique (fiscal_year_id, starts_on)
  exclude using gist (daterange(starts_on, ends_on, '[]') with &&)

core.journal_counter                           -- gapless numbering, RG_ECR_03
  fiscal_year_id  int → core.fiscal_year
  journal_code    text → core.journal
  last_number     int not null default 0
  pk (fiscal_year_id, journal_code)
```

- Periods: one per calendar month, cut at the year's edges. A year from 15/03 gets a first period 15/03–31/03 and a last one 01/03–14/03 of the next year. Constraint trigger: each period lies inside its year, and the year's periods tile it with no gap.
- Contiguity: `fiscal_year_open` (first year only) and `close.year_close` create years; a new year must start the day after the latest year ends (C5).
- Why a counter row and not a sequence: a sequence keeps the number when a transaction fails, leaving a gap. A counter row updated inside the validation transaction rolls back with it.

### 3.6 Rules

```sql
core.tva_code                                  -- rows, added by the Finance manager
  code        text pk check (code ~ '^[A-Z0-9_]{2,12}$')
  label       text not null
  treatment   text not null check (treatment in
              ('taxable','exempt_with_deduction','exempt_without_deduction',
               'export','suspension','out_of_scope'))
  active      bool not null default true

core.tva_rate                                  -- append-only
  id          serial pk
  code        text not null → core.tva_code
  rate        numeric(5,4) not null check (rate >= 0 and rate < 1)
  valid_from  date not null
  label       text not null
  unique (code, valid_from)
-- insert check: valid_from > ends_on of the latest closed period (C6-8)
-- check: rate = 0 unless the code's treatment is 'taxable'

Codes are data, not a fixed list: the 2024–2026 reform used in-between rates (16 %, 18 %, 12 %, 13 %…) for some goods, so a code names a kind of operation and its rate history lives in `core.tva_rate`. Seeded codes: `T20`, `T10` (taxable), `T14`, `T7` (taxable, history kept for old periods), `EXO_D` (exempt with deduction), `EXO` (exempt without deduction), `EXPORT`, `SUSP` (suspension), `HC` (out of scope).

core.template
  code          text not null
  version       int  not null
  label         text not null
  journal_code  text → core.journal not null   -- default; caller may pick another journal of the same kind
  active        bool not null default true      -- only this column ever changes
  pk (code, version)
unique index on (code) where active

core.template_line
  template_code, template_version, line_no smallint
  side            char(1) not null check (side in ('D','C'))
  account_source  text not null check (account_source in ('fixed','param','journal'))
  account_no      text → core.account null     -- when fixed
  account_param   text null                    -- when param: 'expense', 'revenue', 'asset'
  allowed_prefix  text null                    -- when param: '6', '71', '2'
  amount_kind     text not null check (amount_kind in ('ht','tva','ttc','amount'))
  with_party      bool not null default false
  pk (template_code, template_version, line_no)
  fk (template_code, template_version) → core.template
  check ((account_source = 'fixed') = (account_no is not null))
  check ((account_source = 'param') = (account_param is not null and allowed_prefix is not null))
```

Seeded templates (CGNC accounts). `{x:p}` = account chosen by the user under prefix p; `{journal}` = the journal's account.

```
PUR_EXP        ACH  D {expense:6} ht  · D 34552 tva       · C 4411 ttc party
PUR_ASSET      ACH  D {asset:2} ht    · D 34551 tva       · C 4481 ttc party
PUR_CASH       CAI  D {expense:6} ht  · D 34552 tva       · C {journal} ttc
PUR_CREDIT     ACH  D 4411 ttc party  · C {expense:6} ht  · C 34552 tva
SALE           VTE  D 3421 ttc party  · C {revenue:71} ht · C 4455 tva
SALE_CREDIT    VTE  D {revenue:71} ht · D 4455 tva        · C 3421 ttc party
CUST_PAY       BQ   D {journal} amount         · C 3421 amount party
CUST_PAY_CASH  CAI  D {journal} amount         · C 3421 amount party
SUPP_PAY       BQ   D 4411 amount party        · C {journal} amount
SUPP_PAY_CASH  CAI  D 4411 amount party        · C {journal} amount
BANK_FEE       BQ   D 6147 ht · D 34552 tva    · C {journal} ttc
TVA_PAY        BQ   D 4456 amount              · C {journal} amount
TVA_NONDED     OD   D {expense:6} amount       · C 34552 amount
CUST_ADVANCE   BQ   D {journal} amount         · C 4421 amount party (tax_code)
ADVANCE_APPLY  OD   D 4421 amount party        · C 3421 amount party
```

`CUST_ADVANCE` (acompte reçu): the full amount goes to 4421 "Clients - avances et acomptes reçus" (seeded with `needs_party`); its line carries the TVA code, and the TVA return reads its tax from it (DATA-MODEL §8.4). `ADVANCE_APPLY` moves the advance onto 3421 when the invoice exists, so it can be matched like any payment (matching stays within one account).

Engine (C6), `core.engine_lines(template, version, params) returns setof draft line`:
1. load the template version; check every chosen account: postable and under its prefix;
2. per item: HT ≥ 0,01; rate for (code, date) or `SYNC-RULE-01`;
3. `ht` lines: group items by (resolved account, TVA code), sum HT; `tax_code` = the code;
4. `tva` lines: per code with rate > 0, `round(sum_ht × rate, 2)` (PostgreSQL `round` on numeric is half away from zero = half-up for positives), or the override within ±0,01 × item count; `tax_code` = the code;
5. not deductible (`params.deductible = false`, or an item whose account starts with a prefix in `tva.nondeductible_prefix`; purchase templates only): that tax goes into the base lines of its code, split by HT share (`round(tax × line_ht / code_ht, 2)`, half-up; the last cent goes to the largest line, first by line order on a tie), and no `tva` line is made for it;
6. `ttc` = Σ ht lines + Σ tva lines; `amount` = `params.amount`;
7. drop zero lines; number lines in template order.

### 3.7 Documents (pieces)

```sql
core.document                                  -- append-only
  id          uuid pk default gen_random_uuid()
  filename    text not null check (length(filename) <= 200)
  mime        text not null check (mime in ('application/pdf','image/jpeg','image/png'))
  size_bytes  int  not null check (size_bytes between 1 and 5242880)
  sha256      bytea not null unique             -- same file twice → existing id returned
  content     bytea not null
```

- `mime` is set from the first bytes (`%PDF-`, `FF D8 FF`, `89 50 4E 47 0D 0A 1A 0A`), never from the client.
- Upload: `core.document_upload()` takes the raw body (`Content-Type: application/octet-stream`) and the file name from header `Sync-Filename` (URL-encoded).
- Download: `core.document_file(id)` returns the bytes with `Content-Type` from `mime`, `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff` (set through `response.headers`).

### 3.8 Drafts (editable)

```sql
type core.draft_status as enum ('draft','submitted','rejected','posted','discarded')

core.draft_entry
  id                 uuid pk default gen_random_uuid()
  journal_code       text → core.journal not null
  entry_date         date not null
  label              text not null
  piece_ref          text null                  -- required at submit
  document_id        uuid → core.document null
  status             core.draft_status not null default 'draft'
  version            int  not null default 1    -- +1 on every edit of the draft or its lines
  reverses_entry_id  bigint → core.entry null
  template_code      text null
  template_version   int  null
  meta               jsonb not null default '{}' -- plugin data, one key per plugin (§7)
  updated_at, submitted_at  timestamptz null
  rejected_by uuid, rejected_at timestamptz, reject_reason text
  discarded_by uuid, discarded_at timestamptz
  posted_entry_id    bigint → core.entry null
  check (jsonb_typeof(meta) = 'object')

core.draft_line
  id          uuid pk default gen_random_uuid()
  draft_id    uuid → core.draft_entry not null on delete cascade
  line_no     smallint not null check (line_no between 1 and 500)   -- C7-7
  account_no  text → core.account not null
  party_id    uuid → core.party null
  label       text null
  tax_code    text null → core.tva_code
  debit       numeric(14,2) not null default 0
  credit      numeric(14,2) not null default 0
  check (debit >= 0 and credit >= 0 and ((debit = 0) <> (credit = 0)))
  unique (draft_id, line_no)
```

Who writes what directly (PostgREST tables, row security):
- `accountant`: INSERT/UPDATE `draft_entry` columns `journal_code, entry_date, label, piece_ref, document_id`; INSERT/UPDATE/DELETE `draft_line` — own drafts in `draft` or `rejected` only. A trigger bumps `version`.
- `status`, `version`, `meta`, `posted_entry_id`, `reject_*`, `discarded_*`: functions only.

### 3.9 Ledger (append-only)

```sql
core.entry
  id                 bigint generated always as identity pk
  fiscal_year_id     int  → core.fiscal_year not null
  journal_code       text → core.journal not null
  number             int  not null
  ref                text generated always as (journal_code || '-' || lpad(number::text, 4, '0')) stored
  entry_date         date not null
  label              text not null
  piece_ref          text not null                          -- RG_ECR_05
  document_id        uuid → core.document null
  reverses_entry_id  bigint → core.entry null unique        -- at most one reversal
  draft_id           uuid → core.draft_entry not null unique
  template_code      text null
  template_version   int  null
  meta               jsonb not null default '{}'
  created_by         uuid → core.app_user not null          -- maker
  validated_by       uuid → core.app_user not null          -- checker
  validated_at       timestamptz not null                   -- clock_timestamp(), set by the function
  unique (fiscal_year_id, journal_code, number)
  check (created_by <> validated_by)                        -- last wall for maker-checker

core.entry_line
  id          bigint generated always as identity pk
  entry_id    bigint → core.entry not null
  line_no     smallint not null
  account_no  text → core.account not null
  party_id    uuid → core.party null
  label       text null
  tax_code    text null → core.tva_code
  debit       numeric(14,2) not null default 0
  credit      numeric(14,2) not null default 0
  check (debit >= 0 and credit >= 0 and ((debit = 0) <> (credit = 0)))
  unique (entry_id, line_no)

core.entry_seal                                             -- append-only, C12
  id          bigint generated always as identity pk        -- chain order
  entry_id    bigint → core.entry not null unique
  prev_hash   bytea null                                    -- null only for the first seal
                                                            -- ids can skip (a rolled-back validation uses one up):
                                                            -- gaps are found by prev_hash links, never by id order
  hash        bytea not null
  sealed_at   timestamptz not null default clock_timestamp()

indexes: entry_line (account_no), (party_id), (entry_id); entry (entry_date), (journal_code),
         (fiscal_year_id, entry_date)
```

Triggers on the ledger:
- `BEFORE UPDATE OR DELETE` / `BEFORE TRUNCATE` on all three → `SYNC-ECR-00`.
- `BEFORE INSERT ON core.entry` → date ≤ today, period open, year open (`SYNC-ECR-06/07/08`); bank/cash journal touch checked at commit (below).
- `BEFORE INSERT ON core.entry_line` → account postable; party present if `needs_party`.
- Deferred constraint trigger `a_balance` (`AFTER INSERT ON core.entry … DEFERRABLE INITIALLY DEFERRED`) → at commit: ≥ 2 lines, debit = credit (`SYNC-ECR-01/02`), bank/cash journal touches its account (`SYNC-ECR-13`).
- Plugin reactions (stud 4) are deferred constraint triggers on the same event named `m_<nn>_<plugin>`, so they run after `a_balance` and see every line. The two digits set the order on purpose: `m_10_inv` (makes matches), `m_20_bank`, `m_30_tva` (reads the matches). `core.plugin.reaction_order` holds the number; a catalog test checks each trigger name against it, so the order never depends on a plugin's name.
- Deferred constraint trigger `z_seal` (same event, runs last by name order) → takes the seal lock, reads the last seal, inserts `core.entry_seal` with `hash = sha256(coalesce(prev_hash, ''::bytea) || core.entry_canonical(entry_id))` (`NULL || x` is `NULL` in SQL, so the first seal needs the coalesce).
- Deferred triggers on one event run in name order; `draft_approve` runs `SET CONSTRAINTS ALL IMMEDIATE` after inserting the lines, so all of them fire inside its refusal block (§4.1).

`core.entry_canonical(entry_id) returns bytea`: one text built with `format()` from the entry's fields (ref, fiscal year label, date, label, piece ref, document SHA-256, reversed entry ref, draft id, template, `meta::text`, maker, checker, `validated_at` as UTC epoch microseconds) and its lines ordered by `line_no` (account, party, label, tax code, debit and credit with `to_char(…, 'FM999999999990.00')`). It is the only canonical builder; `verify_integrity` uses it too (C12-4).

"Reversed" is never stored: `exists (select 1 from core.entry r where r.reverses_entry_id = e.id)`.

### 3.10 Audit trail (append-only)

```sql
core.audit_log
  id           bigint generated always as identity pk
  at           timestamptz not null default clock_timestamp()
  user_id      uuid null                  -- null for a failed login on an unknown email
  user_email   text null
  role         text null
  session_id   uuid null
  ip           inet null                  -- first X-Forwarded-For address (set by Caddy)
  category     text not null check (category in
               ('security','admin','referential','rule','draft','ledger','period',
                'plugin','export','refusal'))
  action       text not null              -- 'login_failed', 'draft_submit', 'entry_validate', …
  object_type  text null
  object_id    text null
  before       jsonb null
  after        jsonb null
  reason       text null                  -- user's reason, or the error code + message for refusals
  prev_hash    bytea null
  hash         bytea not null
index on audit_log (at), (user_id), (action), (category), (object_type, object_id)
```

- Only `core.audit(category, action, object_type, object_id, before, after, reason)` inserts. It takes the audit lock first, so ids follow chain order, then computes `hash = sha256(coalesce(prev_hash, ''::bytea) || core.audit_canonical(row))`.
- Generic trigger `core.audit_row()` on referential, rule, user, year, period and draft tables calls it with `to_jsonb(OLD)` / `to_jsonb(NEW)` minus every `*_hash` column.
- Lock order: seal lock, then audit lock (§2).
- One action, one row (C11-1): a function that writes its own audit row (`entry_validate`, `draft_reject`, …) sets `sync.audited = on` for the transaction before touching the draft; `core.audit_row()` skips its row while that flag is set.

### 3.11 Exports (append-only)

```sql
core.export_log
  id               bigint generated always as identity pk
  at               timestamptz not null default clock_timestamp()
  user_id          uuid → core.app_user not null
  role             core.app_role not null
  kind             text not null check (kind in
                   ('trial_balance','general_ledger','journal','cpc','bilan','tva_return',
                    'aged_balance','bank_reconciliation','invoice','ledger_csv',
                    'party_data','audit_extract','security_log'))
  params           jsonb not null
  period_from, period_to   date null
  upto_seal_id     bigint null            -- last core.entry_seal id at stamp time (seal order = commit order)
  head_hash        bytea null             -- hash of the seal upto_seal_id
  copy_no          int not null default 1 -- invoices: 2+ prints "Copy"
```

The role matrix lives in `core.export_role (kind, role)` (seeded, read-only), checked by `export_log`.

### 3.12 Plugin registry

```sql
core.plugin
  code      text pk                      -- 'inbox','inv','bank','tva','rep','close','home','cmd'
  db_role   name not null unique         -- the plugin's owner role
  meta_key  text not null unique         -- the only meta key it may write
  reaction_order smallint null unique    -- position of its m_ trigger (§3.9)

core.draft_check                         -- stud 6
  code   text pk
  plugin text → core.plugin not null
  fn     regprocedure not null           -- fn(draft_id uuid, mode text) returns table(severity text, message text)
                                         -- mode: 'submit' | 'approve' | 'reverse'; severity: 'block' | 'warn'

core.close_check                         -- stud 7
  code   text pk                         -- 'bank_matched', 'tva_filed', 'checklist'
  plugin text → core.plugin not null
  fn     regprocedure not null           -- fn(period_id int) returns setof text (blocker messages)
  label  text not null
```

---

## 4. Core functions

Exposed by PostgREST as `POST /rpc/<name>` unless marked *plugin only*. All write functions are `SECURITY DEFINER` (§2).

| Function | Caller | Returns |
|---|---|---|
| `login(email, password)` | anon | `{access_token, expires_in, user}` or 401 |
| `refresh()` | anon (cookie) | `{access_token, expires_in}` or 401 |
| `logout()` | anon (cookie) or signed-in | void |
| `change_password(old, new)` | signed-in | void |
| `whoami()` | signed-in | user, role, today, demo flag |
| `user_create(email, full_name, role, temp_password)` | sysadmin | uuid |
| `user_set_role(id, role, reason)` | sysadmin | void |
| `user_set_active(id, active, reason)` | sysadmin | void |
| `user_reset_password(id, temp_password)` | sysadmin | void |
| `session_list(user_id)` / `session_revoke(id)` | sysadmin | rows / void |
| `company_update(fields jsonb)` | finance_manager | void |
| `journal_create(code, label, kind, account_no)` / `journal_update(code, label, active)` | finance_manager | void |
| `fiscal_year_open(label, starts_on, ends_on)` | finance_manager | int (first year only) |
| `tva_rate_add(code, rate, valid_from, label)` | finance_manager | int |
| `template_publish(code, label, journal, lines jsonb)` / `template_retire(code)` | finance_manager | version / void |
| `template_preview(code, params jsonb)` | accountant | lines (writes nothing) |
| `draft_from_template(code, params jsonb)` | accountant | uuid |
| `draft_regenerate(id, version, params jsonb)` | accountant (maker) | new version |
| `draft_submit(id)` | accountant (maker) | warnings |
| `draft_withdraw(id)` | accountant (maker) | void |
| `draft_discard(id, reason)` | accountant (maker; any if maker inactive) | void |
| `draft_approve(id, version)` | finance_manager | entry id |
| `draft_reject(id, version, reason)` | finance_manager | void |
| `entry_reverse(entry_id)` | accountant | reversal draft uuid |
| `period_close(period_id)` | finance_manager | void |
| `period_reopen(period_id, reason)` | finance_manager | void |
| `trial_balance(date_from, date_to, with_drafts, upto_seal)` | books readers | setof rows |
| `account_balance(account_no, date_from, date_to, upto_seal)` | books readers | row |
| `party_balance(party_id, as_of, upto_seal)` | books readers | rows per collective account |
| `verify_integrity()` | auditor, sync_ops | `(chain, ok, first_bad_id, head_id, head_hash)` |
| `chain_head()` | auditor, export callers | `(seal_id, hash)` |
| `export_log(kind, params jsonb)` | per `core.export_role` | stamp |
| `document_upload()` (raw body) / `document_file(id)` | accountant / books readers | uuid / bytes |
| `check_request()` | PostgREST pre-request | — |
| `draft_create_lines(journal, date, label, piece_ref, document_id, lines jsonb, meta jsonb)` | *plugin only* | uuid |
| `draft_set_meta(draft_id, value jsonb)` | *plugin only* (own key) | void |
| `draft_create_system(year_id)` | *plugin only* (`sync_close`) | uuid, submitted, maker = `system`; journal `AN` only, lines computed from the closed year (no lines argument), at most one live AN draft per year |

`draft_approve` in one transaction:
1. lock the draft row (`FOR UPDATE`) and its period row (`FOR SHARE`);
2. run the 10 checks of SPEC C8, in order; check 10 calls every `core.draft_check` with mode `approve` and stops on the first `block`;
3. `UPDATE core.journal_counter … SET last_number = last_number + 1 RETURNING last_number`;
4. (no invoice-date gate: the date order of sale invoices is a warning from `inv_consistency`, see Q4);
5. insert `core.entry` (with `validated_at = clock_timestamp()`), then its lines copied from the draft in order (plugin BEFORE INSERT walls fire here);
6. `SET CONSTRAINTS ALL IMMEDIATE`: `a_balance`, plugin reactions `m_*`, then `z_seal` run now (seal lock);
7. set `sync.audited`, set the draft to `posted`, `posted_entry_id`;
8. `core.audit('ledger','entry_validate', …)` with entry and lines as `after` (audit lock).

Why approve stops at the first problem while submit lists them all: submit is the maker's to-do list; approve is a gate, and its refusal row (C11) records one code.

### 4.1 Refusal recording (C11)

Sensitive functions (validate, reject, reverse, close, reopen, year close, rule changes, user and session admin, exports, TVA preparation) share one shape:

```
begin
  <checks and work>
exception when others then
  if sqlstate is one of Sync's own codes (PT4xx) then
     -- the block's savepoint has already undone the partial work
     perform core.audit('refusal', <function>, <object>, null, null, null, <code> || ' ' || <message>);
     perform set_config('response.status', <http status>, true);
     return <error body {code, message, hint}>;
  else
     raise;                                        -- bugs stay 500 and roll back
  end if;
end
```

The function returns normally, so PostgREST commits and the refusal row stays. Errors that are not Sync's (bugs) re-raise and roll back.

### 4.2 Sessions and tokens (C1)

- Access token: HS256 JWT signed in SQL (pgcrypto `hmac`), claims `{role, sub, sid, exp}`, 10 minutes. The secret lives in `core.jwt_key (id smallint pk check (id = 1), secret bytea not null)`, readable only by `sync_engine` (no grant to any other role, RLS forced). It is never a database setting: any role can read a setting with `current_setting()` and would then sign itself a token for any role. `migrate` writes the row from the Docker secret file; PostgREST reads the same file. Test `[C1-12]`: every app role reading `core.jwt_key` or any setting holding the secret → nothing.
- Refresh cookie: set with `set_config('response.headers', '[{"Set-Cookie": "__Host-sync_rt=…; HttpOnly; Secure; SameSite=Strict; Path=/; Max-Age=…"}]', true)`; read with `current_setting('request.cookies', true)::json ->> '__Host-sync_rt'`.
- `refresh()` requires header `Sync-Client: web` (`request.headers`). Grace: a token equal to `prev_refresh_hash` within 10 s of `rotated_at` gets a new access token with no rotation and no cookie; after that → revoke (`refresh_reuse`) and 401.
- Access token: built by `core.jwt_sign(claims)`; pgTAP test vectors from RFC 7515 (HS256) check it byte for byte, and an end-to-end test checks PostgREST accepts it (C1-11).
- Login lock (`core.login_guard`): two counters per failure, one for (email, IP) and one for the email alone. Lock if (email, IP) reaches 5 failures in 15 minutes, or the email alone reaches 20 (so a stranger cannot lock a user out with 5 tries from elsewhere). A lock lasts 15 minutes; attempts during it are refused without counting. On success: delete the email's rows. Every failure writes its audit row; on failure set `response.status = 401` and return `null` without raising.
- `refresh()` loads the session `FOR UPDATE`, so two concurrent refreshes run one after the other and the second takes the grace path.

`check_request()` (before every request):
1. no token → allow only `login`, `refresh`, `logout` (path from `request.path`);
2. read `request.jwt.claims`; load the session by `sid`: active (§3.2), user active, user role = claim role; else `SYNC-AUTH-03`;
3. session `must_change_password` → allow only `change_password`, `logout` (`SYNC-AUTH-05`);
4. set `application_name` to `u:<user id>` for this transaction, so Postgres log lines carry the user (P6).

---

## 5. Row security (RLS)

| Table or view | accountant | finance_manager | auditor | sysadmin |
|---|---|---|---|---|
| ledger, accounts, parties, journals, years, periods, rules, company | read | read | read | – |
| `draft_entry` / `draft_line` | read all; write own if draft/rejected | read all | read all | – |
| `document` | read; upload | read | read | – |
| plugin tables (books) | per §8 | per §8 | read | – |
| `audit_log` | – | – | read all | read `security`, `admin` |
| `export_log` | own | own | read all | own |
| `app_user` (via `user_directory`) | read | read | read | read + functions |
| `session` | – | – | – | via `session_list` |
| `party`, sub-`account` | insert, update | insert, update | – | – |
| `ops.*` | – | – | – | read (views) |

Views that must respect row security are created `with (security_invoker = true)`.

Each row of this matrix becomes `ENABLE` and `FORCE ROW LEVEL SECURITY` on the table plus one named policy per role and command, written in that table's migration. `FORCE` matters: `SECURITY DEFINER` functions run as the table owner, which otherwise bypasses every policy, so those functions check the caller with `core.me()` themselves. A catalog test checks every table in an app schema has RLS enabled and forced.

---

## 6. Core views

```
core.v_ledger_line     validated lines + entry ref, date, journal, label, party name, tax code,
                       maker, checker, is_reversed, is_reversal, entry_id, seal_id (for upto_seal)
core.v_entry           entries + totals + status ('validated' | 'reversed') + reversed_by_ref + sealed
core.v_draft           drafts + totals + difference + maker name + problems[] (core checks only)
core.draft_problems(id) one draft: core problems + every plugin draft check (mode 'submit');
                       called when a draft is opened, never per row of a list
core.v_account_tree    accounts + parent + is_postable + has_lines
core.v_security_log    audit rows in security/admin + ops permission denials + suspicious flag
core.v_period_status   periods + open drafts count + blockers from close_check
core.v_chain_status    last integrity result (from ops.job_run) — no book data; sysadmin may read
```

---

## 7. Plugin contract (the studs)

A plugin is: one owner role, one schema, its migrations, its screen. At migration time it receives exactly these grants:

| Stud | Grant |
|---|---|
| 1 Read core | SELECT on core views and on the core tables listed in its migration |
| 2 Create drafts | EXECUTE `draft_from_template`, `draft_regenerate`, `draft_create_lines`, `template_preview` |
| 3 Attach data | EXECUTE `draft_set_meta` (writes `meta -> <its meta_key>` only, C16-2) |
| 4 React | TRIGGER on `core.entry`: deferred constraint trigger AFTER INSERT named `m_<plugin>_…`; its function is SECURITY DEFINER owned by the plugin |
| 5 Refuse | TRIGGER on `core.entry_line` / `core.entry` (BEFORE INSERT) |
| 6 Check a draft | a row in `core.draft_check` |
| 7 Block a close | a row in `core.close_check` |

Drafts created through studs 2–3 are made by the calling user (`core.me()`), so the plugin cannot bypass maker-checker. `entry_reverse` builds the reversal draft, runs every draft check with mode `reverse`, and rolls the draft back if any returns `block`.

Allowed reads and calls between plugins (all others refused):

| Plugin | Reads or calls |
|---|---|
| `inbox` | `inv` (calls `inv.invoice_create`) |
| `bank` | `inv` (suggest matches with open invoices) |
| `tva` | `inv` (invoices, matches) |
| `close` | `tva`, `bank` (only through `core.close_check`); `rep` (bilan check) |
| `home` | `inv`, `tva`, `bank`, `rep` views |
| `cmd` | `inv` (open invoices), core search views |

Records of a plugin that are records follow the core walls (append-only + triggers): `inv.allocation`, `inv.invoice_number`, `bank.statement_line`, `bank.match_group`, `bank.match_member`, `bank.unmatch`, `tva.return_item`, `tva.lock`, `close.tick`, `inbox.item_event`.

---

## 8. Plugin schemas

### 8.1 `inbox` (F2)

```sql
inbox.item
  id           uuid pk default gen_random_uuid()
  document_id  uuid → core.document not null unique   -- same file twice → same item
  note         text null check (length(note) <= 500)

inbox.item_event                                      -- append-only
  id       bigint generated always as identity pk
  item_id  uuid → inbox.item not null
  kind     text not null check (kind in ('dismiss','restore'))
  reason   text null
  check (kind <> 'dismiss' or length(reason) >= 3)
```

| Function | Caller | Does |
|---|---|---|
| `add(document_id)` | accountant | item for a document uploaded through `core.document_upload` (or the existing item) |
| `dismiss(item_id, reason)` / `restore(item_id)` | accountant | event row |
| `suggest(party_id)` | accountant | `(template_code, account_no, based_on)` from the party's last 3 posted entries |
| `make_draft(item_id, template_code, params)` | accountant | `core.draft_from_template` + `meta.inbox = {item_id}` |
| `make_invoice(item_id, invoice jsonb)` | accountant | `inv.invoice_create` + `meta.inbox = {item_id}` |

View `inbox.v_item`: item + document + `state` (`dismissed` if the last event is a dismiss; else `posted` if a posted entry has `meta.inbox.item_id`; else `drafted` if a live draft has it; else `new`) + linked drafts and entries.

### 8.2 `inv` (F4)

```sql
inv.invoice
  id                 uuid pk default gen_random_uuid()
  kind               text not null check (kind in ('sale','sale_credit','purchase','purchase_credit'))
  party_id           uuid → core.party not null
  invoice_date       date not null
  due_date           date not null
  posting_date       date not null
  supplier_number    text null
  credits_invoice_id uuid → inv.invoice null
  deductible         bool not null default true
  notes              text null
  draft_id           uuid → core.draft_entry not null unique
  check (due_date between invoice_date and invoice_date + 180)   -- > 120 needs the party's sector_decree_ref (trigger)
  check ((kind in ('purchase','purchase_credit')) = (supplier_number is not null))
  check ((kind in ('sale_credit','purchase_credit')) = (credits_invoice_id is not null))
  check (kind in ('purchase','purchase_credit') or deductible)

inv.invoice_item
  invoice_id    uuid → inv.invoice not null on delete cascade
  line_no       smallint not null
  description   text not null
  quantity      numeric(12,3) not null check (quantity > 0)
  unit_price    numeric(14,2) not null check (unit_price >= 0)
  discount_pct  numeric(5,2) not null default 0 check (discount_pct between 0 and 100)
  tva_code      text not null
  account_no    text → core.account not null
  ht            numeric(14,2) generated always as
                (round(quantity * unit_price * (1 - discount_pct / 100), 2)) stored
  pk (invoice_id, line_no)

inv.tax_override                                   -- purchases only (trigger: invoice kind purchase or purchase_credit)
  invoice_id  uuid → inv.invoice on delete cascade
  tva_code    text → core.tva_code
  amount      numeric(14,2) not null check (amount >= 0)
  pk (invoice_id, tva_code)

inv.number_counter
  fiscal_year_id  int → core.fiscal_year
  series          text check (series in ('FAC','AV'))
  last_number     int not null default 0
  pk (fiscal_year_id, series)

inv.invoice_number                                 -- append-only
  invoice_id      uuid pk → inv.invoice
  series          text not null
  fiscal_year_id  int not null
  number          int not null
  entry_id        bigint → core.entry not null unique
  ref             text not null                    -- 'FAC-2025-0006'
  unique (series, fiscal_year_id, number)

inv.invoice_snapshot                               -- append-only, written with the number
  invoice_id  uuid pk → inv.invoice
  seller      jsonb not null                       -- company fields at numbering time
  customer    jsonb not null                       -- party fields at numbering time

inv.payment                                        -- append-only, written by m_10_inv
  entry_id        bigint pk → core.entry           -- the payment entry
  method          text not null check (method in
                  ('transfer','cheque','card','bill','compensation','cash'))
  reference       text null                        -- cheque no., transfer ref., bill no.
  instrument_date date null                        -- cheque or bill date, if different
  offset_doc_id   uuid → core.document null        -- signed offset agreement (compensation)
  check (method = 'cash' or reference is not null or method = 'compensation')
  check (method <> 'compensation' or offset_doc_id is not null)
  check ((method = 'cash') = (entry journal kind is 'cash'))      -- enforced by the reaction

inv.allocation                                     -- append-only (matching)
  id              bigint generated always as identity pk
  kind            text not null check (kind in ('match','unmatch'))
  debit_line_id   bigint → core.entry_line not null
  credit_line_id  bigint → core.entry_line not null
  amount          numeric(14,2) not null check (amount > 0)
  unmatches_id    bigint → inv.allocation null unique
  source          text not null check (source in ('payment','manual'))
  reason          text null
  check ((kind = 'unmatch') = (unmatches_id is not null))
  check (kind = 'match' or reason is not null)
```

Rules in triggers and functions:
- Invoice and items: UPDATE/DELETE refused unless the draft is `draft` or `rejected` (F4-3).
- Supplier number unique per party among invoices not cancelled: checked in `invoice_create`/`invoice_update` under an advisory lock on the party (F4-11).
- `inv.allocation` BEFORE INSERT (match): both lines on the same collective account and party; debit line has a debit, credit line a credit; neither in journal `AN`; neither entry reversed nor a reversal; amount ≤ what remains on each line (advisory lock on the party). Unmatch: target is an active match; same lines and amount.
- An allocation's date = the later `entry_date` of its two lines (used by "as of" queries).
- Sale numbering follows validation order. A sale or credit note whose invoice date is before the last numbered one of its series gets a warning (`inv_date_order`) at submit; it is not refused, because an invoice dated in a closed month must still post (Q4).

Studs:
- Reaction `m_inv_on_entry` (stud 4): if `meta.inv.invoice_id` and the kind is `sale`/`sale_credit` → next number from `inv.number_counter`, row in `inv.invoice_number` and `inv.invoice_snapshot` (the invoice PDF prints from the snapshot, so a later address change never alters a reissued copy); if `meta.inv.payment` → one `inv.payment` row; if `meta.inv.allocate` → `inv.allocation` rows from the entry's collective line to each planned invoice line (source `payment`); if a reversal of a purchase invoice's entry → nothing to store (status is computed).
- Draft check `inv_consistency` (block): an invoice draft's lines equal `core.engine_lines` for its items; credit note total ≤ remaining; sale needs `company_ready_for_sales()` and a professional customer's ICE; supplier number free.
- Draft check `inv_payment_evidence` (block): a payment draft on a bank journal needs a non-cash method and its reference; `compensation` needs the signed agreement attached; `cash` only on a cash journal.
- Draft check `inv_cash_limit` (warn): cash payments to one supplier over the day/month limits (reads `tva.cash_limit`).
- Draft check `inv_reverse` (block, mode `reverse`): target entry belongs to a `sale` or `sale_credit`; or any of its lines is in an active match.

| Function | Caller | Does |
|---|---|---|
| `invoice_create(invoice jsonb)` | accountant | invoice + items + draft (engine) |
| `invoice_update(id, draft_version, invoice jsonb)` | accountant (maker) | replace items, `core.draft_regenerate` |
| `credit_note_create(invoice_id, items jsonb)` | accountant | credit note + draft |
| `payment_draft(party_id, allocate jsonb, method, reference, instrument_date, offset_doc_id, date, journal)` | accountant | `CUST_PAY`/`SUPP_PAY` (or cash) draft + `meta.inv.allocate`, `meta.inv.payment` |
| `payment_evidence_add(entry_id, method, reference, instrument_date, offset_doc_id)` | accountant | `inv.payment` row for a hand-posted payment |
| `allocate(debit_line_id, credit_line_id, amount)` | accountant | match row |
| `unmatch(allocation_id, reason)` | accountant | unmatch row |
| `aged_balance(as_of, side, upto_seal)` | books readers | rows per party and bucket |
| `party_history(party_id)` | books readers | invoices, payments, open amount, days to pay |

Views:
```
inv.v_allocation_active  match rows with no unmatch row
inv.v_invoice            invoice + number + ht / tva / ttc (from draft or entry lines) + open amount
                         + status (draft | submitted | rejected | discarded | open | partly_paid |
                           paid | overdue | credited | cancelled) + days_late
inv.v_open_item          lifetime lines on collective accounts, excluding journal AN, reversed entries
                         and reversals; + matched amount, open amount, due date (invoice's, else
                         entry date + party terms)
```

### 8.3 `bank` (F5)

```sql
bank.account
  account_no    text pk → core.account            -- 5141 or a sub-account of it
  journal_code  text → core.journal not null unique
  bank_name     text not null
  rib           char(24) not null check (rib ~ '^[0-9]{24}$' and bank.rib_key_ok(rib))
  check (account_no like '5141%')                  -- + trigger: core.is_postable(account_no)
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
  id    bigint generated always as identity pk
  note  text null

bank.match_member                                  -- append-only
  group_id           bigint → bank.match_group not null
  statement_line_id  bigint → bank.statement_line null
  entry_line_id      bigint → core.entry_line null
  check ((statement_line_id is null) <> (entry_line_id is null))

bank.unmatch                                       -- append-only
  group_id  bigint pk → bank.match_group
  reason    text not null

bank.rule
  id            serial pk
  pattern       text not null                     -- case-insensitive substring of the label
  template_code text not null
  account_no    text → core.account null          -- for the template's param
  priority      int not null default 100
  active        bool not null default true
```

- `bank.rib_key_ok(rib)`: key = 97 − ((first 22 digits × 100) mod 97), as the last 2 digits.
- `statement_import` checks: opening + Σ lines = closing; opening = previous statement's closing (unless first); dates inside `date_from..date_to`; profile belongs to the account.
- `match(statement_line_ids[], entry_line_ids[], note)` under an advisory lock on the account: lines belong to this account (statement lines not voided; entry lines on `account_no`); none in an active group; Σ statement amounts = Σ (debit − credit) of entry lines. A group with no statement line must be an entry and its reversal, summing 0.
- Reaction `m_bank_on_entry` (stud 4): `meta.bank.statement_line_id` → group with that line and the entry's line on the bank account.
- Draft check `bank_reverse` (block, mode `reverse`): a line of the target entry is in an active group.
- Close check `bank_matched` (F5-8).

| Function | Caller | Does |
|---|---|---|
| `statement_import(account_no, profile_id, filename, sha256, opening, closing, lines jsonb)` | accountant | statement + lines; at most 1 000 lines per call (fits the 256 KB body); a longer statement is imported as consecutive statements by date range |
| `statement_void(id, reason)` | accountant | sets the void columns (refused if any line matched) |
| `match(...)` / `unmatch(group_id, reason)` | accountant | group rows / unmatch row |
| `suggest(statement_line_id)` | accountant | candidate ledger lines and rule |
| `draft_from_line(statement_line_id, template_code, params)` | accountant | draft + `meta.bank` |
| `reconciliation(account_no, as_of, upto_seal)` | books readers | balances, unmatched both sides, equation |

### 8.4 `tva` (F6)

```sql
tva.setting                                        -- append-only
  valid_from   date pk check (extract(day from valid_from) = 1)
  regime       text not null check (regime in ('encaissements','debits'))
  periodicity  text not null check (periodicity in ('monthly','quarterly'))
  option_declared_on date null                     -- date the débits option was declared to the DGI
  check (regime = 'encaissements' or option_declared_on is not null)

tva.deadline_rule                                  -- append-only
  valid_from    date pk
  months_after  smallint not null default 1
  day_of_month  smallint null                      -- null = last day of that month

tva.cash_limit                                     -- append-only, CGI art. 106-II
  valid_from  date pk
  per_day     numeric(14,2) not null               -- 5 000,00 TTC per supplier
  per_month   numeric(14,2) not null               -- 50 000,00 TTC per supplier
  over_limit  text not null default 'whole' check (over_limit in ('whole','excess'))
                                                   -- whole: all TVA of an over-limit payment is lost
                                                   -- excess: only the share above the limit (§15 of SPEC)

tva.nondeductible_prefix                           -- CGI art. 106-I exclusions, data
  account_prefix  text pk                          -- e.g. 6143 (missions, réceptions)
  valid_from      date not null
  label           text not null

tva.account_role
  account_no  text pk → core.account
  role        text not null check (role in
              ('collected','deductible_goods','deductible_assets','due','credit'))

tva.return
  id                  uuid pk default gen_random_uuid()
  period_from         date not null
  period_to           date not null
  draft_id            uuid → core.draft_entry not null unique   -- the settlement draft

tva.return_item                                    -- append-only, written at validation
  id             bigint generated always as identity pk
  return_id      uuid → tva.return not null
  source         text not null check (source in ('line','allocation'))
  entry_line_id  bigint → core.entry_line null
  allocation_id  bigint → inv.allocation null
  section        text not null check (section in
                 ('collected','exempt_with_deduction','exempt_without_deduction','export',
                  'suspension','deductible_goods','deductible_assets'))
                 -- out_of_scope codes make no item
  tax_code       text not null
  item_date      date not null
  base           numeric(14,2) not null
  tax            numeric(14,2) not null
  refused_tax    numeric(14,2) not null default 0  -- over the cash limit
  late           bool not null default false
  check ((source = 'line') = (entry_line_id is not null and allocation_id is null))
unique index on (entry_line_id, section) where entry_line_id is not null
unique index on (allocation_id, section, tax_code) where allocation_id is not null

tva.lock                                           -- append-only
  return_id    uuid pk → tva.return
  period_from  date not null
  period_to    date not null

tva.filing                                         -- append-only: the return as filed with the DGI
  return_id    uuid pk → tva.return
  filed_on     date not null
  receipt_ref  text not null                       -- SIMPL acknowledgement number
  check (filed_on <= core.today())
```

How items are found (`tva.candidates(period_to)`, never stored before validation):
- `line` items: tax lines and base lines (by `tax_code`) of validated entries with no collective account line — always; and, under `débits`, of every validated entry; minus lines already in a validated return.
- Advances: 4421 lines with a `tax_code` in bank or cash journals are items at the entry date, in both regimes: `tax = amount − round(amount / (1 + rate), 2)`, `base = amount − tax`. Applying the advance (`ADVANCE_APPLY`, journal `OD`) is not a payment, so its match to the invoice is not an item; later bank payments on the invoice are, pro-rata as usual. Advance tax + payment tax = invoice tax.
- `allocation` items: active and unmatch rows of `inv.allocation` whose credit side (sales) or debit side (purchases) is a payment line (an entry in a bank or cash journal); pro-rata per code from the invoice entry, net of credit notes matched to it; sign by direction; minus allocations already itemised.
- Invoices whose tax was declared under one regime are skipped by the other (F6-16).
- `payment_evidence_add(entry_id, method, reference, instrument_date, offset_doc_id)` (accountant): adds the `inv.payment` row for a validated payment entry that has none (posted by hand); same checks as the draft check, audited (category `plugin`), refused if a row exists (append-only: a wrong record is not edited).
- Payment method: an allocation's payment is cash when its `inv.payment.method` is `cash`; only those count toward the 106-II limits. A deductible item whose payment has no `inv.payment` row (a payment posted by hand) is listed as `no_evidence` and not counted until a payment record is added.
- Cash limit: per supplier and day/month; when exceeded, the payment's deductible tax moves to `refused_tax` whole or only above the limit, per `tva.cash_limit.over_limit`.
- Deductible items more than 12 months after their payment month: `expired`, returned but not counted.

Settlement draft (`draft_create_lines`, journal `OD`, dated `period_to`):
```
D 4455   collected          (C if negative)
C 34552  deductible goods
C 34551  deductible assets
C 3456   credit carried in
C 4456   due                 — or —   D 3456 new credit
```

Studs:
- Reaction `m_tva_on_entry` (stud 4): `meta.tva.return_id` on a settlement → recompute candidates, insert `tva.return_item` rows, compare totals with the entry's lines (`SYNC-TVA-03` if different), insert `tva.lock`.
- BEFORE INSERT on `core.entry_line` (`tva_lock_wall`): line on a `collected` or `deductible_*` account, or with a `tax_code`, and the entry date inside a `tva.lock` range → `SYNC-TVA-01`. The settlement's own lines are inserted before its reaction writes the lock, so they pass. Accounts 4456 and 3456 are not walled.
- Race: the wall takes the advisory lock `tva` in shared mode, the reaction in exclusive mode. An entry validated at the same moment either commits first (then the reaction sees it and refuses with `SYNC-TVA-03`) or waits and meets the lock (`SYNC-TVA-01`).
- Draft check `tva_codes` (block): a line on a `collected`/`deductible_*` account without `tax_code` (settlement drafts excepted).
- Draft check `tva_locked` (block, submit and approve): a line the `tva_lock_wall` would refuse, so the maker learns it at submit, not at validation.
- `tva.first_unlocked_day()`: the day after the last locked TVA range; used with the first open period for an invoice's default posting date.
- Close check `tva_filed` (F6-13): the return covering the TVA month that ends on the period's last day is validated (locked). Filing is tracked apart (status `filed`, `late`), so a month can close a few days after its end without waiting for the filing deadline. A period that does not end on a month's last day (a year's stub) has no check.

| Function | Caller | Does |
|---|---|---|
| `setting_add(valid_from, regime, periodicity)` | finance_manager | row (future month start; periodicity only at a year start; `quarterly` refused when last year's taxable sales ≥ 1 000 000 MAD, `SYNC-TVA-06`) |
| `deadline_rule_add(...)` / `cash_limit_add(...)` | finance_manager | row |
| `prepare(period_from, period_to)` | accountant | return + settlement draft; refused while `period_to ≥ today` (the period must be over); lists payments with an open amount on 3421/4411/4481 dated in the period as warnings (`unmatched_payments`) |
| `refresh(return_id)` | accountant (maker) | rebuild the draft lines |
| `payment_draft(return_id, journal)` | accountant | `TVA_PAY` draft + `meta.tva` |
| `nonded_draft(return_id, account_no)` | accountant | `TVA_NONDED` draft for refused tax |
| `record_filing(return_id, filed_on, receipt_ref)` | accountant | `tva.filing` row (return validated first) |
| `nondeductible_prefix_add(...)` | finance_manager | row |

Views: `tva.v_releve_deductions` (art. 112: per deductible item, supplier name, IF, ICE, invoice number and date, description of the goods, works or services (from the invoice items, or the entry label), HT, TVA, rate, payment method, reference and date; exported with the return), `tva.v_return` (figures by section and code, credit in, due or credit out, status `preparing | submitted | validated | filed | paid`, deadline, late = not filed or not paid by the deadline), `tva.v_item` (drill-down to entry, invoice, allocation), `tva.v_next_deadline`.

### 8.5 `rep` (F7)

```sql
rep.layout
  code        text not null check (code in ('cpc','bilan_actif','bilan_passif'))
  version     int  not null
  valid_from  date not null
  pk (code, version)

rep.layout_line
  layout_code, layout_version, line_code text
  label        text not null                       -- official French
  parent_code  text null
  sort_order   int not null
  kind         text not null check (kind in ('heading','rubric','total'))
  formula      text null                           -- totals: '+A +B -C' over line codes
  pk (layout_code, layout_version, line_code)

rep.layout_map
  layout_code, layout_version
  account_prefix  text not null
  line_code       text not null
  column_kind     text not null default 'net' check (column_kind in ('gross','amort','net'))
  sign_rule       text not null default 'any' check (sign_rule in ('any','debit','credit','by_party'))
  alt_line_code   text null                        -- where an opposite-sign balance goes
  pk (layout_code, layout_version, account_prefix, column_kind)
```

Seeded by migration from the CGNC model layouts (normal model). The app has no write grant on them (§12 X9 of SPEC).

| Function | Caller | Returns |
|---|---|---|
| `trial_balance(year_id, date_from, date_to, level, with_drafts, upto_seal)` | books readers | rows + totals |
| `general_ledger(account_from, account_to, date_from, date_to, upto_seal)` | books readers | lines + running balance |
| `journal_report(journal, date_from, date_to, upto_seal)` | books readers | entries in number order |
| `cpc(year_id, upto_seal)` | books readers | lines, N and N−1 |
| `bilan(year_id, as_of, upto_seal)` | books readers | lines (gross, amort, net), N and N−1, balanced flag |
| `mapping_gaps(year_id)` | books readers | accounts with a balance and no rubric |

All take `with_drafts` only for screens; `export_log` refuses any parameter set with drafts.

### 8.6 `close` (F8)

```sql
close.checklist_item
  code    text pk
  label   text not null
  scope   text not null check (scope in ('month','year'))
  active  bool not null default true

close.tick                                          -- append-only
  id              bigint generated always as identity pk
  item_code       text → close.checklist_item not null
  period_id       int → core.period null
  fiscal_year_id  int → core.fiscal_year null
  state           bool not null
  note            text null
  check ((period_id is null) <> (fiscal_year_id is null))
```

- Close check `checklist`: every active month item's latest tick for the period is `true`.
- `year_close(year_id)` (finance_manager), one transaction: preconditions (F8); `core.fiscal_year` → closed; next year + periods; `core.draft_create_system` builds and submits the AN draft (lines from `rep.trial_balance` closing balances of classes 1–5: one line per account, except collective accounts, which get one line per party instead and none for the account itself; result on 1181).
- `an_rebuild(year_id)` (finance_manager): discards a rejected AN draft and builds it again.
- Close check `an_posted`: the first month of a year opened by `year_close` needs its AN entry posted.

Views: `close.v_month_track(period_id)` (each core blocker, plugin blocker and checklist item with state and a link), `close.v_year_track(year_id)`.

### 8.7 `home` (F9)

Functions only, `SECURITY INVOKER` (the caller's rights apply):
- `kpis(as_of)`: revenue, expenses, result (month, YTD, previous month, same month N−1), cash, receivables, payables, overdue count and amount.
- `cash_projection(as_of)`: 4 rows (week, inflow, outflow, ending cash, negative flag).
- `todo()`: per role.
- `auditor_summary()`, `admin_summary()` (the latter reads only `core.v_security_log`, `core.v_chain_status`, `ops.v_job_last`).

### 8.8 `cmd` (F10)

```sql
cmd.word
  word      text pk                                  -- 'paid', 'payé', 'received', 'reçu', …
  lang      text not null check (lang in ('en','fr'))
  action    text not null check (action in ('supplier_payment','customer_payment','bank_fee','sale_invoice'))
```

- The command text is parsed in the browser (`web/src/plugins/cmd/`, deterministic, unit-tested with Vitest); the words come from `cmd.word`.
- `propose(action, party_text, amount, date, cash)` (`SECURITY INVOKER`) → `{template, party_candidates[], amount, date, cash, match_invoice}`. Re-checks the amount (G2), finds parties by trigram similarity (`pg_trgm`). Writes nothing.
- `search(text)` (`SECURITY INVOKER`) → entries, invoices, parties, accounts, screens the caller can read.

---

## 9. `ops` schema (P6)

```sql
ops.tech_log                                        -- purged after 90 days by ops.purge()
  id           bigint generated always as identity pk
  at           timestamptz not null
  source       text not null check (source in ('caddy','postgres','jobs'))
  level        text not null
  message      text not null check (length(message) <= 2000)
  http_method  text null
  http_path    text null                            -- query string removed at ingest
  http_status  smallint null
  duration_ms  int null
  user_id      uuid null                            -- from application_name 'u:<uuid>'
  ip           inet null
  sqlstate     text null
  db_role      text null
index on tech_log (at), (source, level)

ops.log_cursor
  file    text pk
  inode   bigint not null
  offset  bigint not null

ops.job_run
  id           bigint generated always as identity pk
  job          text not null check (job in ('backup','restore_test','integrity','log_ingest','purge'))
  started_at   timestamptz not null
  finished_at  timestamptz null
  status       text not null check (status in ('running','ok','failed'))
  detail       jsonb not null default '{}'          -- sizes, counts, chain heads; never book data
```

- `sync_ops`: INSERT on `tech_log`, `job_run`; UPDATE on `log_cursor` and `job_run.finished_at, status, detail`; EXECUTE `ops.purge()` (deletes `tech_log` rows older than 90 days and revoked or expired sessions older than 90 days, and `core.login_guard` rows whose window and lock both ended more than 1 day ago; nothing else).
- `sysadmin`: SELECT on `ops.v_tech_log`, `ops.v_job_last`.
- Integrity job: stores both chain heads in `job_run.detail`; the next run also checks that each previous head's id still holds the same hash, and fails if not.

---

## 10. Error codes

Raised with `RAISE EXCEPTION USING ERRCODE = 'PT4xx', MESSAGE = '<plain sentence>', HINT = '<code>'` so PostgREST returns HTTP 4xx and the UI shows `message` (G6). Sensitive functions return the same body through §4.1.

Core

| Code | HTTP | Meaning |
|---|---|---|
| SYNC-AUTH-01 | 401 | Email or password is wrong |
| SYNC-AUTH-02 | 401 | Locked after failed attempts, until hh:mm |
| SYNC-AUTH-03 | 401 | Session ended, sign in again |
| SYNC-AUTH-04 | 401 | Refresh refused (expired, idle, reused) |
| SYNC-AUTH-05 | 403 | Change your password first |
| SYNC-AUTH-06 | 422 | Password must be 12 to 72 bytes and differ from the email |
| SYNC-PERM-01 | 403 | Not allowed for your role |
| SYNC-PERM-02 | 403 | You wrote this draft; someone else must validate it |
| SYNC-ECR-00 | 403 | Validated records can't change; use a reversal |
| SYNC-ECR-01 | 422 | Debit and credit differ by x |
| SYNC-ECR-02 | 422 | An entry needs at least two lines |
| SYNC-ECR-03 | 422 | Account x can't take entries (inactive or has sub-accounts) |
| SYNC-ECR-04 | 422 | Account x needs a customer or supplier |
| SYNC-ECR-05 | 422 | Add the piece reference |
| SYNC-ECR-06 | 409 | Month x is closed; date it in y |
| SYNC-ECR-07 | 409 | No open fiscal year for this date |
| SYNC-ECR-08 | 422 | Date is after today |
| SYNC-ECR-09 | 409 | This draft changed since you opened it; reload it |
| SYNC-ECR-10 | 409 | Wrong state for this action (e.g. already validated) |
| SYNC-ECR-11 | 409 | Already reversed, or a reversal is pending |
| SYNC-ECR-12 | 422 | Reversals and opening entries can't be reversed |
| SYNC-ECR-13 | 422 | A bank or cash entry must use the journal's account x |
| SYNC-ECR-14 | 422 | At most 500 lines per entry |
| SYNC-ECR-15 | 409 | Blocked by: … (plugin checks) |
| SYNC-REF-01 | 422 | Account number must be 4–8 digits, classes 1–8 |
| SYNC-REF-02 | 409 | Already exists |
| SYNC-REF-03 | 422 | ICE must be 15 digits for a professional party |
| SYNC-REF-04 | 409 | Account still has a balance of x, or is in use by y |
| SYNC-REF-05 | 409 | Party still has a balance of x |
| SYNC-REF-06 | 422 | Payment terms must be 0 to 120 days, or up to 180 with a sector decree |
| SYNC-REF-09 | 422 | ICE key is wrong |
| SYNC-REF-07 | 409 | Fiscal years must follow each other without gap |
| SYNC-REF-08 | 409 | Demo date only in demo mode |
| SYNC-RULE-01 | 422 | No TVA rate x on date y |
| SYNC-RULE-02 | 422 | Account x not allowed here (expects y…) |
| SYNC-RULE-03 | 409 | A new rate can't start inside a closed month |
| SYNC-RULE-04 | 422 | Template doesn't balance |
| SYNC-RULE-05 | 422 | Printed TVA x differs from computed y by more than z |
| SYNC-PER-01 | 409 | Drafts still dated in this month: … |
| SYNC-PER-02 | 409 | Close earlier months first |
| SYNC-PER-03 | 409 | Only the latest closed month can reopen |
| SYNC-PER-04 | 422 | A reason is required |
| SYNC-PER-05 | 409 | Blocked by: … (plugin close checks) |
| SYNC-PER-06 | 409 | This month has not ended yet |
| SYNC-USR-01 | 409 | You can't change your own role or deactivate yourself |
| SYNC-USR-02 | 409 | At least one active sysadmin is required |
| SYNC-USR-03 | 409 | The system user can't be changed |
| SYNC-DOC-01 | 422 | Only PDF, JPEG or PNG files |
| SYNC-DOC-02 | 413 | Files up to 5 MB |
| SYNC-EXP-01 | 403 | Your role can't export this |
| SYNC-EXP-02 | 422 | Exports use official figures only (no drafts) |
| SYNC-EXP-03 | 422 | Too many lines for PDF; use Excel or CSV |

Plugins

| Code | HTTP | Meaning |
|---|---|---|
| SYNC-INB-01 | 422 | A reason is required to dismiss |
| SYNC-INV-01 | 409 | This invoice can't change once submitted |
| SYNC-INV-02 | 409 | Supplier number x already booked for this supplier |
| SYNC-INV-03 | 422 | Credit note exceeds what remains to credit (x) |
| SYNC-INV-04 | 409 | An issued invoice is cancelled by a credit note, not a reversal |
| SYNC-INV-05 | 409 | Lines were edited by hand; regenerate them from the invoice |
| SYNC-INV-06 | 422 | Company profile is missing x |
| SYNC-INV-07 | 422 | Customer x needs an ICE |
| SYNC-INV-08 | 422 | Lines must belong to the same party and account |
| SYNC-INV-09 | 422 | Amount is more than what remains to match (x) |
| SYNC-INV-10 | 409 | Line is matched (allocation x); unmatch it first |
| SYNC-INV-11 | 422 | Invoice total must be above 0 |
| SYNC-BNK-01 | 422 | RIB key is wrong |
| SYNC-BNK-02 | 422 | Opening + lines ≠ closing (difference x) |
| SYNC-BNK-03 | 409 | Statement dates overlap statement x |
| SYNC-BNK-04 | 409 | Opening differs from the previous closing by x |
| SYNC-BNK-05 | 422 | Group doesn't balance (difference x) |
| SYNC-BNK-06 | 409 | Line already matched in group x |
| SYNC-BNK-07 | 409 | Statement has matched lines; unmatch them first |
| SYNC-TVA-01 | 409 | TVA for period x is filed; date it in the current period |
| SYNC-TVA-02 | 422 | TVA line needs a TVA code |
| SYNC-TVA-03 | 409 | TVA figures changed since prepared; refresh the return |
| SYNC-TVA-04 | 409 | A return for this period already exists (x) |
| SYNC-TVA-05 | 422 | Setting changes apply from a future month start (periodicity: a year start) |
| SYNC-TVA-06 | 422 | Sales reached 1 000 000 MAD last year: returns must be monthly |
| SYNC-TVA-07 | 409 | Record the filing first (date and receipt) |
| SYNC-REP-01 | 422 | One fiscal year at a time |
| SYNC-REP-02 | 409 | Bilan doesn't balance; see the unmapped accounts |
| SYNC-CLO-01 | 409 | Year can't close: … |
| SYNC-CLO-02 | 409 | Opening entries are not posted yet |
| SYNC-CMD-01 | 422 | Couldn't read the amount (both comma and dot?) |

---

## 11. Seed and demo data

Seed (migrations, always loaded)
- CGNC subset, classes 1–7: every account the templates, layouts, demo and statements need, plus the main 4-digit accounts of each class, with official French labels (check sub-account labels against the official list when writing the migration). Includes 1181, 3455, 3456, 34551, 34552, 4421, 4455, 4456, 4481, 6147. `needs_party` on 3421, 4411, 4421 and 4481.
- Journals; TVA codes and rates (`valid_from 2020-01-01`, plus the LF 2024–2026 steps for the seeded codes that changed); templates (§3.6); `system` user; `core.plugin`, `core.export_role`; TVA account roles, default deadline rule, cash limits (5 000 / 50 000 from 2020-01-01, `over_limit = whole`); non-deductible prefixes (CGI 106-I); CPC and bilan layouts; command words; default checklist items.

Fictional names (no real brands in the repo)

| Mockup | Demo |
|---|---|
| Marjane | Al Baraka Market |
| ONEE | Énergie du Souss |
| Acme, Atlas Trading, Hôtel Medina, Imprimerie Nour | kept (generic) |

Scenario `june` (default) — matches the mockup
- Company "Sync Demo SARL", demo mode, `demo_today = 2025-06-29`, full profile (fictional ICE, IF, RC).
- Users: Salma (accountant), Kenza (finance manager), Omar (auditor), Ilyas (sysadmin). Demo passwords in README; `must_change_password = false` for them only.
- TVA settings from 2025-01-01: `encaissements`, monthly.
- Fiscal year 2025 open; January–May closed (every close check met: bank statements imported and matched, TVA returns validated and paid, checklist ticked); June open.
- Opening entry `AN` on 1 January, then January–May activity, so that balances on 31 May equal the mockup's opening figures (CGNC): 2340 60 000 · 3111 14 000 · 3421 16 200 (Acme 7 200, Atlas Trading 4 800, Hôtel Medina 4 200) · 5141 31 000 · 5161 2 000 · 1111 −100 000 · 4411 −23 200. May tuned to give the mockup's comparisons (result ≈ 30 670, TVA due ≈ 6 930).
- June: the mockup's validated entries, invoices, payments and bank lines; inbox documents (fictional PDFs generated for the demo); 3 drafts (Énergie du Souss electricity, Acme sale invoice, Imprimerie Nour without piece ref).
- One locked-out sign-in attempt on Kenza's email for demo step 1.
- Everything made by Salma and validated by Kenza through the real functions.

Demo loader (how it acts as a user)
- `load.sh` connects as `authenticator`, the same login PostgREST uses, never as an owner.
- For each step it calls `login(email, password)` for the demo user, then, in the same transaction as the step, sets `request.jwt.claims` from the returned token's claims and `SET LOCAL ROLE` to the token's role, then calls `core.check_request()`. Every function then sees the user through `core.me()` exactly as it would through the API.
- The only extra power is `core.demo_set_today(date)`, owned by `sync_owner`, callable by the loader's separate `migrate`-time connection, and refused unless the company is in demo mode (C5).
- Test `[C14-3]`: the demo data has no row whose maker or checker is not a demo user, and no session-less write appears in the audit trail.

Scenario `yearend` — demo step 9
- Same company; January–November closed; December with its last entries posted, its TVA return validated, no drafts, year checklist ready except one item; `demo_today = 2026-01-05` (the AN entry dated 01/01/2026 is then not in the future).

---

## 12. Files and run order

```
compose.yaml              db, api, web, jobs, migrate (images pinned by digest)
.env.example              names only; secrets are files under secrets/ (git-ignored)
Makefile                  reset, demo, test, e2e, backup, restore, restore-test, psql, logs
caddy/
  Dockerfile              Caddy built with the rate-limit module (pinned)
  Caddyfile               P1
jobs/
  Dockerfile              postgres client, dbmate, cron
  crontab, backup.sh, restore_test.sh, integrity.sh, ingest_logs.sh, purge.sh
db/
  migrations/             <timestamp>_<name>.sql, in this order:
    roles_extensions      roles, pgcrypto, btree_gist, pg_trgm
    core_tables · core_walls · core_functions · core_views · ops
    ref_cgnc · ref_rules · ref_layouts · ref_words · ref_checklist
    inbox · inv · bank · tva · rep · close · home · cmd
  schema.sql              dumped after migrate, committed, checked in CI
  demo/
    load.sh               runs <scenario>.sql as the demo users (see §11, Demo loader)
    june.sql, yearend.sql, documents/
  tests/                  pgTAP, one file per feature: c01_auth.sql … c16_studs.sql,
                          f02_inbox.sql … f11_exports.sql, p03_migrations.sql …
web/
  src/core/               shell, auth, number and date inputs, export builders
  src/plugins/<name>/     one folder per plugin, mirroring the schemas
e2e/                      demo-step-1.spec.ts … demo-step-9.spec.ts, roles.spec.ts
scripts/trace.sh          SPEC ids ↔ test names (P4-1)
.github/workflows/ci.yml  P4
docs/                     SPEC.md, DATA-MODEL.md, PRIVACY.md, DECISIONS.md, MANUAL.md (to write), design/ (to write)
```

PostgREST settings: `db-schemas = core,inbox,inv,bank,tva,rep,close,home,cmd,ops`, `db-anon-role = anon`, `db-pre-request = core.check_request`, `db-max-rows = 5000`, `openapi-mode = follow-privileges`, `db-plan-enabled = false`, `jwt-secret` from the secret file.

Postgres settings: `password_encryption = scram-sha-256`, `logging_collector = on`, `log_destination = jsonlog`, `log_directory` on the shared `logs` volume, `log_min_error_statement = panic` (no statement text), `log_parameter_max_length_on_error = 0`, `log_connections = on`, `shared_buffers = 512MB`.

Run order: `migrate` applies every migration on a fresh volume, then `api` and `web` start; `make demo SCENARIO=june` loads data; `jobs` starts its schedule.
