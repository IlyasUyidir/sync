CREATE FUNCTION t.app_schemas() RETURNS oid[]
  LANGUAGE sql
  RETURN (SELECT array_agg(oid) FROM pg_namespace WHERE nspname IN ('core', 'inbox', 'inv', 'bank', 'tva', 'rep', 'close', 'home', 'cmd', 'ops'));

CREATE FUNCTION test."G5-1 every table has forced row security"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is_empty($q$SELECT oid::regclass FROM pg_class WHERE relnamespace = ANY (t.app_schemas()) AND relkind IN ('r', 'p')
                            AND NOT (relrowsecurity AND relforcerowsecurity)$q$, 'all');
END $$;

CREATE FUNCTION test."G5-2 definer functions fix their search path"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is_empty($q$
    SELECT p.oid::regprocedure, p.proconfig, r.rolname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_roles r ON r.oid = p.proowner
     WHERE p.pronamespace = ANY (t.app_schemas()) AND p.prosecdef
       AND (r.rolsuper OR NOT coalesce(p.proconfig, '{}') @> ARRAY[format('search_path=%s, pg_temp', n.nspname)])$q$, 'all');
END $$;

CREATE FUNCTION test."G5-3 definer functions check their caller"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT set_eq($q$
    SELECT p.oid::regprocedure::text FROM pg_proc p
     WHERE p.pronamespace = ANY (t.app_schemas()) AND p.prosecdef AND p.prorettype <> 'trigger'::regtype
       AND EXISTS (SELECT 1 FROM aclexplode(p.proacl) a JOIN pg_roles r ON r.oid = a.grantee
                    WHERE a.privilege_type = 'EXECUTE' AND r.rolname NOT IN ('sync_engine', 'sync_owner') AND r.oid <> p.proowner)
       -- the body, after its first line (the function's own name)
       AND regexp_replace(pg_get_functiondef(p.oid), '^[^\n]*\n', '') !~ '(core\.me(_as)?|\.check_reader)\('$q$,
    ARRAY['core.me()', 'core.login(text,text)', 'core.refresh()', 'core.check_request()', 'core.today()',
          'core.audit(text,text,text,text,jsonb,jsonb,text,uuid,text,uuid)', 'ops.purge()'],
    'only the exempt ones skip core.me()');
END $$;

CREATE FUNCTION test."G7-1 append-only tables cannot change"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  tabs regclass[];
BEGIN
  SELECT array_agg(to_regclass(x)) INTO tabs FROM unnest(ARRAY[
    'core.entry', 'core.entry_line', 'core.entry_seal', 'core.audit_log', 'core.export_log', 'core.document', 'core.tva_rate',
    'inbox.item_event', 'inv.invoice_number', 'inv.invoice_snapshot', 'inv.payment', 'inv.allocation', 'bank.statement_line', 'bank.match_group',
    'bank.match_member', 'bank.unmatch', 'tva.setting', 'tva.deadline_rule', 'tva.cash_limit', 'tva.return_item', 'tva.lock', 'tva.filing', 'close.tick', 'close.rollover']) x
   WHERE to_regclass(x) IS NOT NULL;
  RETURN NEXT cmp_ok(cardinality(tabs), '>=', 7, 'the core ones are there');
  -- tgtype: 1 row, 2 before, 8 delete, 16 update, 32 truncate.
  RETURN NEXT is_empty(format($q$SELECT x FROM unnest(%L::regclass[]) x WHERE NOT EXISTS (
      SELECT 1 FROM pg_trigger g WHERE g.tgrelid = x AND g.tgfoid = 'core.t_forbid_change'::regproc AND g.tgtype = 27 AND g.tgenabled = 'O')$q$, tabs), 'trigger on UPDATE and DELETE');
  RETURN NEXT is_empty(format($q$SELECT x FROM unnest(%L::regclass[]) x WHERE NOT EXISTS (
      SELECT 1 FROM pg_trigger g WHERE g.tgrelid = x AND g.tgfoid = 'core.t_forbid_change'::regproc AND g.tgtype = 34 AND g.tgenabled = 'O')$q$, tabs), 'trigger on TRUNCATE');
  RETURN NEXT is_empty(format($q$
    SELECT r.rolname, x, p FROM unnest(%L::regclass[]) x, pg_roles r, unnest(ARRAY['UPDATE', 'DELETE', 'TRUNCATE']) p
     WHERE (r.rolname IN ('anon', 'authenticator', 'accountant', 'finance_manager', 'auditor', 'sysadmin') OR r.rolname LIKE 'sync\_%%')
       AND r.rolname <> 'sync_owner'
       AND (has_table_privilege(r.oid, x, p) OR (p = 'UPDATE' AND has_any_column_privilege(r.oid, x, p)))$q$, tabs), 'no runtime role may');
END $$;
