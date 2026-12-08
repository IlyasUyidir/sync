# Sync — Architecture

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
4. **Lego plate.** Each plugin is a schema owned by its own role; grants allow only the studs (`docs/build/PLUGINS.md`).
