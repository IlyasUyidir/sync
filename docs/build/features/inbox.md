# Inbox

Touches: `core/drafts.md`, `features/invoices.md`

SQL: `inbox`, `inbox_fixes`

## F2 Inbox

- F2.1: Upload PDF, JPG or PNG, at most 5 MB, through `core.document_upload` (C17); the UI also refuses larger files before upload.
- F2.2: Same file twice (same SHA-256) → the existing document, with when and by whom it first came in (`created_at`, `created_by`).
- F2.3: Every `core.document` is an inbox item, named by its document id: `inbox.v_item` reads `core.document`, so a committed upload is in the Inbox with no second call. Evidence attached elsewhere (a compensation agreement, F4.27) is an item too and may be dismissed.
- F2.4: Item state: `dismissed` if its last `inbox.item_event` (greatest id) is a dismiss; else `posted` if a posted entry has `document_id` = the item; else `drafted` if a live draft (`draft`, `submitted`, `rejected`) has it; else `new`. The attachment is the only link: a draft whose document is changed or removed (C7.4) no longer counts for the item.
- F2.5: Only dismiss and restore are stored (`inbox.item_event`); the other states are computed in `inbox.v_item`.
- F2.6: Dismiss needs a reason of at least 3 characters once outer spaces, tabs and line breaks are trimmed, a missing reason included (`SYNC-INB-01`); a dismissed item can be restored, with no reason.
- F2.7: A dismissed item stays dismissed whatever happens to its drafts.
- F2.8: From an item the accountant picks or creates the party (search by name or ICE).
- F2.9: Suggestion = the template used most in the party's last 3 posted entries that an item can make (a purchase invoice, `PUR_EXP`, when the party is a supplier, or a template `inbox.make_draft` accepts; reversals and reversed entries do not count), latest by entry date, the latest on a tie; with the account last used: of the latest such entry, the line on the side and prefix of the first parameter line of the template's active version, not one of the fixed accounts of the template version that entry was made with, else none; shown with `based_on`, as "Same template as 2 of your last 3 from this supplier".
- F2.10: The accountant fills amounts and sees the line preview (`core.template_preview`).
- F2.11: From an item the accountant creates a supplier invoice (F4 `purchase`: any purchase on credit) with `inbox.make_invoice`, or a plain draft (cash purchase, asset purchase on 4481 (F4.9), bank fee…) with `inbox.make_draft`. A template whose active version can post to 3421 or 4411 (a fixed account, a parameter's prefix or its journal's account) belongs to the invoice and payment flows of F4: `inbox.make_draft` refuses it (`SYNC-INB-02`); `inbox.make_invoice` refuses any kind but `purchase` (`SYNC-INB-02`).
- F2.12: Both make the draft with `document_id` = the item; they write no meta key.
- F2.13: One document may back several drafts (F4.10); the item lists every live draft and entry carrying its document, however attached (an inbox call or the draft editor), once each.
- F2.14: Viewer: images from a blob; PDFs drawn to a canvas with pdf.js; a file that cannot be drawn shows "Can't preview this file".
- F2.15: Files are never served inline as pages (C17.5).
- F2.16: No OCR.
- F2.17: `inbox.v_item`: books readers read it, and the `inbox.item_event` rows it reads, as `core.document` (R.34): document id, file name, mime, size, received at and by, state, last dismiss reason and by whom.
- F2.18: `inbox.dismiss(document_id, reason)` and `inbox.restore(document_id)`: caller `accountant`, the uploader, or any accountant when the uploader is inactive or unknown (R.4, `SYNC-PERM-01`); each takes a transaction advisory lock on the document before reading its uploader and its state; dismissing a dismissed item, or restoring one that is not dismissed, writes nothing and returns the state.
- F2.19: `inbox.suggest(party_id)`: caller `accountant`; returns `(template_code, account_no, based_on)`, `based_on` = how many of those entries used it (0 and nulls with none).
- F2.20: `inbox.make_draft(document_id, template_code, params)`: caller `accountant`, any (the draft is the caller's: `core.me()`, C16.3); calls `core.draft_from_template` with `params.document_id` = the item; returns the draft id.
- F2.21: `inbox.make_invoice(document_id, invoice jsonb)`: caller `accountant`, any; a missing kind is `purchase`; calls `inv.invoice_create` with `document_id` = the item; returns the invoice id and its draft id.
- F2.22: `inbox.v_item_link`: books readers read it: one row per live draft and per entry carrying a document (document id, draft id, entry id, ref, status, journal, date, label, piece ref, maker); a posted draft appears as its entry.

## Error codes

Code · HTTP · message.

- SYNC-INB-01 · 422 · A reason is required to dismiss
- SYNC-INB-02 · 422 · Use an invoice or payment for this document

## Tests

- [F2-1] a file whose first bytes are not PDF, JPEG or PNG → refused.
- [F2-2] uploading the same file twice → one document, one item, received at and by the first upload.
- [F2-3] the suggestion is the most frequent template of the party's last 3 posted entries.
- [F2-4] the preview writes no row.
- [F2-5] an item drafted with `make_draft` and with `make_invoice` → `drafted`, each draft the caller's, with no entry; the maker validating → `SYNC-PERM-02`; a different finance manager validating → `posted`, the entry carrying the document.
- [F2-6] a PNG named `.pdf` → stored as `image/png`, name kept.
- [F2-7] a file of 5 242 881 bytes → `SYNC-DOC-02` from the database.
- [F2-8] an encrypted or broken PDF → stored and attachable; the viewer shows "Can't preview this file".
- [F2-9] one document on an invoice draft from `make_invoice` and on a payment draft attached in the editor → the item lists both, once each.
- [F2-10] a dismissed item whose draft is later discarded → still `dismissed`.
- [F2-11] a document uploaded with no other call → in `inbox.v_item` as `new`.
- [F2-12] a draft made from document A whose document is changed to B → A `new`, B `drafted`; the document removed → B `new`.
- [F2-13] `make_draft` with the seeded `PUR_EXP`, or any template with a line on 3421 or 4411 → `SYNC-INB-02`; with `PUR_CASH` and `PUR_ASSET` → drafts; `make_invoice` of kind `sale` → `SYNC-INB-02`.
- [F2-14] dismiss with no reason or 2 characters → `SYNC-INB-01`; 3 characters → `dismissed`; dismissing again writes no event; restore with no reason → back to its computed state.
- [F2-15] a dismiss and a restore of one item at the same moment → the second waits for the first; the state is the last event's; an accountant who is not the uploader dismissing → `SYNC-PERM-01`, unless the uploader is inactive.
- [F2-16] `sync_inbox` reads no file content and, in `inv`, executes only `inv.invoice_create` and reads nothing; the accountant alone executes the five inbox functions.
