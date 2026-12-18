-- migrate:up

-- The label of an invoice's draft named the party's kind instead of the invoice's. Rules: docs/build/features/invoices.md.

SET LOCAL ROLE sync_inv;

-- F4.69
CREATE OR REPLACE FUNCTION inv.draft_label(kind text, party_id uuid) RETURNS text
  LANGUAGE sql STABLE
  SET search_path = inv, pg_temp
  RETURN (SELECT CASE draft_label.kind WHEN 'sale' THEN 'Sale' WHEN 'sale_credit' THEN 'Credit note'
                                       WHEN 'purchase' THEN 'Purchase' ELSE 'Supplier credit note' END || ' ' || p.name
            FROM core.party p WHERE p.id = draft_label.party_id);

RESET ROLE;

-- migrate:down
