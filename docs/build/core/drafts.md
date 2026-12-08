# Drafts and documents

Touches: `core/ledger.md`

SQL: `core_documents`, `core_drafts`

## C7 Drafts

- C7.1: Transitions: `draft` →submit→ `submitted`; `submitted` →withdraw→ `draft`; `submitted` →validate→ `posted`; `submitted` →reject (reason)→ `rejected`; `rejected` →edit and submit→ `submitted`; `draft` or `rejected` →discard→ `discarded`. No other transition.
- C7.2: Draft sources: by hand, from a template, from a plugin (invoice, bank line, TVA return), as a reversal (C9).
- C7.3: Only the maker edits a draft, only in `draft` or `rejected`.
- C7.4: `accountant` writes directly only `core.draft_entry` columns `journal_code`, `entry_date`, `label`, `piece_ref`, `document_id`, and `core.draft_line` rows, of own drafts in `draft` or `rejected`.
- C7.5: `status`, `version`, `meta`, `posted_entry_id`, `reject_*`, `discarded_*` are written by functions only.
- C7.6: A trigger adds 1 to `version` on every edit of the draft or its lines.
- C7.7: A draft has at most 500 lines (`SYNC-ECR-14`).
- C7.8: Draft lines: one of debit or credit is above 0, the other is 0.
- C7.9: An unbalanced draft can be saved, not submitted (`SYNC-ECR-01`); the UI shows the difference.
- C7.10: Submit runs checks C8.9–C8.13 and every plugin draft check in mode `submit`, and lists all problems.
- C7.11: At submit, blockers refuse and warnings are returned and kept.
- C7.12: Piece ref is required to submit (`SYNC-ECR-05`).
- C7.13: A draft may carry one document (C17).
- C7.14: Same party and same piece ref already posted or in another live draft → warning "possible duplicate".
- C7.15: Drafts never count in official reports.
- C7.16: `core.draft_problems(id)` returns core problems plus every plugin draft check (mode `submit`) for one draft; called when a draft opens, never per row of a list.
- C7.17: `core.draft_from_template(code, params jsonb)`: caller `accountant`; returns uuid.
- C7.18: `core.draft_regenerate(id, version, params jsonb)`: caller `accountant` (maker); returns the new version.
- C7.19: `core.draft_submit(id)`: caller `accountant` (maker); returns warnings.
- C7.20: `core.draft_withdraw(id)`: caller `accountant` (maker).
- C7.21: `core.draft_discard(id, reason)`: caller `accountant` (maker; any accountant when the maker is inactive).
- C7.22: `core.draft_create_lines(journal, date, label, piece_ref, document_id, lines jsonb, meta jsonb)`: plugin only; returns uuid.
- C7.23: `core.draft_set_meta(draft_id, value jsonb)`: plugin only; writes only the caller plugin's meta key.

## C17 Documents

- C17.1: `core.document` holds files: PDF, JPEG or PNG, 1 byte to 5 242 880 bytes (`SYNC-DOC-01`, `SYNC-DOC-02`).
- C17.2: `mime` is set from the first bytes (`%PDF-` → `application/pdf`, `FF D8 FF` → `image/jpeg`, `89 50 4E 47 0D 0A 1A 0A` → `image/png`), never from the name or the client.
- C17.3: `sha256` is unique: the same file twice returns the existing document id.
- C17.4: `core.document_upload()` takes the raw body (`Content-Type: application/octet-stream`) and the file name from header `Sync-Filename` (URL-encoded); caller `accountant`; returns uuid.
- C17.5: `core.document_file(id)` returns the bytes with `Content-Type` from `mime`, `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff`, set through `response.headers`; caller books readers.

## Error codes

Code · HTTP · message.

- SYNC-DOC-01 · 422 · Only PDF, JPEG or PNG files
- SYNC-DOC-02 · 413 · Files up to 5 MB

## Tests

- [C7-1] editing a line bumps the draft version by 1.
- [C7-2] a submitted draft cannot be edited by anyone.
- [C7-3] submitting an unbalanced draft → `SYNC-ECR-01`.
- [C7-4] another accountant's update of the draft touches 0 rows.
- [C7-5] submit lists every blocker from every plugin check, not just the first.
- [C7-6] a duplicate piece ref gives a warning, not a refusal.
- [C7-7] a draft with 501 lines → refused.
- [C7-8] a draft dated in a closed month saves; its submit → `SYNC-ECR-06` naming the first open period.
- [C7-9] a draft dated after today → submit refused with `SYNC-ECR-08`.
