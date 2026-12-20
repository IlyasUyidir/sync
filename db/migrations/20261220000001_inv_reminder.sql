-- migrate:up

-- Reminders of late customers (F4.71). Rules: docs/build/features/invoices.md. Conventions as inv.

SET LOCAL ROLE sync_inv;

-- F4.71
CREATE TABLE inv.reminder (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  party_id     uuid NOT NULL REFERENCES core.party,
  on_date      date NOT NULL,
  reminded_at  timestamptz NOT NULL DEFAULT clock_timestamp(),
  reminded_by  uuid NOT NULL,
  UNIQUE (party_id, on_date)
);

-- G7.5
REVOKE UPDATE, DELETE, TRUNCATE ON inv.reminder FROM sync_inv;
-- R.35
GRANT SELECT ON inv.reminder TO accountant, finance_manager, auditor;

-- R.35, R.42
ALTER TABLE inv.reminder ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
CREATE POLICY sync_inv_select ON inv.reminder FOR SELECT TO sync_inv USING (true);
CREATE POLICY sync_inv_insert ON inv.reminder FOR INSERT TO sync_inv WITH CHECK (true);
CREATE POLICY accountant_select ON inv.reminder FOR SELECT TO accountant USING (true);
CREATE POLICY finance_manager_select ON inv.reminder FOR SELECT TO finance_manager USING (true);
CREATE POLICY auditor_select ON inv.reminder FOR SELECT TO auditor USING (true);

-- G6.3 (SYNC-INV-24 is a 409)
CREATE OR REPLACE FUNCTION inv.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = inv, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-INV-01', 'SYNC-INV-02', 'SYNC-INV-04', 'SYNC-INV-05', 'SYNC-INV-10',
                                 'SYNC-INV-12', 'SYNC-INV-18', 'SYNC-INV-24') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

-- F4.71
CREATE FUNCTION inv.remind(party_id uuid) RETURNS bigint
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
GRANT EXECUTE ON FUNCTION inv.remind(uuid) TO accountant, finance_manager;

RESET ROLE;

-- G7.6 (created by the migration role: sync_inv does not execute core.t_forbid_change)
CREATE TRIGGER a_forbid_change BEFORE UPDATE OR DELETE ON inv.reminder FOR EACH ROW EXECUTE FUNCTION core.t_forbid_change();
CREATE TRIGGER a_forbid_truncate BEFORE TRUNCATE ON inv.reminder FOR EACH STATEMENT EXECUTE FUNCTION core.t_forbid_change();

-- migrate:down
