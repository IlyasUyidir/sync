# Inbox

Touches: `core/drafts.md`, `core/referentials.md`, `features/invoices.md`, `features/journal.md`, `platform/frontend.md`

SQL: `inbox`, `inbox_fixes`, `inbox_screen`

## F2 Inbox

- F2.1: Upload PDF, JPG or PNG, at most 5 MB, through `core.document_upload` (C17); the UI also refuses larger files before upload.
- F2.2: Same file twice (same SHA-256) → the existing document, with when and by whom it first came in (`created_at`, `created_by`).
- F2.3: Every `core.document` is an inbox item, named by its document id: `inbox.v_item` reads `core.document`, so a committed upload is in the Inbox with no second call. Evidence attached elsewhere (a compensation agreement, F4.27) is an item too and may be dismissed.
- F2.4: Item state: `dismissed` if its last `inbox.item_event` (greatest id) is a dismiss; else `posted` if a posted entry has `document_id` = the item; else `drafted` if a live draft (`draft`, `submitted`, `rejected`) has it; else `new`. The attachment is the only link: a draft whose document is changed or removed (C7.4) no longer counts for the item.
- F2.5: Only dismiss and restore are stored (`inbox.item_event`); the other states are computed in `inbox.v_item`.
- F2.6: Dismiss needs a reason of at least 3 characters once outer spaces, tabs and line breaks are trimmed, a missing reason included (`SYNC-INB-01`); a dismissed item can be restored, with no reason.
- F2.7: A dismissed item stays dismissed whatever happens to its drafts.
- F2.8: From an item the accountant picks or creates the party (search by name or ICE): a new one is made by `core.party_create` (C4.11) while the paper waits, with its name, ICE, payment days and city; without an ICE, the form says its TVA is not deducted (C4.6).
- F2.9: Suggestion = the template used most in the party's last 3 posted entries that an item can make (a purchase invoice, `PUR_EXP`, when the party is a supplier, or a template `inbox.make_draft` accepts; reversals and reversed entries do not count), latest by entry date, the latest on a tie; with the account last used: of the latest such entry, the line on the side and prefix of the first parameter line of the template's active version, not one of the fixed accounts of the template version that entry was made with, else none; shown with `based_on`: "like last 3", or "like 2 before", with the title "Same template as 2 of your last 3 from this supplier". On the screen it fills the kind, unless one was picked by hand, and the first amount's account, unless one was typed; it shows while both are as it filled them, and another supplier's takes its place; a supplier without one gives back the kind it had changed and empties that account; an account typed by hand stays, even the one suggested.
- F2.10: The accountant fills amounts and sees the lines the draft would book, as a T, before anything is written (`core.template_check`, over `core.template_preview`); an answer to what was typed before shows faded until the new one comes.
- F2.11: From an item the accountant creates a supplier invoice (F4 `purchase`: any purchase on credit) with `inbox.make_invoice`, or a plain draft (cash purchase, asset purchase on 4481 (F4.9), bank fee…) with `inbox.make_draft`. A template whose active version can post to 3421 or 4411 (a fixed account, a parameter's prefix or its journal's account) belongs to the invoice and payment flows of F4: `inbox.make_draft` refuses it (`SYNC-INB-02`); `inbox.make_invoice` refuses any kind but `purchase` (`SYNC-INB-02`).
- F2.12: Both make the draft with `document_id` = the item; they write no meta key.
- F2.13: One document may back several drafts (F4.10); the item lists every live draft and entry carrying its document, however attached (an inbox call or the draft editor), once each.
- F2.14: Viewer: images from a blob; PDFs drawn to a canvas with pdf.js; a file that cannot be drawn shows "Can’t preview this file", and its draft can be typed all the same. A page shows whole; a click on it, or "Look closer", shows it larger, from the spot clicked, dragged or scrolled to the rest; a PDF of several pages is leafed through; the file can be downloaded (C17.5).
- F2.15: Files are never served inline as pages (C17.5).
- F2.16: No OCR.
- F2.17: `inbox.v_item`: books readers read it, and the `inbox.item_event` rows it reads, as `core.document` (R.34): document id, file name, mime, size, received at and by, state, last dismiss reason and by whom.
- F2.18: `inbox.dismiss(document_id, reason)` and `inbox.restore(document_id)`: caller `accountant`, the uploader, or any accountant when the uploader is inactive or unknown (R.4, `SYNC-PERM-01`); each takes a transaction advisory lock on the document before reading its uploader and its state; dismissing a dismissed item, or restoring one that is not dismissed, writes nothing and returns the state.
- F2.19: `inbox.suggest(party_id)`: caller `accountant`; returns `(template_code, account_no, based_on)`, `based_on` = how many of those entries used it (0 and nulls with none).
- F2.20: `inbox.make_draft(document_id, template_code, params)`: caller `accountant`, any (the draft is the caller's: `core.me()`, C16.3); calls `core.draft_from_template` with `params.document_id` = the item; returns the draft id.
- F2.21: `inbox.make_invoice(document_id, invoice jsonb)`: caller `accountant`, any; a missing kind is `purchase`; calls `inv.invoice_create` with `document_id` = the item; returns the invoice id and its draft id.
- F2.22: `inbox.v_item_link`: books readers read it: one row per live draft and per entry carrying a document (document id, draft id, entry id, ref, status, journal, date, label, piece ref, maker); a posted draft appears as its entry.
- F2.23: `inbox.screen(state, after)`: what the screen reads, by the books readers, with their rights: the books' day, when it was read, how many items are in each state, and the items of one state (`new` unless given), 50 at a time, `next` the key of the last when more follow and `after` that key for the next page: the new ones oldest received first, the others latest first.
- F2.24: `inbox.item(document_id)`: same callers; one item as the screen's rows give it: F2.17, with whether the caller may dismiss or restore it (F2.18), the reason and by whom only while it is dismissed, and its drafts and entries (F2.22), by date.
- F2.25: `inbox.templates()`: caller `accountant`; the codes of the active templates an item can make: `PUR_EXP` (by `inbox.make_invoice`), then `PUR_CASH`, `PUR_ASSET`, `BANK_FEE` and the added ones that `inbox.make_draft` accepts (F2.11); neither the TVA payment nor the customer advance, which their own screens make (F4.37).
- F2.26: The screen, for the `accountant` and the `finance_manager`, as the mockup draws it but for what no rule gives: papers come by upload only (F2.1) and nothing reads them (F2.16), so its channels, its read fields and "Accept" give way to the parts the owner approved on the prototype (P7.12): the states with their counts, the papers of one state, then the paper, the seam and its draft; the header shows how many are new against how many are drafted.
- F2.27: Adding: files chosen or dropped anywhere on the page, several at once, sent one after the other, those dropped meanwhile after them; the first new paper then opens. A file that made no new paper says why under the states: refused, with its code; already here (received before the page was read, or by someone else), with its state or who it came from, and "Show it"; or sent twice in one go. One that did not arrive does not stop the others.
- F2.28: Typing: the kind (On credit, In cash, Equipment, Bank fee, then the added templates by name), the party, the date, the paper's number, what it is for, then for each amount its account, the amount before TVA and its code; a kind hides the fields it does not take, and nothing of them is sent (a bank fee has no party), and another kind keeps what both take. On credit asks for no journal: an invoice's is its template's (F4.11). "What for" is the draft's label, or the description of the invoice's items, their account's label when empty (F4.6). What is typed is kept for each paper, a new party's fields included, marked "Started" once anything is typed or picked, while another paper or screen shows, and goes with the session, whose late answers touch nothing in the next; while its draft is made, nothing more is typed.
- F2.29: Total on the paper: not required, never sent and never a reason to refuse: once typed, the mark on the seam says whether it is the total the database gives the draft, `=` or `≠`; the screen compares the two as they are written and works out no difference (P8.3).
- F2.30: "Make the draft" is one `inbox.make_invoice` (On credit) or `inbox.make_draft` (any other kind). Accepted, the two halves meet (P9.6), the next paper opens, and the draft is listed under it, with its total once its lines were shown, until the screen is left; refused, the draft shakes, the refusal shows on it and all stays as typed.
- F2.31: "Dismiss", on a new paper, asks for the reason, typed or picked (A quote, Not ours, Already booked), and "Restore" stands on a dismissed item; both show only to a caller F2.18 allows.
- F2.32: A drafted or posted paper shows what was made from it (F2.13), each opening in the Journal (F3.25), and "Another draft from this paper" (F4.10). A `finance_manager` sees papers, drafts and reasons, and no action.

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
- [F2-16] `sync_inbox` reads no file content and, in `inv`, executes only `inv.invoice_create` and reads nothing; the accountant alone executes the five functions that act or suggest, and `inbox.templates`; the books readers `inbox.screen` and `inbox.item`; the sysadmin none.
- [F2-17] the screen's counts and pages: new ones oldest first, the others latest first, 50 a page, each once though one is added or dismissed between two pages; a state it does not know, a key of no document → refused; the sysadmin reads nothing.
- [F2-18] an item gives its drafts and entries by date, whether its reader may dismiss it (its uploader, or any accountant once the uploader is inactive; never a finance manager), and its reason only while dismissed.
- [F2-19] the kinds an item can make: the four seeded ones in their order, then an added one; not one on 3421 or 4411, a retired one, the TVA payment or the customer advance; each but `PUR_EXP` is accepted by `make_draft`.
- [F2-20] a purchase typed beside its paper: the supplier found by ICE, the suggestion, the lines as the draft then books them, a total that differs then matches, nothing written before; made, the next paper opens, and the draft opens in the Journal.
- [F2-21] four files at once: one new, one already here, one that is no PDF, one of 5 242 881 bytes → one paper, and what became of the three others.
- [F2-22] a dismissal with its reason, then restored; a finance manager sees the reason and no action.
- [F2-23] a supplier made from a paper, its ICE refused then mended, and the draft on it; one without an ICE, whose TVA is not deducted.
- [F2-24] a PDF drawn on a canvas, from close and whole, page after page; a PNG; a broken file says it cannot be shown, and its draft is made.
- [F2-25] what is typed for two papers is there after another page; a supplier number already booked → refused, all as typed; a cash paper and one with an equipment part make their drafts.
- [F2-26] a bank fee after a supplier half typed, or one without ICE → made, its TVA deducted; with two purchase journals, an invoice asks for none; a new supplier's ICE is there after another paper; a refusal shakes its own paper alone; what is typed while the draft is made is not taken.
- [F2-27] two files dropped while one is sent → both sent; one a colleague added since the page was read → already here, from them.
- [F2-28] a draft still being made when its maker signs out → made; another draft of that paper, typed in the next session, stays as typed.
