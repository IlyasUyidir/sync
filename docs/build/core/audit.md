# Audit trail and hash chains

Touches: `core/auth.md`, `core/read-models.md`, `platform/services.md`, `platform/operations.md`, `core/ledger.md`

SQL: `core_audit`, `core_integrity`, `core_integrity_caller`

## C11 Audit trail

- C11.1: One `core.audit_log` row per sensitive action: time, user, role, session, IP, action, object, before, after, reason.
- C11.2: Audited actions: sign-in events (C1.43); user and session changes; account, party, journal, company, rate, template, TVA setting, bank rule, checklist changes; draft create, edit, submit, withdraw, reject, discard; validate; reversal request; fiscal year open and close; period close and reopen; plugin actions (matching, statement import and void, TVA preparation, inbox dismiss and restore); exports; refusals.
- C11.3: Only `core.audit(category, action, object_type, object_id, before, after, reason)` inserts audit rows.
- C11.4: The generic trigger `core.audit_row()` on referential, rule, user, fiscal year, period tables and on `core.draft_entry` calls `core.audit` with `to_jsonb(OLD)` and `to_jsonb(NEW)` minus every `*_hash` column. Draft lines are recorded in `core.draft_json` (header and lines) inside the audit rows of draft creation, saving, regeneration and submit.
- C11.5: One action writes one row: a function that writes its own audit row sets `sync.audited = on` for the transaction before touching the draft, and `core.audit_row()` skips while it is set.
- C11.6: Password and token hashes never appear in `before` or `after`: every key ending in `_hash` is removed at any depth, by `core.strip_hash`.
- C11.7: `user_id` is null only for a failed sign-in on an unknown email; `user_email` then holds the email typed.
- C11.8: `ip` = the first `X-Forwarded-For` address, set by Caddy (P1.6).
- C11.9: `reason` holds the user's reason, or the error code and message for a refusal.
- C11.10: `core.audit_log` is append-only and chained (C12).
- C11.11: Read access: R.15, R.36. The auditor filters by user, date, category, action, object.
- C11.12: Sensitive functions: validate, reject, reverse, period close, period reopen, year close, rule changes, user and session admin, exports, TVA preparation.
- C11.13: A sensitive function refused by a business rule writes one `refusal` row (function, object, code and message), undoes its own work, returns the error body `{code, message, hint}` with the code's HTTP status, and returns normally so the row commits.
- C11.14: Refusal shape: `begin <checks and work> exception when others then` if `sqlstate` is a Sync code (`PT4xx`): `core.audit('refusal', …)`, `set_config('response.status', <status>, true)`, return the error body; else `raise`.
- C11.15: Errors that are not Sync codes re-raise, roll back and stay HTTP 500.
- C11.16: Calls by roles without the EXECUTE grant are stopped by PostgreSQL; they appear in the technical logs (P6) and the security log (C2.8).
- C11.17: Field errors while editing a draft are not refusals and are not recorded.
- C11.18: Every refusal row stays; flooding is capped by the edge rate limits (P1.11).

## C12 Integrity check (hash chains)

- C12.1: Two chains: one `core.entry_seal` row per ledger entry; one link per `core.audit_log` row.
- C12.2: Link hash = `sha256(coalesce(prev_hash, ''::bytea) || <canonical content>)`. GUARD: keep the coalesce; `NULL || x` is NULL in SQL.
- C12.3: `prev_hash` is null only for the first seal and the first audit row.
- C12.4: The seal is written by deferred constraint trigger `z_seal` on `AFTER INSERT ON core.entry`, after all the entry's lines exist and after `a_balance`; it runs last by name order.
- C12.5: `z_seal` takes the seal lock, reads the last seal and inserts `core.entry_seal` with its hash per C12.2 over `core.entry_canonical(entry_id)`.
- C12.6: `core.entry_canonical(entry_id) returns bytea`: one text built with `format()` from ref, fiscal year label, date, label, piece ref, document SHA-256, reversed entry ref, draft id, template, `meta::text`, maker, checker, `validated_at` as UTC epoch microseconds, then the lines ordered by `line_no` (account, party, label, tax code, debit and credit as `to_char(…, 'FM999999999990.00')`).
- C12.7: `core.entry_canonical` and `core.audit_canonical` are the only canonical builders; the writer and `core.verify_integrity` both use them; their output never depends on session settings.
- C12.8: `core.audit` takes the audit lock first, so audit ids follow chain order, then writes the hash per C12.2 over `core.audit_canonical(row)`.
- C12.9: Chain writes are serialised by transaction-level advisory locks (`pg_advisory_xact_lock`).
- C12.10: Lock order: seal, then audit; no function takes the seal lock while holding the audit lock; a lint test greps the functions for the order. GUARD: validation seals then audits; one fixed order means no deadlock. A plugin reaction (`m_*`, C16.5) writes no audit row: it runs before `z_seal`.
- C12.11: Gaps are found by broken `prev_hash` links, never by id order (a rolled-back validation skips an id).
- C12.12: Chain head = last seal id and its hash; `core.chain_head()` returns `(seal_id, hash)`.
- C12.13: The chain head is printed on every export stamp (C15) and in every backup manifest (P5).
- C12.14: `core.verify_integrity()` returns `(chain, ok, first_bad_id, head_id, head_hash)` per chain.
- C12.15: The auditor runs the check on demand; the sysadmin sees only ok/broken and the time, through `core.v_chain_status`, which reads the last nightly check in `ops.job_run`; it is created by the `ops` migration, like `core.v_security_log` (C2.8). The sysadmin has no grant on `core.chain_head()`.
- C12.16: The nightly integrity job stores both chain heads in `ops.job_run.detail`; the next run checks each previous head's id still holds the same hash, and fails if not.
- C12.17: `core.verify_integrity()`: caller `auditor`; `sync_ops` alone without a token (`SYNC-AUTH-03`). `core.chain_head()`: caller `auditor` and every export caller.
- C12.18: A sealed entry takes no new line: trigger `z_sealed` on `core.entry_line`, last of its BEFORE INSERT triggers (`SYNC-ECR-00`).
- C12.19: `prev_hash` is unique on `core.entry_seal` and on `core.audit_log` (nulls not distinct): a chain never forks, whatever a transaction's isolation level.

## Tests

- [C11-1] each action in C11.2 produces exactly one row with the right before/after (validation included: no second row from the draft's status change).
- [C11-2] UPDATE or DELETE on the audit table → refused.
- [C11-3] the Auditor sees all rows; the Accountant sees none; the Sysadmin sees only `security` and `admin`.
- [C11-4] a refused sensitive call → one `refusal` row, no other change.
- [C11-5] an `X-Forwarded-For` sent by the client is not the recorded IP.
- [C11-6] `core.audit` called with a `*_hash` key inside a nested object or array → no such key in the stored row.
- [C11-7] a plugin owner role calls `core.refusal` → the error body returns and one `refusal` row is written (no permission error).
- [C12-1] fresh database → check passes.
- [C12-2] a superuser changes one amount → the check names that entry.
- [C12-3] a superuser changes one audit row → the check names that row.
- [C12-4] for 1 000 random entries, the stored seal equals the checker's recomputation.
- [C12-5] a seal deleted in the middle → reported as a gap; a skipped id from a rolled-back validation → not a gap.
- [C12-6] a chain rewritten from an earlier head → the nightly check fails against the stored head.
- [C12-7] the first seal and the first audit row have a non-null hash.
- [C12-8] a superuser deletes the last entry and its seal → the in-database check passes; the comparison with a previously stored head fails.
- [C12-9] the Sysadmin calls `core.chain_head()` → permission denied; the Auditor, Accountant and Finance manager get the head; `auditor` with no token → `SYNC-AUTH-03`.
- [C12-10] inside a validating transaction, once `core.draft_approve` has returned and before COMMIT, the entry's seal exists (seal first, then audit).
- [C12-11] the Sysadmin reads the result and time of the last nightly check in `core.v_chain_status` and no chain head, there or in `ops.v_job_last`.
- [C12-12] a line inserted into a sealed entry, even by `sync_engine` → `SYNC-ECR-00`.
- [C12-13] a second audit row or seal with an existing `prev_hash` → refused (unique violation).
- [C12-14] no `m_*` reaction function on `core.entry` calls `core.audit`.
- [C12-15] changing any sealed field (entry label, date, piece, meta, maker, validation time; line account, party, label, TVA code, order) → the check names the entry.
