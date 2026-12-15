-- migrate:up

-- Incoming documents. Rules: docs/build/features/inbox.md.
-- Objects belong to sync_inbox; functions run as sync_inbox and reach core through its studs (C16.1): reads (C16.2)
-- and drafts (C16.3), and inv only through inv.invoice_create (C16.12), so this migration comes after inv's.

CREATE SCHEMA inbox AUTHORIZATION sync_inbox;
GRANT USAGE ON SCHEMA inbox TO accountant, finance_manager, auditor;

-- ---------------------------------------------------------------- reads of core (stud 1)

-- C16.2 (never the file's bytes)
GRANT SELECT (id, filename, mime, size_bytes, created_at, created_by) ON core.document TO sync_inbox;
GRANT REFERENCES (id) ON core.document TO sync_inbox;
GRANT SELECT ON core.entry, core.entry_line, core.draft_entry, core.draft_line, core.party, core.journal,
  core.template, core.template_line
  TO sync_inbox;
CREATE POLICY sync_inbox_select ON core.document      FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.entry         FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.entry_line    FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.draft_entry   FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.draft_line    FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.party         FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.journal       FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.template      FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_select ON core.template_line FOR SELECT TO sync_inbox USING (true);
-- C16.16
GRANT EXECUTE ON FUNCTION core.draft_from_template(text, jsonb) TO sync_inbox;

-- C16.12 (inbox → inv: the call, and the draft of the invoice it made)
GRANT USAGE ON SCHEMA inv TO sync_inbox;
GRANT SELECT (id, draft_id) ON inv.invoice TO sync_inbox;
CREATE POLICY sync_inbox_select ON inv.invoice FOR SELECT TO sync_inbox USING (true);
GRANT EXECUTE ON FUNCTION inv.invoice_create(jsonb) TO sync_inbox;

SET LOCAL ROLE sync_inbox;

-- ---------------------------------------------------------------- tables

-- F2.5, F2.6 (append-only). No foreign key to core.app_user, as in bank and close: created_by is core.me().
CREATE TABLE inbox.item_event (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  document_id  uuid NOT NULL REFERENCES core.document,
  kind         text NOT NULL CHECK (kind IN ('dismiss', 'restore')),
  reason       text,
  created_at   timestamptz NOT NULL DEFAULT clock_timestamp(),
  created_by   uuid NOT NULL,
  CHECK (kind <> 'dismiss' OR length(btrim(coalesce(reason, ''))) >= 3),
  CHECK (kind <> 'restore' OR reason IS NULL)
);
CREATE INDEX item_event_document ON inbox.item_event (document_id, id);

-- ---------------------------------------------------------------- grants

-- G7.5
REVOKE UPDATE, DELETE, TRUNCATE ON inbox.item_event FROM sync_inbox;
-- R.35, F2.17
GRANT SELECT ON inbox.item_event TO accountant, finance_manager, auditor;

-- ---------------------------------------------------------------- row security

ALTER TABLE inbox.item_event ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- sync_inbox is reached only through functions that check their caller with core.me().
-- R.35, R.42
CREATE POLICY sync_inbox_select      ON inbox.item_event FOR SELECT TO sync_inbox USING (true);
CREATE POLICY sync_inbox_insert      ON inbox.item_event FOR INSERT TO sync_inbox WITH CHECK (true);
CREATE POLICY accountant_select      ON inbox.item_event FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON inbox.item_event FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select         ON inbox.item_event FOR SELECT TO auditor USING (true);

-- ---------------------------------------------------------------- views

-- F2.3, F2.4, F2.5, F2.7, F2.17. Read with the reader's rights (R.43): books readers, as core.document (R.34).
-- The inbox functions read an item's state here too, so there is one definition of it.
CREATE VIEW inbox.v_item WITH (security_invoker = true) AS
  SELECT d.id AS document_id, d.filename, d.mime, d.size_bytes,
         d.created_at AS received_at, d.created_by AS received_by, rb.full_name AS received_by_name,
         -- F2.4, F2.7
         CASE WHEN ev.kind = 'dismiss' THEN 'dismissed'
              WHEN EXISTS (SELECT 1 FROM core.entry e WHERE e.document_id = d.id) THEN 'posted'
              WHEN EXISTS (SELECT 1 FROM core.draft_entry x
                            WHERE x.document_id = d.id AND x.status IN ('draft', 'submitted', 'rejected')) THEN 'drafted'
              ELSE 'new' END AS state,
         ds.reason AS dismiss_reason, ds.created_by AS dismissed_by, db.full_name AS dismissed_by_name,
         ds.created_at AS dismissed_at
    FROM core.document d
    LEFT JOIN LATERAL (SELECT e.kind FROM inbox.item_event e WHERE e.document_id = d.id ORDER BY e.id DESC LIMIT 1) ev ON true
    LEFT JOIN LATERAL (SELECT e.reason, e.created_by, e.created_at FROM inbox.item_event e
                        WHERE e.document_id = d.id AND e.kind = 'dismiss' ORDER BY e.id DESC LIMIT 1) ds ON true
    LEFT JOIN core.user_directory rb ON rb.id = d.created_by
    LEFT JOIN core.user_directory db ON db.id = ds.created_by;

-- F2.13, F2.22 (a posted draft is listed as its entry, so each appears once)
CREATE VIEW inbox.v_item_link WITH (security_invoker = true) AS
  SELECT x.document_id, x.id AS draft_id, NULL::bigint AS entry_id, NULL::text AS ref, x.status::text AS status,
         x.journal_code, x.entry_date, x.label, x.piece_ref, x.created_by, mk.full_name AS maker
    FROM core.draft_entry x
    LEFT JOIN core.user_directory mk ON mk.id = x.created_by
   WHERE x.document_id IS NOT NULL AND x.status IN ('draft', 'submitted', 'rejected')
  UNION ALL
  SELECT e.document_id, e.draft_id, e.id, e.ref, 'posted',
         e.journal_code, e.entry_date, e.label, e.piece_ref, e.created_by, mk.full_name
    FROM core.entry e
    LEFT JOIN core.user_directory mk ON mk.id = e.created_by
   WHERE e.document_id IS NOT NULL;

GRANT SELECT ON inbox.v_item, inbox.v_item_link TO accountant, finance_manager, auditor;

-- ---------------------------------------------------------------- helpers

-- G6.3 (the HTTP status of each code inbox raises)
CREATE FUNCTION inbox.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = inbox, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

-- F2.11, N.8 (an account, or a template's allowed prefix, that can land on 3421 or 4411 or under them)
CREATE FUNCTION inbox.on_flow(x text) RETURNS boolean
  LANGUAGE sql IMMUTABLE
  SET search_path = inbox, pg_temp
  RETURN x IS NOT NULL AND (starts_with(x, '3421') OR starts_with('3421', x) OR starts_with(x, '4411') OR starts_with('4411', x));

-- F2.11 (a line of the template's active version on 3421 or 4411: fixed, allowed by its parameter, or its journal's)
CREATE FUNCTION inbox.template_on_flow(code text) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = inbox, pg_temp
  RETURN EXISTS (SELECT 1 FROM core.template t
                   JOIN core.template_line l ON l.template_code = t.code AND l.template_version = t.version
                   LEFT JOIN core.journal j ON j.code = t.journal_code
                  WHERE t.code = template_on_flow.code AND t.active
                    AND inbox.on_flow(CASE l.account_source WHEN 'fixed' THEN l.account_no
                                                            WHEN 'param' THEN l.allowed_prefix ELSE j.account_no END));

-- The document of an item; no_data_found when there is none (G6.1).
CREATE FUNCTION inbox.item_of(document_id uuid) RETURNS uuid
  LANGUAGE plpgsql STABLE
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_id uuid;
BEGIN
  SELECT d.id INTO v_id FROM core.document d WHERE d.id = item_of.document_id;
  IF v_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such document';
  END IF;
  RETURN v_id;
END
$$;

-- F2.18, R.4 (the uploader, or any accountant when the uploader is inactive or unknown),
-- then the item's lock, taken before its state is read.
CREATE FUNCTION inbox.take(document_id uuid, me uuid) RETURNS text
  LANGUAGE plpgsql
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_by    uuid;
  v_state text;
BEGIN
  PERFORM inbox.item_of(take.document_id);
  SELECT d.created_by INTO v_by FROM core.document d WHERE d.id = take.document_id;
  IF v_by IS DISTINCT FROM take.me
     AND EXISTS (SELECT 1 FROM core.user_directory u WHERE u.id = v_by AND u.active) THEN
    PERFORM inbox.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('inbox_item:' || take.document_id));
  -- A new statement after the lock: it sees what the transaction that held it committed.
  SELECT i.state INTO v_state FROM inbox.v_item i WHERE i.document_id = take.document_id;
  RETURN v_state;
END
$$;

-- ---------------------------------------------------------------- dismiss and restore

-- F2.6, F2.18 (accountant, the uploader); returns the item's state.
CREATE FUNCTION inbox.dismiss(document_id uuid, reason text) RETURNS text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me     uuid;
  v_reason text := btrim(dismiss.reason);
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

-- F2.6, F2.18 (accountant, the uploader); returns the item's state.
CREATE FUNCTION inbox.restore(document_id uuid) RETURNS text
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me    uuid;
  v_state text;
  v_id    bigint;
BEGIN
  v_me := core.me_as('accountant');
  v_state := inbox.take(restore.document_id, v_me);
  -- F2.18
  IF v_state <> 'dismissed' THEN
    RETURN v_state;
  END IF;
  INSERT INTO inbox.item_event (document_id, kind, created_by)
  VALUES (restore.document_id, 'restore', v_me)
  RETURNING id INTO v_id;
  SELECT i.state INTO v_state FROM inbox.v_item i WHERE i.document_id = restore.document_id;
  PERFORM core.audit('plugin', 'inbox_restore', 'document', restore.document_id::text,
                     jsonb_build_object('state', 'dismissed'), jsonb_build_object('state', v_state, 'event_id', v_id), NULL);
  RETURN v_state;
END
$$;

-- ---------------------------------------------------------------- suggestion

-- F2.9, F2.19 (accountant)
CREATE FUNCTION inbox.suggest(party_id uuid, OUT template_code text, OUT account_no text, OUT based_on int)
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_entry bigint;
  v_pre   text;
BEGIN
  PERFORM core.me_as('accountant');
  IF NOT EXISTS (SELECT 1 FROM core.party p WHERE p.id = suggest.party_id) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such party';
  END IF;
  -- F2.9 (entries an item can make: a purchase invoice, C6.19, or a template make_draft takes; reversals and
  -- reversed entries do not count)
  WITH last AS (
    SELECT e.id, e.template_code, row_number() OVER (ORDER BY e.entry_date DESC, e.id DESC) AS n
      FROM core.entry e
     WHERE EXISTS (SELECT 1 FROM core.entry_line l WHERE l.entry_id = e.id AND l.party_id = suggest.party_id)
       AND e.reverses_entry_id IS NULL
       AND NOT EXISTS (SELECT 1 FROM core.entry r WHERE r.reverses_entry_id = e.id)
       AND EXISTS (SELECT 1 FROM core.template t WHERE t.code = e.template_code AND t.active)
       AND (e.template_code = 'PUR_EXP' OR NOT inbox.template_on_flow(e.template_code))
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
  -- The account last used: of that entry, the first line under the prefix of the template's first parameter line.
  SELECT tl.allowed_prefix INTO v_pre
    FROM core.entry e JOIN core.template_line tl ON tl.template_code = e.template_code AND tl.template_version = e.template_version
   WHERE e.id = v_entry AND tl.account_source = 'param'
   ORDER BY tl.line_no LIMIT 1;
  SELECT l.account_no INTO account_no FROM core.entry_line l
   WHERE l.entry_id = v_entry AND starts_with(l.account_no, v_pre)
   ORDER BY l.line_no LIMIT 1;
END
$$;

-- ---------------------------------------------------------------- drafts and invoices from an item

-- F2.11, F2.12, F2.20 (accountant, any; the draft is the caller's, C16.3)
CREATE FUNCTION inbox.make_draft(document_id uuid, template_code text, params jsonb) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inbox, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d uuid;
BEGIN
  PERFORM core.me_as('accountant');
  PERFORM inbox.item_of(make_draft.document_id);
  IF make_draft.params IS NOT NULL AND jsonb_typeof(make_draft.params) <> 'object' THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'params must be an object';
  END IF;
  -- F2.11
  IF inbox.template_on_flow(make_draft.template_code) THEN
    PERFORM inbox.raise('SYNC-INB-02', 'Use an invoice or payment for this document');
  END IF;
  -- F2.12
  v_d := core.draft_from_template(make_draft.template_code,
           coalesce(make_draft.params, '{}'::jsonb) || jsonb_build_object('document_id', make_draft.document_id));
  -- F2.11 (the lines made, whatever journal the parameters named)
  IF EXISTS (SELECT 1 FROM core.draft_line l WHERE l.draft_id = v_d AND inbox.on_flow(l.account_no)) THEN
    PERFORM inbox.raise('SYNC-INB-02', 'Use an invoice or payment for this document');
  END IF;
  RETURN v_d;
END
$$;

-- F2.11, F2.12, F2.21 (accountant, any); a missing kind is a purchase.
CREATE FUNCTION inbox.make_invoice(document_id uuid, invoice jsonb, OUT invoice_id uuid, OUT draft_id uuid)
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
  SELECT i.draft_id INTO draft_id FROM inv.invoice i WHERE i.id = invoice_id;
END
$$;

RESET ROLE;

-- ---------------------------------------------------------------- triggers

-- Created by the migration role: sync_inbox does not execute core.t_forbid_change.
-- G7.6
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON inbox.item_event FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON inbox.item_event FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA inbox FROM PUBLIC;

GRANT EXECUTE ON FUNCTION inbox.dismiss(uuid, text), inbox.restore(uuid), inbox.suggest(uuid),
  inbox.make_draft(uuid, text, jsonb), inbox.make_invoice(uuid, jsonb)
  TO accountant;

-- migrate:down
