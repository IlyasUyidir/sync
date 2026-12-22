-- migrate:up

-- The drafts tva makes from a return keep what the return says: the payment pays the whole TVA due from the bank or the
-- cash, the non-deductible draft books the whole refused tax on expenses. Before, a payment edited by hand could mark a
-- return paid with no money moved. Rules: docs/build/features/tva.md (F6.64).

SET LOCAL ROLE sync_tva;

-- F6.64 (stud 6; a reversal has no meta, C9.2; the settlement is compared by F6.36)
CREATE FUNCTION tva.check_drafts(draft_id uuid, mode text) RETURNS TABLE (severity text, message text)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = tva, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_d      core.draft_entry;
  v_return uuid;
  v_kind   text;
  v_due    numeric;
  v_goods  numeric;
  v_assets numeric;
  v_ok     boolean;
BEGIN
  PERFORM core.me();
  IF check_drafts.mode NOT IN ('submit', 'approve') THEN
    RETURN;
  END IF;
  SELECT x.* INTO v_d FROM core.draft_entry x WHERE x.id = check_drafts.draft_id;
  v_kind := v_d.meta -> 'tva' ->> 'kind';
  IF v_kind IS NULL OR v_kind NOT IN ('payment', 'nonded') THEN
    RETURN;
  END IF;
  v_return := (v_d.meta -> 'tva' ->> 'return_id')::uuid;
  IF v_kind = 'payment' THEN
    v_due := (SELECT x.due FROM tva.posted_figures(v_return) x);
    -- the due account takes the whole due, and at least as much leaves the journal's bank or cash
    -- account, which no other journal has (a bank fee may join)
    SELECT coalesce(sum(l.debit - l.credit) FILTER (WHERE tva.role_of(l.account_no) = 'due'), 0) = v_due
           AND coalesce(sum(l.credit - l.debit) FILTER (WHERE l.account_no LIKE j.account_no || '%'), 0) >= v_due INTO v_ok
      FROM core.journal j LEFT JOIN core.draft_line l ON l.draft_id = v_d.id
     WHERE j.code = v_d.journal_code;
    IF v_ok IS NOT TRUE THEN
      RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_drafts.mode, 'SYNC-TVA-18',
        format('A TVA payment moves the whole TVA due, %s, out of a bank or cash account', core.fmt_amount(v_due))) x;
    END IF;
  ELSE
    SELECT coalesce(sum(i.refused_tax) FILTER (WHERE i.section = 'deductible_goods'), 0),
           coalesce(sum(i.refused_tax) FILTER (WHERE i.section = 'deductible_assets'), 0)
      INTO v_goods, v_assets FROM tva.return_item i WHERE i.return_id = v_return;
    SELECT coalesce(sum(l.credit - l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'deductible_goods'), 0) = v_goods
           AND coalesce(sum(l.credit - l.debit) FILTER (WHERE tva.role_of(l.account_no) = 'deductible_assets'), 0) = v_assets
           AND coalesce(bool_and(l.account_no LIKE '6%' OR coalesce(tva.role_of(l.account_no), '') IN ('deductible_goods', 'deductible_assets')), false) INTO v_ok
      FROM core.draft_line l WHERE l.draft_id = v_d.id;
    IF v_ok IS NOT TRUE THEN
      RETURN QUERY SELECT x.severity, x.message FROM tva.emit(check_drafts.mode, 'SYNC-TVA-19',
        format('The non-deductible TVA, %s, goes whole from the deductible TVA to expense accounts', core.fmt_amount(v_goods + v_assets))) x;
    END IF;
  END IF;
END
$$;

RESET ROLE;

-- C16.8
INSERT INTO core.draft_check (code, plugin, fn) VALUES ('tva_drafts', 'tva', 'tva.check_drafts(uuid, text)');

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA tva FROM PUBLIC;
-- C16.15
GRANT EXECUTE ON FUNCTION tva.check_drafts(uuid, text) TO sync_engine;

-- migrate:down
