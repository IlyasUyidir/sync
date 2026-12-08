# Inbox

Touches: `core/drafts.md`, `features/invoices.md`

SQL: `inbox` (to write)

## F2 Inbox

- F2.1: Upload PDF, JPG or PNG, at most 5 MB, through `core.document_upload` (C17); the UI also refuses larger files before upload.
- F2.2: Same file twice (same SHA-256) → the existing document and item, with when and by whom it came in.
- F2.3: `inbox.item` has one row per document (`document_id` unique).
- F2.4: Item state: `dismissed` if the last `inbox.item_event` is a dismiss; else `posted` if a posted entry has `meta.inbox.item_id`; else `drafted` if a live draft has it; else `new`.
- F2.5: Only dismiss and restore are stored (`inbox.item_event`); the other states are computed in `inbox.v_item`.
- F2.6: Dismiss needs a reason of at least 3 characters (`SYNC-INB-01`); a dismissed item can be restored.
- F2.7: A dismissed item stays dismissed whatever happens to its drafts.
- F2.8: From an item the accountant picks or creates the party (search by name or ICE).
- F2.9: Suggestion = the template used most in the party's last 3 posted entries, with the account last used; shown as "Same template as your last 3 from this supplier".
- F2.10: The accountant fills amounts and sees the line preview (`core.template_preview`).
- F2.11: From an item the accountant creates a supplier invoice (F4, any purchase on credit) with `inbox.make_invoice`, or a plain draft (cash purchase, fee note…) with `inbox.make_draft`.
- F2.12: The document is attached to the draft; the item is linked through `meta.inbox = {item_id}`.
- F2.13: One document may back several drafts; the item lists them all.
- F2.14: Viewer: images from a blob; PDFs drawn to a canvas with pdf.js; a file that cannot be drawn shows "Can't preview this file".
- F2.15: Files are never served inline as pages (C17.5).
- F2.16: No OCR.
- F2.17: `inbox.add(document_id)`: caller `accountant`; returns the item (existing one for a known document).
- F2.18: `inbox.dismiss(item_id, reason)` and `inbox.restore(item_id)`: caller `accountant`.
- F2.19: `inbox.suggest(party_id)`: caller `accountant`; returns `(template_code, account_no, based_on)`.
- F2.20: `inbox.make_draft(item_id, template_code, params)`: caller `accountant`; calls `core.draft_from_template` and sets `meta.inbox`.
- F2.21: `inbox.make_invoice(item_id, invoice jsonb)`: caller `accountant`; calls `inv.invoice_create` and sets `meta.inbox`.

## Tables

Columns of the schema, until its migration exists (G0.2).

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

## Error codes

Code · HTTP · message.

- SYNC-INB-01 · 422 · A reason is required to dismiss

## Tests

- [F2-1] a file whose first bytes are not PDF, JPEG or PNG → refused.
- [F2-2] uploading the same file twice → one document, one item.
- [F2-3] the suggestion is the most frequent template of the party's last 3 posted entries.
- [F2-4] the preview writes no row.
- [F2-5] the item state follows its draft: `drafted`, then `posted`.
- [F2-6] a PNG named `.pdf` → stored as `image/png`, name kept.
- [F2-7] a file of 5 242 881 bytes → `SYNC-DOC-02` from the database.
- [F2-8] an encrypted or broken PDF → stored and attachable; the viewer shows "Can't preview this file".
- [F2-9] one document attached to an invoice draft and a payment draft → the item lists both.
- [F2-10] a dismissed item whose draft is later discarded → still `dismissed`.
