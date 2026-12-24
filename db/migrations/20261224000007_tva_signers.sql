-- migrate:up

-- Who takes each step of a TVA return, and who took it on which day, for the TVA screen. It reads only.

SET LOCAL ROLE sync_tva;

-- F6.66 (the period as tva.screen() finds it). A role held by one active user is named by them, else by nobody.
CREATE FUNCTION tva.signers(period date DEFAULT NULL) RETURNS json
  LANGUAGE plpgsql STABLE SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
DECLARE
  v_from  date;
  v_id    uuid;
  v_entry bigint;
BEGIN
  PERFORM tva.check_reader();
  IF signers.period IS NULL THEN
    SELECT x.period_from INTO v_from FROM tva.next_deadline() x;
  ELSE
    SELECT x.period_from INTO v_from FROM tva.period_of(signers.period) x;
  END IF;
  SELECT r.id, d.posted_entry_id INTO v_id, v_entry FROM tva.return r LEFT JOIN core.draft_entry d ON d.id = r.draft_id WHERE r.period_from = v_from;
  RETURN json_build_object(
    'accountant', (SELECT min(u.full_name) FROM core.user_directory u WHERE u.role = 'accountant' AND u.active HAVING count(*) = 1),
    'finance_manager', (SELECT min(u.full_name) FROM core.user_directory u WHERE u.role = 'finance_manager' AND u.active HAVING count(*) = 1),
    'prepared', core.signed('tva_prepare', 'tva_return', v_id::text),
    'stamped', core.signed('entry_validate', 'entry', v_entry::text),
    'filed', core.signed('tva_filing', 'tva_return', v_id::text));
END
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION tva.signers(date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.signed(text, text, text) TO sync_tva;
GRANT EXECUTE ON FUNCTION tva.signers(date) TO accountant, finance_manager, auditor;

-- migrate:down
