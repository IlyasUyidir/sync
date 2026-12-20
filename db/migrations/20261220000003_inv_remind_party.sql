-- migrate:up

-- F4.71, G6.1. Conventions as inv.

SET LOCAL ROLE sync_inv;

CREATE OR REPLACE FUNCTION inv.remind(party_id uuid) RETURNS bigint
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = inv, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_me record;
  v_id bigint;
BEGIN
  SELECT m.user_id, m.role INTO v_me FROM core.me() m;
  IF v_me.role NOT IN ('accountant', 'finance_manager') THEN
    PERFORM inv.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
  -- G6.1
  IF NOT EXISTS (SELECT 1 FROM core.party p WHERE p.id = remind.party_id) THEN
    RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such customer';
  END IF;
  -- F4.71, F4.32
  PERFORM pg_advisory_xact_lock(hashtext('inv_party:' || remind.party_id));
  IF NOT EXISTS (SELECT 1 FROM inv.v_invoice v WHERE v.party_id = remind.party_id AND v.kind = 'sale' AND v.status = 'overdue') THEN
    PERFORM inv.raise('SYNC-INV-23', 'This customer has no overdue sale');
  END IF;
  -- once a day, also when two people remind at the same moment: the second one finds the first
  INSERT INTO inv.reminder (party_id, on_date, reminded_by) VALUES (remind.party_id, core.today(), v_me.user_id)
  ON CONFLICT (party_id, on_date) DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL THEN
    PERFORM inv.raise('SYNC-INV-24', 'This customer was already reminded today');
  END IF;
  PERFORM core.audit('plugin', 'remind', 'party', remind.party_id::text, NULL,
                     (SELECT to_jsonb(r) FROM inv.reminder r WHERE r.id = v_id), NULL);
  RETURN v_id;
END
$$;

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA inv FROM PUBLIC;

RESET ROLE;

-- migrate:down
