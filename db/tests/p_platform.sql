CREATE FUNCTION test."P2-2 every app role has a statement timeout"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT results_eq($q$
    SELECT r.rolname::text COLLATE "default", (SELECT split_part(c, '=', 2) COLLATE "default" FROM unnest(r.rolconfig) c WHERE c LIKE 'statement_timeout=%')
      FROM pg_roles r WHERE r.rolname IN ('anon', 'accountant', 'finance_manager', 'auditor', 'sysadmin', 'sync_ops', 'sync_backup') ORDER BY 1$q$,
    $q$VALUES ('accountant', '15s'), ('anon', '15s'), ('auditor', '15s'), ('finance_manager', '15s'), ('sync_backup', '60s'), ('sync_ops', '60s'), ('sysadmin', '15s')$q$,
    'users 15 s, jobs 60 s');
END $$;

CREATE FUNCTION test."P3-4 only owner roles execute extension functions"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  q text := $q$SELECT r.rolname, count(*) FILTER (WHERE has_function_privilege(r.oid, p.oid, 'EXECUTE')) FROM pg_roles r, pg_proc p
                WHERE p.pronamespace = 'ext'::regnamespace AND r.rolname = ANY (%L) GROUP BY 1
               HAVING count(*) FILTER (WHERE has_function_privilege(r.oid, p.oid, 'EXECUTE')) <> %s$q$;
BEGIN
  RETURN NEXT is_empty(format(q, '{sync_backup,accountant,finance_manager,auditor,sysadmin,anon,authenticator,sync_ops}', 0), 'users and jobs: none');
  RETURN NEXT is_empty(format(q, '{sync_owner,sync_engine,sync_inbox,sync_inv,sync_bank,sync_tva,sync_rep,sync_close,sync_home,sync_cmd}', 'count(*)'), 'owners: all');
END $$;
