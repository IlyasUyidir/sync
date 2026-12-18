-- migrate:up

-- A sale's piece reference came from a random id, so two identical loads gave different references.
-- Rules: docs/build/features/invoices.md.

SET LOCAL ROLE sync_inv;

-- F4.70
CREATE SEQUENCE inv.piece_counter AS bigint;

CREATE OR REPLACE FUNCTION inv.new_invoice(kind text, invoice jsonb, credits uuid) RETURNS uuid
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_aud text := current_setting('sync.audited', true);
  v_id  uuid := gen_random_uuid();
  v_n   jsonb;
  v_d   uuid;
BEGIN
  v_n := inv.invoice_content(new_invoice.kind, new_invoice.invoice, new_invoice.credits, NULL);
  PERFORM set_config('sync.audited', 'on', true);
  -- F4.11, F4.70
  v_d := core.draft_from_template(inv.template_of(new_invoice.kind), inv.params_of(new_invoice.kind, v_n, new_invoice.credits) || jsonb_build_object(
           'label', inv.draft_label(new_invoice.kind, (v_n ->> 'party_id')::uuid),
           'piece_ref', coalesce(v_n ->> 'supplier_number', 'INV-' || lpad(nextval('inv.piece_counter')::text, 6, '0')),
           'document_id', v_n ->> 'document_id'));
  PERFORM inv.write_rows(v_id, new_invoice.kind, v_n, v_d, new_invoice.credits);
  PERFORM core.draft_set_meta(v_d, jsonb_build_object('invoice_id', v_id));
  PERFORM core.audit('plugin', 'invoice_create', 'invoice', v_id::text, NULL, inv.invoice_json(v_id), NULL);
  PERFORM set_config('sync.audited', coalesce(v_aud, ''), true);
  RETURN v_id;
END
$$;

RESET ROLE;

-- migrate:down
