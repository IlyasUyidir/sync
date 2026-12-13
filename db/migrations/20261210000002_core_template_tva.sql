-- migrate:up

-- A template's `tva` line sits on the TVA account its side of the books needs. Rules: docs/build/core/rules-engine.md.

-- C6.17 (checked once per published version, all its lines in view)
CREATE FUNCTION core.t_template_tva_account() RETURNS trigger
  LANGUAGE plpgsql
  SET search_path = core, pg_temp
AS $$
DECLARE
  v_bad record;
BEGIN
  -- a ttc line on 3421, fixed or by prefix, makes it a sale
  SELECT t.account_no, t.allowed_prefix, t.account_source,
         CASE WHEN EXISTS (SELECT 1 FROM new_lines c
                            WHERE c.template_code = t.template_code AND c.template_version = t.template_version
                              AND c.amount_kind = 'ttc'
                              AND left(CASE WHEN c.account_source = 'param' THEN c.allowed_prefix ELSE c.account_no END, 4) = '3421')
              THEN '4455' ELSE '3455' END AS need
    INTO v_bad
    FROM new_lines t
   WHERE t.amount_kind = 'tva'
     AND left(coalesce(CASE WHEN t.account_source = 'param' THEN t.allowed_prefix ELSE t.account_no END, ''), 4)
         <> CASE WHEN EXISTS (SELECT 1 FROM new_lines c
                               WHERE c.template_code = t.template_code AND c.template_version = t.template_version
                                 AND c.amount_kind = 'ttc'
                                 AND left(CASE WHEN c.account_source = 'param' THEN c.allowed_prefix ELSE c.account_no END, 4) = '3421')
                 THEN '4455' ELSE '3455' END
   LIMIT 1;
  IF v_bad.need IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422',
      MESSAGE = format('Account %s not allowed here (expects %s…)', coalesce(v_bad.account_no, v_bad.allowed_prefix, '{journal}'), v_bad.need),
      HINT = 'SYNC-RULE-02';
  END IF;
  RETURN NULL;
END
$$;
ALTER FUNCTION core.t_template_tva_account() OWNER TO sync_engine;
REVOKE EXECUTE ON FUNCTION core.t_template_tva_account() FROM PUBLIC;

CREATE TRIGGER template_tva_account AFTER INSERT ON core.template_line
  REFERENCING NEW TABLE AS new_lines FOR EACH STATEMENT EXECUTE FUNCTION core.t_template_tva_account();

-- migrate:down
