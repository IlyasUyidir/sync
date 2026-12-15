-- migrate:up

-- Fixes to the inbox after review. Rules: docs/build/features/inbox.md.

-- C16.12 (inbox finds the draft of the invoice it made through core, so it reads no row of inv)
DROP POLICY sync_inbox_select ON inv.invoice;
REVOKE SELECT ON inv.invoice FROM sync_inbox;

SET LOCAL ROLE sync_inbox;

-- F2.18, R.4 (the item's lock first, then the uploader and the state, so both are read as they are once it is held)
CREATE OR REPLACE FUNCTION inbox.take(document_id uuid, me uuid) RETURNS text
  LANGUAGE plpgsql
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_by    uuid;
  v_state text;
BEGIN
  PERFORM inbox.item_of(take.document_id);
  PERFORM pg_advisory_xact_lock(hashtext('inbox_item:' || take.document_id));
  SELECT d.created_by INTO v_by FROM core.document d WHERE d.id = take.document_id;
  IF v_by IS DISTINCT FROM take.me
     AND EXISTS (SELECT 1 FROM core.user_directory u WHERE u.id = v_by AND u.active) THEN
    PERFORM inbox.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  SELECT i.state INTO v_state FROM inbox.v_item i WHERE i.document_id = take.document_id;
  RETURN v_state;
END
$$;

-- F2.6, F2.18 (accountant, the uploader); returns the item's state.
CREATE OR REPLACE FUNCTION inbox.dismiss(document_id uuid, reason text) RETURNS text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me     uuid;
  v_reason text := regexp_replace(dismiss.reason, '^[[:space:]]+|[[:space:]]+$', '', 'g');
  v_state  text;
  v_id     bigint;
BEGIN
  v_me := core.me_as('accountant');
  -- F2.6
  IF length(coalesce(v_reason, '')) < 3 THEN
    PERFORM inbox.raise('SYNC-INB-01', 'A reason is required to dismiss');
  END IF;
  v_state := inbox.take(dismiss.document_id, v_me);
  -- F2.18
  IF v_state = 'dismissed' THEN
    RETURN v_state;
  END IF;
  INSERT INTO inbox.item_event (document_id, kind, reason, created_by)
  VALUES (dismiss.document_id, 'dismiss', v_reason, v_me)
  RETURNING id INTO v_id;
  PERFORM core.audit('plugin', 'inbox_dismiss', 'document', dismiss.document_id::text,
                     jsonb_build_object('state', v_state), jsonb_build_object('state', 'dismissed', 'event_id', v_id), v_reason);
  RETURN 'dismissed';
END
$$;

-- F2.9, F2.19 (accountant)
CREATE OR REPLACE FUNCTION inbox.suggest(party_id uuid, OUT template_code text, OUT account_no text, OUT based_on int)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_kind  text;
  v_entry bigint;
  v_side  char(1);
  v_pre   text;
BEGIN
  PERFORM core.me_as('accountant');
  SELECT p.kind INTO v_kind FROM core.party p WHERE p.id = suggest.party_id;
  IF v_kind IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  -- F2.9 (entries an item can make for this party: a purchase invoice, C6.19, for a supplier, or a template
  -- make_draft takes; reversals and reversed entries do not count; latest by entry date)
  WITH last AS (
    SELECT e.id, e.template_code, row_number() OVER (ORDER BY e.entry_date DESC, e.id DESC) AS n
      FROM core.entry e
     WHERE EXISTS (SELECT 1 FROM core.entry_line l WHERE l.entry_id = e.id AND l.party_id = suggest.party_id)
       AND e.reverses_entry_id IS NULL
       AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)
       AND EXISTS (SELECT 1 FROM core.template t WHERE t.code = e.template_code AND t.active)
       AND ((e.template_code = 'PUR_EXP' AND v_kind IN ('supplier', 'both')) OR NOT inbox.template_on_flow(e.template_code))
     ORDER BY e.entry_date DESC, e.id DESC
     LIMIT 3)
  SELECT l.template_code, count(*), (array_agg(l.id ORDER BY l.n))[1]
    INTO template_code, based_on, v_entry
    FROM last l
   GROUP BY l.template_code
   ORDER BY count(*) DESC, min(l.n)
   LIMIT 1;
  based_on := coalesce(based_on, 0);
  IF v_entry IS NULL THEN
    RETURN;
  END IF;
  -- The account last used: the first parameter line of the template's active version (an account it still takes),
  -- found in that entry on the same side and under the same prefix, and not one of the entry's fixed accounts.
  SELECT tl.side, tl.allowed_prefix INTO v_side, v_pre
    FROM core.template t JOIN core.template_line tl ON tl.template_code = t.code AND tl.template_version = t.version
   WHERE t.code = suggest.template_code AND t.active AND tl.account_source = 'param'
   ORDER BY tl.line_no LIMIT 1;
  SELECT l.account_no INTO account_no
    FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id
   WHERE l.entry_id = v_entry AND starts_with(l.account_no, v_pre)
     AND CASE v_side WHEN 'D' THEN l.debit > 0 ELSE l.credit > 0 END
     AND NOT EXISTS (SELECT 1 FROM core.template_line f
                      WHERE f.template_code = e.template_code AND f.template_version = e.template_version
                        AND f.account_source = 'fixed' AND f.account_no = l.account_no)
   ORDER BY l.line_no LIMIT 1;
END
$$;

-- F2.11, F2.12, F2.21 (accountant, any); a missing kind is a purchase.
CREATE OR REPLACE FUNCTION inbox.make_invoice(document_id uuid, invoice jsonb, OUT invoice_id uuid, OUT draft_id uuid)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  PERFORM core.me_as('accountant');
  PERFORM inbox.item_of(make_invoice.document_id);
  IF jsonb_typeof(make_invoice.invoice) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'invoice must be an object';
  END IF;
  -- F2.11
  IF coalesce(make_invoice.invoice ->> 'kind', 'purchase') <> 'purchase' THEN
    PERFORM inbox.raise('SYNC-INB-02', 'Use an invoice or payment for this document');
  END IF;
  -- F2.12
  invoice_id := inv.invoice_create(make_invoice.invoice
                  || jsonb_build_object('kind', 'purchase', 'document_id', make_invoice.document_id));
  -- C16.12 (its draft carries the invoice id under the inv meta key, C16.4)
  SELECT d.id INTO draft_id FROM core.draft_entry d
   WHERE d.document_id = make_invoice.document_id AND d.meta -> 'inv' ->> 'invoice_id' = invoice_id::text;
END
$$;

RESET ROLE;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA inbox FROM PUBLIC;

-- migrate:down
