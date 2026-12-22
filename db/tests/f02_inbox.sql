-- Incoming documents (features/inbox.md). Two at the same moment: f02_races.sql.

-- ---------------------------------------------------------------- helpers of this file

-- A PDF uploaded by `who`; `tag` makes its bytes, and so its document, unique.
CREATE FUNCTION t.doc(tag text, who text DEFAULT 'aya', filename text DEFAULT 'scan.pdf') RETURNS uuid
  LANGUAGE sql
  RETURN t.must(who, t.upload(format('%L::bytea', '%PDF-1.4 ' || tag), filename))::uuid;

-- The state of an item, read as Aya.
CREATE FUNCTION t.state(d uuid) RETURNS text
  LANGUAGE sql
  RETURN t.must('aya', format('SELECT state FROM inbox.v_item WHERE document_id = %L', d));

-- Parameters of a purchase from Atlas through a template; `more` adds or replaces keys.
CREATE FUNCTION t.buy_params(on_date date, account text DEFAULT '6131', ht numeric DEFAULT 100, more jsonb DEFAULT '{}') RETURNS jsonb
  LANGUAGE sql STABLE
  RETURN jsonb_build_object('date', on_date, 'party_id', t.party('Atlas'), 'piece_ref', 'P-' || on_date,
                            'items', jsonb_build_array(t.item(ht, 'T20', account))) || more;

CREATE FUNCTION t.asset_params(on_date date) RETURNS jsonb
  LANGUAGE sql STABLE
  RETURN jsonb_build_object('date', on_date, 'party_id', t.party('Atlas'), 'piece_ref', 'A-' || on_date,
                            'items', jsonb_build_array(jsonb_build_object('ht', 1000, 'tva_code', 'T20', 'accounts', jsonb_build_object('asset', '2340'))));

CREATE FUNCTION t.make_draft(d uuid, template text, params jsonb, who text DEFAULT 'aya') RETURNS t.result
  LANGUAGE sql
  RETURN t.run(who, format('SELECT inbox.make_draft(%L, %L, %L)', d, template, params));

-- A purchase invoice of Atlas from an item; `more` adds or replaces keys.
CREATE FUNCTION t.make_invoice(d uuid, number text, more jsonb DEFAULT '{}', who text DEFAULT 'aya') RETURNS t.result
  LANGUAGE sql
  RETURN t.run(who, format('SELECT row_to_json(x) FROM inbox.make_invoice(%L, %L) x', d, jsonb_build_object(
    'kind', 'purchase', 'party_id', t.party('Atlas'), 'supplier_number', number, 'invoice_date', '2025-06-10',
    'items', jsonb_build_array(jsonb_build_object('description', 'Supplies', 'quantity', 1, 'unit_price', 300,
                                                  'tva_code', 'T20', 'account_no', '6111'))) || more));

-- Submits a draft as its maker, validates it as Ilyas; returns the entry id.
CREATE FUNCTION t.post_as(d uuid, maker text DEFAULT 'aya') RETURNS bigint
  LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM t.must(maker, format('SELECT core.draft_submit(%L)', d));
  RETURN t.must('ilyas', t.approve(d))::bigint;
END
$$;

-- A template's draft, made by Aya and posted; returns the entry id.
CREATE FUNCTION t.posted_from(template text, params jsonb) RETURNS bigint
  LANGUAGE sql
  RETURN t.post_as(t.must('aya', format('SELECT core.draft_from_template(%L, %L)', template, params))::uuid);

CREATE FUNCTION t.dismiss(d uuid, reason text, who text DEFAULT 'aya') RETURNS t.result
  LANGUAGE sql
  RETURN t.run(who, format('SELECT inbox.dismiss(%L, %L)', d, reason));

CREATE FUNCTION t.events(d uuid) RETURNS bigint
  LANGUAGE sql STABLE
  RETURN (SELECT count(*) FROM inbox.item_event WHERE document_id = d);

-- ---------------------------------------------------------------- tests

CREATE FUNCTION test."F2-1 a file that is not a PDF, JPEG or PNG is refused"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  n bigint := (SELECT count(*) FROM inbox.v_item);
BEGIN
  RETURN NEXT is((t.run('aya', t.upload($q$'GIF89a'::bytea$q$, 'a.pdf'))).code, 'SYNC-DOC-01', 'a GIF named .pdf');
  RETURN NEXT is((t.run('aya', t.upload($q$decode('504b0304', 'hex')$q$, 'invoice.docx'))).code, 'SYNC-DOC-01', 'a Word file');
  RETURN NEXT is((SELECT count(*) FROM inbox.v_item), n, 'no item');
END $$;

CREATE FUNCTION test."F2-2 the same file twice is one item, received at and by the first upload"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.doc('twice', 'aya', 'first.pdf');
  b uuid;
BEGIN
  PERFORM pg_sleep(0.01);
  b := t.doc('twice', 'youssef', 'second.pdf');
  RETURN NEXT is(b, a, 'the existing document');
  RETURN NEXT is((SELECT count(*) FROM inbox.v_item WHERE document_id = a), 1::bigint, 'one item');
  RETURN NEXT is(t.must('youssef', format('SELECT concat_ws('' '', filename, received_by_name, (received_at = %L)::text) FROM inbox.v_item WHERE document_id = %L',
                                          (SELECT created_at FROM core.document WHERE id = a), a)),
                 'first.pdf Aya true', 'name, by and at of the first upload');
END $$;

CREATE FUNCTION test."F2-3 the suggestion is the most frequent template of the last 3"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  sugg text := format('SELECT concat_ws('' '', template_code, account_no, based_on) FROM inbox.suggest(%L)', t.party('Atlas'));
  cash bigint;
BEGIN
  RETURN NEXT is(t.must('aya', sugg), '0', 'no history: nothing, based on 0');
  PERFORM t.posted_from('PUR_CASH', t.buy_params('2025-05-01'));
  PERFORM t.posted_from('PUR_CASH', t.buy_params('2025-05-02'));
  PERFORM t.posted_from('PUR_EXP', t.buy_params('2025-06-01', '6131'));
  PERFORM t.posted_from('PUR_CASH', t.buy_params('2025-06-02'));
  PERFORM t.posted_from('PUR_EXP', t.buy_params('2025-06-03', '6125'));
  RETURN NEXT is(t.must('aya', sugg), 'PUR_EXP 6125 2', 'of the last 3, not all 5; the account last used');

  -- What an item cannot make, reversals and reversed entries do not count.
  PERFORM t.posted_from('SUPP_PAY', jsonb_build_object('date', '2025-06-20', 'party_id', t.party('Atlas'), 'piece_ref', 'VIR-1', 'amount', 50));
  cash := t.posted_from('PUR_CASH', t.buy_params('2025-06-21'));
  PERFORM t.reversed(cash);
  RETURN NEXT is(t.must('aya', sugg), 'PUR_EXP 6125 2', 'a payment, a reversal and the entry it reverses are skipped');
  PERFORM t.posted_from('PUR_ASSET', t.asset_params('2025-06-22'));
  PERFORM t.posted_from('PUR_ASSET', t.asset_params('2025-06-23'));
  RETURN NEXT is(t.must('aya', sugg), 'PUR_ASSET 2340 2', 'the last 3 move on');
  PERFORM t.posted_from('PUR_CASH', t.buy_params('2025-06-24'));
  PERFORM t.posted_from('PUR_EXP', t.buy_params('2025-06-25', '6145'));
  RETURN NEXT is(t.must('aya', sugg), 'PUR_EXP 6145 1', 'three different: the latest');
  RETURN NEXT is(t.must('aya', format('SELECT concat_ws('' '', template_code, account_no, based_on) FROM inbox.suggest(%L)', t.party('Hassan'))),
                 '0', 'another supplier has none');

  -- The account comes from the parameter line, not from a fixed line under the same prefix.
  PERFORM t.must('ilyas', t.publish('SPLIT', jsonb_build_array(t.line('D', '6131', 'amount'), t.line('C', '{expense:6}', 'amount', true)), 'OD'));
  PERFORM t.posted_from('SPLIT', jsonb_build_object('date', '2025-06-26', 'party_id', t.party('Atlas'), 'piece_ref', 'S-1', 'amount', 100,
                                                    'accounts', jsonb_build_object('expense', '6125')));
  RETURN NEXT is(t.must('aya', sugg), 'SPLIT 6125 1', 'the parameter''s account, not the fixed one');
  -- An account the active version no longer takes is not suggested.
  PERFORM t.posted_from('PUR_ASSET', t.asset_params('2025-06-27'));
  PERFORM t.must('ilyas', t.publish('PUR_ASSET', jsonb_build_array(t.line('D', '{asset:6}', 'ht'), t.line('D', '34551', 'tva'), t.line('C', '4481', 'ttc', true))));
  RETURN NEXT is(t.must('aya', sugg), 'PUR_ASSET 1', 'the template, with no account');
  -- A purchase invoice is suggested only to a supplier.
  PERFORM t.posted_from('PUR_EXP', t.buy_params('2025-06-28', '6125'));
  UPDATE core.party SET kind = 'customer' WHERE name = 'Atlas';
  RETURN NEXT is(t.must('aya', sugg), 'PUR_ASSET 1', 'a customer gets no PUR_EXP');
END $$;

CREATE FUNCTION test."F2-4 the preview writes no row"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  before text;
  e      bigint := (SELECT count(*) FROM inbox.item_event);
BEGIN
  PERFORM t.must('aya', 'SELECT 1');  -- her session first
  before := t.counts();
  RETURN NEXT is((t.preview(t.buy_params('2025-06-10'), 'PUR_CASH')).value, '6131 T20 D 100.00 | 34552 T20 D 20.00 | 5161 C 120.00', 'the lines');
  RETURN NEXT is(t.counts(), before, 'no core row');
  RETURN NEXT is((SELECT count(*) FROM inbox.item_event), e, 'no inbox row');
END $$;

CREATE FUNCTION test."F2-5 drafts from an item are the caller's, validated by someone else"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a  uuid := t.doc('five-a');
  b  uuid := t.doc('five-b');
  da uuid := t.must('youssef', format('SELECT inbox.make_draft(%L, ''PUR_CASH'', %L)', a, t.buy_params('2025-06-10')))::uuid;
  r  json := (t.make_invoice(b, 'F-5')).value::json;
  db uuid := r ->> 'draft_id';
  other uuid;
BEGIN
  RETURN NEXT is((SELECT draft_id FROM inv.invoice WHERE id = (r ->> 'invoice_id')::uuid), db, 'the invoice and its draft');
  RETURN NEXT is(t.state(a) || ' ' || t.state(b), 'drafted drafted', 'both drafted');
  RETURN NEXT is((SELECT string_agg(u.email, ' ' ORDER BY u.email) FROM core.draft_entry x JOIN core.app_user u ON u.id = x.created_by
                   WHERE x.id IN (da, db)), 'aya@sync.test youssef@sync.test', 'each draft the caller''s, not the uploader''s');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE document_id IN (a, b)), 0::bigint, 'no entry');
  RETURN NEXT is((SELECT meta FROM core.draft_entry WHERE id = da), '{}'::jsonb, 'make_draft writes no meta');
  other := (t.make_draft(a, 'PUR_CASH', t.buy_params('2025-06-12', '6131', 100, jsonb_build_object('document_id', b)))).value;
  RETURN NEXT is((SELECT document_id FROM core.draft_entry WHERE id = other), a, 'the item, whatever document the parameters name');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', other));

  other := (t.make_draft(a, 'PUR_CASH', t.buy_params('2025-06-13', '6131', 100, '{"piece_ref": null}'))).value;
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_submit(%L)', other))).code, 'SYNC-ECR-05', 'a draft from an item still needs its piece ref');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', other));
  PERFORM t.must('youssef', format('SELECT core.draft_submit(%L)', da));
  PERFORM t.must('aya', format('SELECT core.draft_submit(%L)', db));
  PERFORM t.must('admin', format('SELECT core.user_set_role(%L, ''finance_manager'', ''Promoted'')', t.uid('youssef')));
  RETURN NEXT is((t.run('youssef', t.approve(da))).code, 'SYNC-PERM-02', 'the maker validating');
  PERFORM t.must('ilyas', t.approve(da));
  PERFORM t.must('ilyas', t.approve(db));
  RETURN NEXT is(t.state(a) || ' ' || t.state(b), 'posted posted', 'another finance manager: both posted');
  RETURN NEXT is((SELECT count(*) FROM core.entry WHERE document_id = a) || ' ' || (SELECT count(*) FROM core.entry WHERE document_id = b),
                 '1 1', 'each entry carries its document');
END $$;

CREATE FUNCTION test."F2-6 a PNG named .pdf is stored as a PNG, its name kept"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.must('aya', t.upload($q$'\x89504e470d0a1a0a0000'::bytea$q$, 'facture.pdf'));
BEGIN
  RETURN NEXT is(t.must('aya', format('SELECT mime || '' '' || filename FROM inbox.v_item WHERE document_id = %L', d)),
                 'image/png facture.pdf', 'image/png, facture.pdf');
END $$;

CREATE FUNCTION test."F2-7 a file of 5 242 881 bytes is refused by the database"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is((t.run('aya', t.upload(format($q$convert_to('%%PDF-' || repeat('x', %s), 'UTF8')$q$, 5242881 - 5)))).code,
                 'SYNC-DOC-02', 'SYNC-DOC-02');
END $$;

-- The viewer's "Can't preview this file" is a UI test; here, the file is kept and attachable.
CREATE FUNCTION test."F2-8 an encrypted or broken PDF is stored and attachable"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  enc uuid := t.must('aya', t.upload(format('%L::bytea', '%PDF-1.7' || chr(10) || '/Encrypt 5 0 R trailer'), 'locked.pdf'));
  bad uuid := t.must('aya', t.upload($q$decode('255044462d00ff00', 'hex')$q$, 'broken.pdf'));
BEGIN
  RETURN NEXT is((SELECT string_agg(mime, ' ') FROM core.document WHERE id IN (enc, bad)), 'application/pdf application/pdf', 'stored as PDFs');
  RETURN NEXT is((t.make_draft(enc, 'PUR_CASH', t.buy_params('2025-06-10'))).code, NULL, 'the encrypted one is attached');
  RETURN NEXT is((t.make_draft(bad, 'PUR_CASH', t.buy_params('2025-06-11'))).code, NULL, 'the broken one too');
  RETURN NEXT is(t.state(enc) || ' ' || t.state(bad), 'drafted drafted', 'both drafted');
END $$;

CREATE FUNCTION test."F2-9 an item lists every draft and entry of its document once"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d   uuid := t.doc('nine');
  r   json := (t.make_invoice(d, 'F-9')).value::json;
  pay uuid := t.must('aya', format('SELECT core.draft_from_template(''SUPP_PAY'', %L)',
                jsonb_build_object('date', '2025-06-20', 'party_id', t.party('Atlas'), 'piece_ref', 'VIR-9', 'amount', 360)))::uuid;
  links text := format('SELECT string_agg(coalesce(ref, ''draft'') || '' '' || status, '', '' ORDER BY status, draft_id) FROM inbox.v_item_link WHERE document_id = %L', d);
  e   bigint;
BEGIN
  -- attached in the draft editor (C7.4)
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET document_id = %L WHERE id = %L', d, pay));
  RETURN NEXT is((SELECT count(*) FROM inbox.v_item_link WHERE document_id = d), 2::bigint, 'two drafts');
  RETURN NEXT bag_eq(format('SELECT draft_id FROM inbox.v_item_link WHERE document_id = %L', d),
                     format('VALUES (%L::uuid), (%L::uuid)', r ->> 'draft_id', pay), 'the invoice''s and the payment''s');
  e := t.post_as((r ->> 'draft_id')::uuid);
  RETURN NEXT is(t.must('omar', links), 'draft draft, ' || (SELECT ref FROM core.entry WHERE id = e) || ' posted',
                 'once posted, the invoice is its entry alone; the payment draft stays');
  RETURN NEXT is(t.state(d), 'posted', 'posted');
END $$;

CREATE FUNCTION test."F2-10 a dismissed item stays dismissed when its draft is discarded"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.doc('ten');
  x uuid := (t.make_draft(d, 'PUR_CASH', t.buy_params('2025-06-10'))).value::uuid;
BEGIN
  RETURN NEXT is((t.dismiss(d, 'Sent twice by the supplier')).value, 'dismissed', 'dismissed while drafted');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', x));
  RETURN NEXT is(t.state(d), 'dismissed', 'still dismissed');
  x := t.must('aya', format('SELECT inbox.make_draft(%L, ''PUR_CASH'', %L)', d, t.buy_params('2025-06-11')));
  RETURN NEXT is(t.state(d), 'dismissed', 'even with a new draft');
  PERFORM t.must('aya', format('SELECT core.draft_discard(%L)', x));
  PERFORM t.must('aya', format('SELECT inbox.restore(%L)', d));
  RETURN NEXT is(t.state(d), 'new', 'restored with its drafts discarded: new');
  x := (t.make_draft(d, 'PUR_CASH', t.buy_params('2025-06-12'))).value::uuid;
  PERFORM t.dismiss(d, 'Paid by the owner');
  PERFORM t.post_as(x);
  RETURN NEXT is(t.state(d), 'dismissed', 'even once its draft is posted');
END $$;

CREATE FUNCTION test."F2-11 an uploaded document is a new item with no other call"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.doc('eleven');
  q text := format('SELECT state FROM inbox.v_item WHERE document_id = %L', d);
BEGIN
  RETURN NEXT is(t.must('aya', q), 'new', 'new');
  RETURN NEXT is(t.must('ilyas', q) || ' ' || t.must('omar', q), 'new new', 'books readers read it');
  RETURN NEXT is((t.run('admin', q)).code, '42501', 'the sysadmin does not');
END $$;

CREATE FUNCTION test."F2-12 the attachment alone links a draft to an item"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  a uuid := t.doc('twelve-a');
  b uuid := t.doc('twelve-b');
  x uuid := (t.make_draft(a, 'PUR_CASH', t.buy_params('2025-06-10'))).value::uuid;
BEGIN
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET document_id = %L WHERE id = %L', b, x));
  RETURN NEXT is(t.state(a) || ' ' || t.state(b), 'new drafted', 'changed: A new, B drafted');
  PERFORM t.must('aya', format('UPDATE core.draft_entry SET document_id = NULL WHERE id = %L', x));
  RETURN NEXT is(t.state(b), 'new', 'removed: B new');
END $$;

CREATE FUNCTION test."F2-13 the inbox makes no invoice or payment as a plain draft"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d      uuid := t.doc('thirteen');
  drafts bigint := (SELECT count(*) FROM core.draft_entry);
  tpl    text;
BEGIN
  RETURN NEXT is((t.make_draft(d, 'PUR_EXP', t.buy_params('2025-06-10'))).code, 'SYNC-INB-02', 'PUR_EXP');
  FOREACH tpl IN ARRAY ARRAY['SALE', 'SUPP_PAY', 'CUST_PAY', 'PUR_CREDIT', 'ADVANCE_APPLY'] LOOP
    RETURN NEXT is((t.make_draft(d, tpl, t.buy_params('2025-06-10', '6131', 100, '{"amount": 10}'))).code, 'SYNC-INB-02', tpl);
  END LOOP;
  -- a template that allows an account under 4411 by its parameter
  PERFORM t.must('ilyas', t.publish('OWED', jsonb_build_array(t.line('D', '{expense:6}', 'ht'), t.line('C', '{owed:44}', 'ht', true))));
  RETURN NEXT is((t.make_draft(d, 'OWED', '{}')).code, 'SYNC-INB-02', 'a line allowed on 44');
  -- a cash journal on 4411: the template passes, the lines it gives do not
  INSERT INTO core.journal (code, label, kind, account_no) VALUES ('OWE', 'Owed', 'cash', '4411');
  RETURN NEXT is((t.make_draft(d, 'PUR_CASH', t.buy_params('2025-06-10', '6131', 100, '{"journal": "OWE"}'))).code, 'SYNC-INB-02',
                 'PUR_CASH through a journal on 4411');
  RETURN NEXT is((SELECT count(*) FROM core.draft_entry), drafts, 'no draft left behind');

  RETURN NEXT is((t.make_draft(d, 'PUR_CASH', t.buy_params('2025-06-10'))).code, NULL, 'PUR_CASH');
  RETURN NEXT is((t.make_draft(d, 'PUR_ASSET', t.asset_params('2025-06-10'))).code, NULL, 'PUR_ASSET');
  RETURN NEXT is((SELECT string_agg(template_code, ' ' ORDER BY template_code) FROM core.draft_entry WHERE document_id = d),
                 'PUR_ASSET PUR_CASH', 'two drafts on the item');
  RETURN NEXT is((t.make_invoice(d, 'F-13', '{"kind": "sale"}')).code, 'SYNC-INB-02', 'make_invoice of kind sale');
  RETURN NEXT is((t.make_invoice(d, 'F-13', '{"kind": "purchase_credit"}')).code, 'SYNC-INB-02', 'nor a credit note');
  RETURN NEXT is((t.make_invoice(d, 'F-13', '{"kind": null}')).code, NULL, 'no kind: a purchase');
END $$;

CREATE FUNCTION test."F2-14 dismiss needs a reason; dismissing twice or restoring twice writes nothing"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d     uuid := t.doc('fourteen');
  audit text := format('SELECT string_agg(concat_ws('' '', action, before ->> ''state'', after ->> ''state'', reason), '', '' ORDER BY id)
                          FROM core.audit_log WHERE object_type = ''document'' AND object_id = %L', d);
BEGIN
  RETURN NEXT is((t.run('aya', format('SELECT inbox.dismiss(%L, NULL)', d))).code, 'SYNC-INB-01', 'no reason');
  RETURN NEXT is((t.dismiss(d, 'ab')).code, 'SYNC-INB-01', '2 characters');
  RETURN NEXT is((t.dismiss(d, '  ab  ')).code, 'SYNC-INB-01', '2 characters in spaces');
  RETURN NEXT is((t.dismiss(d, E'\t\t\n')).code, 'SYNC-INB-01', 'tabs and a line break');
  RETURN NEXT is((t.dismiss(d, 'abc')).value, 'dismissed', '3 characters');
  RETURN NEXT is(t.must('omar', format('SELECT state || '' '' || dismiss_reason || '' '' || dismissed_by_name FROM inbox.v_item WHERE document_id = %L', d)),
                 'dismissed abc Aya', 'state, reason and by whom');
  RETURN NEXT is((t.dismiss(d, 'again')).value, 'dismissed', 'dismissing again returns the state');
  RETURN NEXT is(t.events(d), 1::bigint, 'and writes no event');
  RETURN NEXT is((t.run('aya', format('SELECT inbox.restore(%L)', d))).value, 'new', 'restored with no reason: its computed state');
  RETURN NEXT is((t.run('aya', format('SELECT inbox.restore(%L)', d))).value, 'new', 'restoring again returns the state');
  RETURN NEXT is(t.events(d), 2::bigint, 'and writes no event');
  RETURN NEXT is(t.must('omar', audit), 'inbox_dismiss new dismissed abc, inbox_restore dismissed new', 'one audit row each');
  PERFORM t.make_draft(d, 'PUR_CASH', t.buy_params('2025-06-10'));
  PERFORM t.dismiss(d, 'Not ours');
  RETURN NEXT is((t.run('aya', format('SELECT inbox.restore(%L)', d))).value, 'drafted', 'restored while drafted: drafted');
  RETURN NEXT is((t.run('aya', format('UPDATE inbox.item_event SET reason = ''x'' WHERE document_id = %L', d))).code, '42501', 'events cannot be edited');
  RETURN NEXT is((t.run('aya', format('SELECT inbox.dismiss(%L, ''abc'')', gen_random_uuid()))).code, 'P0002', 'an unknown document');
END $$;

-- migrate-only check of the plugin's place: its reads, its one call into inv.
CREATE FUNCTION test."F2-16 the inbox reaches only what its studs give"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT ok(NOT has_column_privilege('sync_inbox', 'core.document', 'content', 'SELECT'), 'never the file''s bytes');
  RETURN NEXT is((SELECT string_agg(p.oid::regprocedure::text, ' ' ORDER BY 1) FROM pg_proc p
                   WHERE p.pronamespace = 'inv'::regnamespace AND has_function_privilege('sync_inbox', p.oid, 'EXECUTE')),
                 'inv.invoice_create(jsonb)', 'in inv, only invoice_create');
  RETURN NEXT is((SELECT string_agg(c.relname || '.' || a.attname, ' ' ORDER BY c.relname, a.attname) FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid
                   WHERE c.relnamespace = 'inv'::regnamespace AND a.attnum > 0 AND has_column_privilege('sync_inbox', c.oid, a.attnum, 'SELECT')),
                 NULL, 'and reads no column of inv');
  RETURN NEXT is((SELECT count(*) FROM pg_policies WHERE schemaname = 'inv' AND 'sync_inbox' = ANY (roles)), 0::bigint, 'nor holds a policy there');
  RETURN NEXT is((SELECT string_agg(p.proname, ' ' ORDER BY p.proname) FROM pg_proc p
                   WHERE p.pronamespace = 'inbox'::regnamespace AND has_function_privilege('accountant', p.oid, 'EXECUTE')),
                 'dismiss item make_draft make_invoice restore screen suggest templates', 'the accountant''s functions');
  RETURN NEXT is((SELECT string_agg(r.role || ' ' || p.proname, ', ' ORDER BY r.role, p.proname) FROM pg_proc p, unnest(ARRAY['auditor', 'finance_manager', 'sysadmin']) r(role)
                   WHERE p.pronamespace = 'inbox'::regnamespace AND has_function_privilege(r.role, p.oid, 'EXECUTE')),
                 'auditor item, auditor screen, finance_manager item, finance_manager screen', 'the other books readers read, the sysadmin nothing');
END $$;

-- The screen of a state, as `who` reads it.
CREATE FUNCTION t.screen(state text, after uuid DEFAULT NULL, who text DEFAULT 'aya') RETURNS jsonb
  LANGUAGE sql
  RETURN t.must(who, format('SELECT inbox.screen(%L, %L)', state, after))::jsonb;

-- The names of the items of a page, in its order.
CREATE FUNCTION t.names(page jsonb) RETURNS text
  LANGUAGE sql
  RETURN (SELECT string_agg(r ->> 'filename', ' ' ORDER BY n) FROM jsonb_array_elements(page -> 'rows') WITH ORDINALITY x(r, n));

CREATE FUNCTION test."F2-17 the screen counts every state and pages one"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  had   jsonb := t.screen('new');
  p     jsonb;
  q     jsonb;
  ids   uuid[] := '{}';
  seen  text[];
  mid   uuid;
BEGIN
  FOR i IN 1..52 LOOP
    ids := ids || t.doc('page-' || i, 'aya', 'n' || lpad(i::text, 2, '0'));
  END LOOP;
  p := t.screen('new');
  RETURN NEXT is((p #>> '{counts,new}')::int, (had #>> '{counts,new}')::int + 52, 'all of them counted');
  RETURN NEXT is(jsonb_array_length(p -> 'rows') || ' ' || (p ->> 'state') || ' ' || (p ->> 'as_of'), '50 new ' || (SELECT core.today()), '50 a page, the state, the books'' day');
  RETURN NEXT is(p ->> 'next', p #>> '{rows,49,document_id}', 'next is the last of the page');
  -- between two pages: one more comes, the last of the first page is dismissed
  mid := t.doc('page-late', 'youssef', 'n99');
  PERFORM t.dismiss((p ->> 'next')::uuid, 'Not ours');
  q := t.screen('new', (p ->> 'next')::uuid);
  seen := string_to_array(t.names(p) || ' ' || t.names(q), ' ');
  RETURN NEXT is(cardinality(seen), (had #>> '{counts,new}')::int + 53, 'every one, the late one too');
  RETURN NEXT is(cardinality(seen), (SELECT count(DISTINCT x)::int FROM unnest(seen) x), 'each once');
  RETURN NEXT ok(array_position(seen, 'n01') < array_position(seen, 'n02') AND seen[cardinality(seen)] = 'n99', 'oldest first');
  RETURN NEXT is(q ->> 'next', NULL, 'no more');
  RETURN NEXT is(jsonb_array_length(t.screen('new', mid) -> 'rows'), 0, 'nothing after the last');

  PERFORM t.dismiss(ids[1], 'Not ours');
  p := t.screen('dismissed');
  RETURN NEXT ok((p #>> '{rows,0,received_at}')::timestamptz > (p #>> '{rows,1,received_at}')::timestamptz, 'the other states latest first');
  RETURN NEXT is((p #>> '{counts,dismissed}')::int, jsonb_array_length(p -> 'rows'), 'their count');
  RETURN NEXT is(t.names(t.screen('dismissed', (p #>> '{rows,0,document_id}')::uuid)), 'n01', 'after the first, the older one');

  PERFORM t.make_draft(ids[2], 'PUR_CASH', t.buy_params('2025-06-10'));
  PERFORM t.post_as((t.make_draft(ids[3], 'PUR_CASH', t.buy_params('2025-06-11'))).value::uuid);
  RETURN NEXT is(t.names(t.screen('drafted')) || ' ' || t.names(t.screen('posted')), 'n02 n03', 'drafted, posted');
  RETURN NEXT is(t.screen('drafted', NULL, 'ilyas') - 'read_at' - 'rows', t.screen('drafted', NULL, 'omar') - 'read_at' - 'rows', 'the books readers read the same');

  RETURN NEXT is((t.run('aya', 'SELECT inbox.screen(''lost'')')).code, '22023', 'no such state');
  RETURN NEXT is((t.run('aya', 'SELECT inbox.screen(NULL)')).code, '22023', 'nor none');
  RETURN NEXT is((t.run('aya', format('SELECT inbox.screen(''new'', %L)', gen_random_uuid()))).code, 'P0002', 'a key of no document');
  RETURN NEXT is((t.run('admin', 'SELECT inbox.screen()')).code, '42501', 'not the sysadmin');
END $$;

CREATE FUNCTION test."F2-18 an item gives its drafts and what its reader may do"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d    uuid := t.doc('item', 'aya', 'mine.pdf');
  read text := format('SELECT inbox.item(%L)', d);
  i    jsonb := t.must('aya', read)::jsonb;
  r    json;
  x    uuid;
  e    bigint;
BEGIN
  RETURN NEXT is(i ->> 'filename' || ' ' || (i ->> 'state') || ' ' || (i ->> 'received_by_name') || ' ' || (i ->> 'links'), 'mine.pdf new Aya []', 'a new item');
  RETURN NEXT is(i ->> 'mine' || ' ' || (t.must('youssef', read)::jsonb ->> 'mine') || ' ' || (t.must('ilyas', read)::jsonb ->> 'mine'), 'true false false', 'its uploader alone may dismiss it');
  r := (t.make_invoice(d, 'F-18')).value::json;
  x := (t.make_draft(d, 'PUR_CASH', t.buy_params('2025-06-05'), 'youssef')).value;
  i := t.must('aya', read)::jsonb;
  RETURN NEXT is((SELECT string_agg(concat_ws(' ', l ->> 'key', l ->> 'status', l ->> 'piece_ref', l ->> 'maker', l ->> 'date'), ', ' ORDER BY n) FROM jsonb_array_elements(i -> 'links') WITH ORDINALITY y(l, n)),
                 format('d%s draft P-2025-06-05 Youssef 2025-06-05, d%s draft F-18 Aya 2025-06-10', x, r ->> 'draft_id'), 'its two drafts, by date');
  e := t.post_as((r ->> 'draft_id')::uuid);
  i := t.must('omar', read)::jsonb;
  RETURN NEXT is(i ->> 'state' || ' ' || (i #>> '{links,1,key}') || ' ' || (i #>> '{links,1,ref}') || ' ' || (i #>> '{links,1,status}'),
                 'posted e' || e || ' ' || (SELECT ref FROM core.entry WHERE id = e) || ' posted', 'posted: the entry in its place');
  PERFORM t.dismiss(d, 'Twice');
  i := t.must('ilyas', read)::jsonb;
  RETURN NEXT is(i ->> 'dismiss_reason' || ' ' || (i ->> 'dismissed_by_name'), 'Twice Aya', 'why and by whom');
  PERFORM t.must('aya', format('SELECT inbox.restore(%L)', d));
  i := t.must('ilyas', read)::jsonb;
  RETURN NEXT is((i ->> 'dismiss_reason') IS NULL AND (i ->> 'dismissed_by_name') IS NULL, true, 'restored: neither');
  PERFORM t.must('admin', format('SELECT core.user_set_active(%L, false, ''Left'')', t.uid('aya')));
  RETURN NEXT is(t.must('youssef', read)::jsonb ->> 'mine' || ' ' || (t.must('ilyas', read)::jsonb ->> 'mine'), 'true false', 'once she is inactive, any accountant');
  RETURN NEXT is((t.run('youssef', format('SELECT inbox.item(%L)', gen_random_uuid()))).code, 'P0002', 'an unknown document');
END $$;

CREATE FUNCTION test."F2-19 the kinds an item can make"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  kinds text := 'SELECT string_agg(x, '' '' ORDER BY n) FROM inbox.templates() WITH ORDINALITY y(x, n)';
  d     uuid := t.doc('kinds');
  k     text;
BEGIN
  RETURN NEXT is(t.must('aya', kinds), 'PUR_EXP PUR_CASH PUR_ASSET BANK_FEE', 'the seeded ones, in this order');
  PERFORM t.must('ilyas', t.publish('AAA', jsonb_build_array(t.line('D', '{expense:6}', 'ht'), t.line('D', '34552', 'tva'), t.line('C', '5161', 'ttc', true)), 'CAI'));
  PERFORM t.must('ilyas', t.publish('OWED', jsonb_build_array(t.line('D', '{expense:6}', 'ht'), t.line('C', '{owed:44}', 'ht', true))));
  RETURN NEXT is(t.must('aya', kinds), 'PUR_EXP PUR_CASH PUR_ASSET BANK_FEE AAA', 'an added one after them; not one that can post to 4411');
  FOREACH k IN ARRAY ARRAY['PUR_CASH', 'PUR_ASSET', 'BANK_FEE', 'AAA'] LOOP
    RETURN NEXT is((t.make_draft(d, k, CASE k WHEN 'PUR_ASSET' THEN t.asset_params('2025-06-10') ELSE t.buy_params('2025-06-10') END)).code, NULL, k || ' makes its draft');
  END LOOP;
  PERFORM t.must('ilyas', 'SELECT core.template_retire(''PUR_CASH'')');
  RETURN NEXT is(t.must('aya', kinds), 'PUR_EXP PUR_ASSET BANK_FEE AAA', 'a retired one is gone');
  RETURN NEXT is((t.run('ilyas', 'SELECT inbox.templates()')).code, '42501', 'only for the accountant');
END $$;
