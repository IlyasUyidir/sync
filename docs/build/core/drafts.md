# Drafts and documents

Touches: `core/ledger.md`

SQL: `core_documents`, `core_drafts`, `core_draft_status_at`, `core_draft_save`, `core_draft_save_review`, `core_draft_editor`, `core_draft_finish`

## C7 Drafts

- C7.1: Transitions: `draft` →submit→ `submitted`; `submitted` →withdraw→ `draft`; `submitted` →validate→ `posted`; `submitted` →reject (reason)→ `rejected`; `rejected` →submit→ `submitted` (its maker may edit it first); `draft` or `rejected` →discard→ `discarded`. No other transition.
- C7.2: Draft sources: by hand, from a template, from a plugin (invoice, bank line, TVA return), as a reversal (C9).
- C7.3: Only the maker edits a draft, only in `draft` or `rejected`. A line edit that waits for a concurrent submit of the same draft fails with `SYNC-ECR-10` and changes nothing. A save, a check or a rebuild (C7.18, C7.26, C7.27) never waits for a line a direct edit holds: it fails with `SYNC-ECR-09`; a line added by hand waits for them.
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
- C7.14: Same party and same piece ref already posted or in another live draft → warning "possible duplicate". The entry that a reversal draft reverses is not counted; piece refs are compared without case or outer spaces.
- C7.15: Drafts never count in official reports.
- C7.16: `core.draft_problems(id)` returns core problems plus every plugin draft check (mode `submit`) for one draft; called when a draft opens, never per row of a list.
- C7.17: `core.draft_from_template(code, params jsonb)`: caller `accountant`; returns uuid.
- C7.18: `core.draft_regenerate(id, version, params jsonb)`: caller `accountant` (maker); returns the new version.
- C7.19: `core.draft_submit(id)`: caller `accountant` (maker); returns warnings; its audit row holds the draft with its lines. The editor calls `core.draft_finish(id, version, action, reason)`, its maker's, `action` being `submit` or `discard` (C7.21): it holds the draft, checks that it is editable (`SYNC-ECR-10`) and still at that version (`SYNC-ECR-09`), then does the same; it returns the warnings of a submit, null for a discard.
- C7.20: `core.draft_withdraw(id)`: caller `accountant` (maker).
- C7.21: `core.draft_discard(id, reason)`: caller `accountant` (maker; any accountant when the maker is inactive).
- C7.22: `core.draft_create_lines(journal, date, label, piece_ref, document_id, lines jsonb, meta jsonb)`: plugin only; returns uuid.
- C7.23: `core.draft_set_meta(draft_id, value jsonb)`: plugin only; writes only the caller plugin's meta key.
- C7.24: Draft line amounts with more than 2 decimals are refused (`SYNC-ECR-18`), never rounded (G2.2); accepted amounts are stored with 2 decimals.
- C7.25: `status_at` is when the draft entered its status: set by a trigger to `created_at` on insert and to the time of every change of status (withdrawal included), kept by every other update; no role writes it.
- C7.26: `core.draft_save(draft, id, version)`: caller `accountant`; saves a draft whole, in one call: `draft` holds `journal`, `date`, `label`, `piece_ref`, `document_id` and `lines`, each `account_no`, `party_id`, `label`, `tax_code`, `debit`, `credit`, in their order; no other key. Each value is a text or null, a `debit` or `credit` a text or a number; the date is `YYYY-MM-DD`; `lines` is always given, `[]` for none; another shape is refused (22023). Without `id` it makes one; with it, it replaces the header and all the lines of the maker's own, in `draft` or `rejected`, at the version opened (`SYNC-ECR-09`), and leaves its status. Nothing changed → same version, no audit row, its lines not written again; else one, with the draft before and after. An unbalanced draft is saved (C7.9); a line without an account or without exactly one amount, in digits and a point (G2.2), is not (`SYNC-ECR-19`). A draft a plugin made, or a reversal, is not saved with a blocker of that plugin's checks, or of C9.2, that it did not have (the lines of an invoice's draft, say); completing it is free.
- C7.27: Its answer: `id`, `version`, the lines' `debit`, `credit`, `difference` and whether they balance, and `problems` as C7.16 lists them. `core.draft_check(draft, id, version)`: same caller, same refusals of who and when; answers the same without `id` and `version` and writes nothing, no audit row either: what the editor shows while its maker types. A line not finished is not refused but listed first in `problems`, with its number, and left out of the sums.
- C7.28: `core.draft_open(id)`: caller books readers; one draft as the editor shows it: header, status, version, whether the caller is its maker, the reason it was sent back, the entry it reverses, the plugin whose data it carries, its lines with their account's and party's names, its sums and its problems. Its header and lines, given back to C7.26, change nothing, spaces and line numbers included.
- C7.29: `core.draft_form()`: caller `accountant`; what the editor's fields choose from: the books' day, the active journals but the opening one, with their kind, the active accounts without sub-accounts and which need a party, the active parties with their ICE, the active TVA codes; and the active templates a draft may start from by hand, in a fixed order, then the added ones by code: each with its journal, whether it takes items or one amount, whose party, whether it takes a TVA code, the accounts it asks for with their prefix, and the accounts it debits and credits. `SALE`, `SALE_CREDIT`, `ADVANCE_APPLY` and `TVA_PAY` are not among them: their own screens fill them in, with what a draft by hand would lack.

## C17 Documents

- C17.1: `core.document` holds files: PDF, JPEG or PNG, 1 byte to 5 242 880 bytes (`SYNC-DOC-01`, `SYNC-DOC-02`).
- C17.2: `mime` is set from the first bytes (`%PDF-` → `application/pdf`, `FF D8 FF` → `image/jpeg`, `89 50 4E 47 0D 0A 1A 0A` → `image/png`), never from the name or the client.
- C17.3: `sha256` is unique: the same file twice returns the existing document id.
- C17.4: `core.document_upload()` takes the raw body (`Content-Type: application/octet-stream`) and the file name from header `Sync-Filename` (URL-encoded), kept as its base name without control characters, at most 200 characters, `document` when empty; caller `accountant`; returns uuid.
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
- [C7-10] a line edit that starts while the maker submits the same draft, and runs after the submit commits → `SYNC-ECR-10`; the draft keeps its submitted lines and version.
- [C7-11] the audit row of a submit holds the draft with its lines.
- [C7-12] a draft line of 2.705, or a credit changed to 1000.001 → `SYNC-ECR-18`; 2.7 is stored as 2.70.
- [C7-13] `status_at` is the creation time; label and line edits keep it; the accountant cannot write it and a direct update is undone; submit moves it, withdrawal moves it again.
- [C7-14] a draft saved whole, changed, its lines in a new order, sent back and mended; unchanged → same version, no audit row; an older version, another accountant, a submitted one → refused; each line or header that is not one → refused with its code, nothing written. The audit rows hold the whole draft, before and after.
- [C7-15] `core.draft_check` gives the sums and problems the save would, the lines not finished first by number, its whole answer the save's from the same draft, and changes no row, no version, no audit number.
- [C7-16] a draft opened and given back as it is changes nothing; only its maker reads it as theirs; the form lists nothing inactive, no account with sub-accounts, no opening journal.
- [C7-17] two saves of one version at the same moment → the second gets `SYNC-ECR-09`, the first is kept whole, header, lines and version.
- [C7-18] a draft with spaces around its texts and lines numbered 10, 20 and 500, or with no line, opened and given back as it is → the same rows, version and audit; a new label loses the spaces around it.
- [C7-19] `abc`, `1e3`, `1_000`, `1,5` as an amount → `SYNC-ECR-19` naming its line, or listed by the check; a text that is no text, a day written another way, no `lines` → refused, nothing written; `[]` takes the lines away.
- [C7-20] a save, a check and a rebuild while a direct edit holds a line → `SYNC-ECR-09` at once; a line added by hand during a save waits, then finds its number taken; a check holds nothing once answered.
- [C7-21] the form's templates come in their order, without the four of other screens; each with its party, its accounts and its T; a retired one is gone, one published since comes last.
- [C7-22] a maker finishing an older version, or without a version, can neither submit nor discard the newer draft. At its version both actions work, once, for its maker alone.
- [C17-1] a file of another type renamed `.pdf` → `SYNC-DOC-01`; a real PNG named `a.pdf` is stored as `image/png`.
- [C17-2] 5 242 881 bytes → `SYNC-DOC-02`; an empty body → `SYNC-DOC-01`.
- [C17-3] the same file uploaded twice → the same id, one row.
- [C17-4] two uploads of the same file at the same moment → one row, the same id for both.
- [C17-5] header `Sync-Filename: ..%2Fa%20b.pdf` → stored name `a b.pdf`.
- [C17-6] `document_file` returns the stored bytes with `Content-Type` from `mime`, `attachment` and `nosniff`; as `sysadmin` → refused.
