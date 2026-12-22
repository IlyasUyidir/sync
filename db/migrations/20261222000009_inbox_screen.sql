-- migrate:up

-- What the Inbox screen reads (F2.23 to F2.25). Rules: docs/build/features/inbox.md.
-- The two reads run as their caller, so a reader sees what row security gives them (F2.17).

SET LOCAL ROLE sync_inbox;

-- F2.24
CREATE FUNCTION inbox.item(document_id uuid) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me   json := core.whoami();
  v_item json;
BEGIN
  SELECT json_build_object(
           'document_id', i.document_id, 'filename', i.filename, 'mime', i.mime, 'received_at', i.received_at,
           'received_by', i.received_by, 'received_by_name', i.received_by_name, 'state', i.state,
           -- F2.18, R.4 (what inbox.take lets the caller do)
           'mine', v_me ->> 'role' = 'accountant' AND (i.received_by IS NOT DISTINCT FROM (v_me #>> '{user,id}')::uuid
                    OR NOT EXISTS (SELECT 1 FROM core.user_directory u WHERE u.id = i.received_by AND u.active)),
           'dismiss_reason', CASE WHEN i.state = 'dismissed' THEN i.dismiss_reason END,
           'dismissed_by_name', CASE WHEN i.state = 'dismissed' THEN i.dismissed_by_name END,
           -- F2.13
           'links', (SELECT coalesce(json_agg(json_build_object(
                              'key', CASE WHEN l.entry_id IS NULL THEN 'd' || l.draft_id ELSE 'e' || l.entry_id END,
                              'ref', l.ref, 'status', l.status, 'date', l.entry_date, 'label', l.label, 'piece_ref', l.piece_ref, 'maker', l.maker)
                              ORDER BY l.entry_date, l.entry_id NULLS LAST, l.draft_id), '[]')
                       FROM inbox.v_item_link l WHERE l.document_id = i.document_id))
    INTO v_item
    FROM inbox.v_item i WHERE i.document_id = item.document_id;
  IF v_item IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such document';
  END IF;
  RETURN v_item;
END
$$;

-- F2.23
CREATE FUNCTION inbox.screen(state text DEFAULT 'new', after uuid DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_page   int := 50;
  v_at     timestamptz;
  v_oldest boolean := screen.state = 'new';
  v_counts json;
  v_ids    uuid[];
BEGIN
  IF screen.state IS NULL OR screen.state NOT IN ('new', 'drafted', 'posted', 'dismissed') THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'state must be new, drafted, posted or dismissed';
  END IF;
  IF screen.after IS NOT NULL THEN
    SELECT i.received_at INTO v_at FROM inbox.v_item i WHERE i.document_id = screen.after;
    IF v_at IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such document';
    END IF;
  END IF;
  -- the state of every item, read once
  WITH i AS MATERIALIZED (SELECT v.document_id, v.received_at, v.state FROM inbox.v_item v),
  -- one more than a page: whether another follows
  p AS (
    SELECT i.document_id, row_number() OVER () AS n
      FROM (SELECT i.document_id FROM i
             WHERE i.state = screen.state
               AND (v_at IS NULL OR CASE WHEN v_oldest THEN (i.received_at, i.document_id) > (v_at, screen.after)
                                         ELSE (i.received_at, i.document_id) < (v_at, screen.after) END)
             ORDER BY CASE WHEN v_oldest THEN i.received_at END, CASE WHEN v_oldest THEN i.document_id END, i.received_at DESC, i.document_id DESC
             LIMIT v_page + 1) i)
  SELECT (SELECT json_build_object('new', count(*) FILTER (WHERE i.state = 'new'), 'drafted', count(*) FILTER (WHERE i.state = 'drafted'),
                                   'posted', count(*) FILTER (WHERE i.state = 'posted'), 'dismissed', count(*) FILTER (WHERE i.state = 'dismissed')) FROM i),
         (SELECT array_agg(p.document_id ORDER BY p.n) FROM p)
    INTO v_counts, v_ids;
  RETURN json_build_object(
    'as_of', core.today(), 'read_at', now(), 'state', screen.state, 'counts', v_counts,
    'rows', (SELECT coalesce(json_agg(inbox.item(x.id) ORDER BY x.n), '[]') FROM unnest(v_ids[1:v_page]) WITH ORDINALITY x(id, n)),
    'next', CASE WHEN cardinality(v_ids) > v_page THEN v_ids[v_page] END);
END
$$;

-- F2.25 (the purchase invoice first, then what make_draft takes; not what the TVA and Invoices screens make)
CREATE FUNCTION inbox.templates() RETURNS SETOF text
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
BEGIN
  PERFORM core.me_as('accountant');
  RETURN QUERY
    SELECT t.code FROM core.template t
     WHERE t.active AND t.code NOT IN ('TVA_PAY', 'CUST_ADVANCE')
       AND (t.code = 'PUR_EXP' OR NOT inbox.template_on_flow(t.code))
     ORDER BY array_position(ARRAY['PUR_EXP', 'PUR_CASH', 'PUR_ASSET', 'BANK_FEE'], t.code), t.code;
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION inbox.item(uuid), inbox.screen(text, uuid), inbox.templates() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION inbox.item(uuid), inbox.screen(text, uuid) TO accountant, finance_manager, auditor;
GRANT EXECUTE ON FUNCTION inbox.templates() TO accountant;

-- migrate:down
