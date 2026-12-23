-- migrate:up

-- What the command bar asks besides F10.7, F10.10 and F10.15. Rules: docs/build/features/command-bar.md (F10.17 to F10.19).

SET LOCAL ROLE sync_cmd;

-- F10.17 (F10.4: the words and the codes the grammar in the browser reads by)
CREATE FUNCTION cmd.words() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = cmd, pg_temp
AS $$
  SELECT json_build_object('words', (SELECT json_agg(json_build_object('word', w.word, 'action', w.action) ORDER BY w.word) FROM cmd.word w),
                           'codes', (SELECT coalesce(json_agg(lower(c.code) ORDER BY c.code), '[]') FROM core.tva_code c WHERE c.active))
$$;

-- F10.18 (what F10.10 offers, whatever its amount: the invoices the payment form lists, so that none is picked for the accountant)
CREATE FUNCTION cmd.open_invoices(action text, party_id uuid) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
#variable_conflict use_column
BEGIN
  IF (core.whoami() ->> 'role') IS DISTINCT FROM 'accountant' THEN
    PERFORM cmd.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  IF open_invoices.action IS NULL OR open_invoices.action NOT IN ('supplier_payment', 'customer_payment') THEN
    PERFORM cmd.raise('SYNC-CMD-04', 'These parts don''t fit this command: check the party, cash and code');
  END IF;
  RETURN (SELECT coalesce(json_agg(v.id ORDER BY v.due_date, v.invoice_date, v.id), '[]') FROM inv.v_invoice v
           WHERE v.party_id = open_invoices.party_id AND v.kind = CASE open_invoices.action WHEN 'supplier_payment' THEN 'purchase' ELSE 'sale' END
             AND v.entry_id IS NOT NULL AND v.status IN ('open', 'overdue', 'partly_paid', 'credited') AND v.open_amount > 0
             AND NOT EXISTS (SELECT 1 FROM core.draft_entry x WHERE x.reverses_entry_id = v.entry_id AND x.status IN ('draft', 'submitted', 'rejected')));
END
$$;

-- F10.19 (the page a hit opens: an entry by its row and day in the Journal; a credit note, which Invoices opens over its own invoice for its maker only, by its entry or its draft)
CREATE FUNCTION cmd.place(kind text, id text) RETURNS json
  LANGUAGE plpgsql STABLE
  SET search_path = cmd, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_i record;
BEGIN
  IF place.kind = 'entry' THEN
    RETURN (SELECT json_build_object('row', 'e' || e.id, 'date', e.entry_date) FROM core.entry e WHERE e.id = place.id::bigint);
  ELSIF place.kind = 'invoice' THEN
    SELECT i.id, i.kind, i.draft_id INTO v_i FROM inv.invoice i WHERE i.id = place.id::uuid;
    IF v_i.kind IN ('sale', 'purchase') THEN
      RETURN json_build_object('invoice', v_i.id);
    END IF;
    RETURN coalesce((SELECT json_build_object('row', 'e' || e.id, 'date', e.entry_date) FROM core.entry e WHERE e.draft_id = v_i.draft_id),
                    (SELECT json_build_object('row', 'd' || d.id, 'date', d.entry_date) FROM core.draft_entry d WHERE d.id = v_i.draft_id));
  END IF;
  RETURN NULL;
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION cmd.words(), cmd.open_invoices(text, uuid), cmd.place(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION cmd.words(), cmd.open_invoices(text, uuid) TO accountant;
GRANT EXECUTE ON FUNCTION cmd.place(text, text) TO accountant, finance_manager, auditor;

-- migrate:down
