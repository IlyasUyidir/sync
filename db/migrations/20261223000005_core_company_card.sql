-- migrate:up

-- What a file says of the company it is made for. Rule: docs/build/core/referentials.md (C5.24).

SET LOCAL ROLE sync_owner;

-- C5.24 (the reader's own rights on core.company, R.21)
CREATE FUNCTION core.company_card() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = core, pg_temp
AS $$
  SELECT json_build_object('name', c.name, 'legal_form', c.legal_form, 'address', c.address, 'city', c.city, 'ice', btrim(c.ice), 'if_number', c.if_number, 'rc_number', c.rc_number,
           'tp_number', c.tp_number, 'cnss_number', c.cnss_number, 'capital', c.capital::text, 'phone', c.phone, 'email', c.email) FROM core.company c WHERE c.id = 1
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION core.company_card() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION core.company_card() TO accountant, finance_manager, auditor;

-- migrate:down
