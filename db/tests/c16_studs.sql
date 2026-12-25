CREATE FUNCTION test."C16-1 no plugin role writes a core table"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is_empty($q$
    SELECT r.rolname, c.relname, p FROM pg_roles r, pg_class c, unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) p
     WHERE r.rolname = ANY (ARRAY['sync_inbox', 'sync_inv', 'sync_bank', 'sync_tva', 'sync_rep', 'sync_close', 'sync_home', 'sync_cmd'])
       AND c.relnamespace = 'core'::regnamespace AND c.relkind IN ('r', 'v', 'p')
       AND (has_table_privilege(r.oid, c.oid, p) OR (p IN ('INSERT', 'UPDATE') AND has_any_column_privilege(r.oid, c.oid, p)))$q$, 'none');
  RETURN NEXT is_empty($q$
    SELECT r.rolname, m.rolname FROM pg_auth_members a JOIN pg_roles r ON r.oid = a.member JOIN pg_roles m ON m.oid = a.roleid
     WHERE r.rolname LIKE 'sync\_%' AND r.rolname <> 'sync_backup'$q$, 'nor is it a member of a role that could');
END $$;

CREATE FUNCTION test."C16-2 a plugin writes only its own meta key"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  d uuid := t.draft('2025-06-10');
  o uuid := t.draft('2025-06-10', 'youssef');
BEGIN
  INSERT INTO core.plugin (code, db_role, meta_key)
  SELECT x, 'sync_' || x, x FROM unnest(ARRAY['inv', 'bank']) x WHERE NOT EXISTS (SELECT 1 FROM core.plugin p WHERE p.code = x);
  PERFORM t.must('aya', format('SELECT core.draft_set_meta(%L, ''{"n": 1}'')', d), 'sync_inv');
  PERFORM t.must('aya', format('SELECT core.draft_set_meta(%L, ''{"b": 2}'')', d), 'sync_bank');
  RETURN NEXT is((SELECT meta FROM core.draft_entry WHERE id = d), '{"inv": {"n": 1}, "bank": {"b": 2}}'::jsonb, 'each under its key');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_meta_put(%L, ''{"n": 9}'', ''sync_inv'', secret) FROM core.plugin_secret', d), 'sync_bank')).code,
                 'SYNC-PERM-01', 'the name of another with one''s own proof');
  RETURN NEXT is((t.run('aya', 'SELECT string_agg(db_role, '','') FROM core.plugin_secret', 'sync_bank')).value, 'sync_bank', 'a plugin reads no other proof');
  RETURN NEXT is((t.run('aya', format('UPDATE core.draft_entry SET meta = ''{}'' WHERE id = %L', d))).code, '42501', 'the maker cannot write meta');
  RETURN NEXT is((t.run('aya', format('SELECT core.draft_set_meta(%L, ''{}'')', o), 'sync_inv')).code, 'SYNC-PERM-01', 'nor a plugin on the draft of another user');
END $$;

-- The callers each rule names. A function that is not listed here may be executed by its owner and the engine only.
-- `callers` holds what core migrations grant, `added` what each plugin's migration grants: only the installed plugins
-- count, so the expectation is exact on core alone (C16.14) as on the full build.
CREATE FUNCTION test."C16-4 each function has exactly its callers"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  plugins text := 'sync_bank,sync_close,sync_cmd,sync_home,sync_inbox,sync_inv,sync_rep,sync_tva';
  signed  text := 'accountant,auditor,finance_manager,sysadmin';
  readers text := 'accountant,auditor,finance_manager';
  callers text[] := ARRAY[
      'login anon', 'refresh anon', 'logout accountant,anon,auditor,finance_manager,sysadmin', 'check_request accountant,anon,auditor,finance_manager,sysadmin',
      'change_password ' || signed, 'whoami ' || signed, 'export_log ' || signed,
      'user_create sysadmin', 'user_set_role sysadmin', 'user_set_active sysadmin', 'user_reset_password sysadmin', 'session_list sysadmin', 'session_revoke sysadmin',
      'company_update finance_manager', 'company_ready_for_sales ' || readers, 'company_card ' || readers, 'entry_place ' || readers, 'users_screen sysadmin', 'security_page sysadmin', 'tech_page sysadmin', 'audit_page auditor,sysadmin',
      'security_flows sysadmin', 'audit_strip auditor,sysadmin', 'chains auditor', 'job_nights sysadmin',
      'log_from auditor,sysadmin', 'log_to auditor,sysadmin', 'log_has auditor,sysadmin', 'party_list ' || readers, 'account_list ' || readers,
      'party_update accountant,finance_manager', 'account_create accountant,finance_manager', 'account_update accountant,finance_manager', 'setting_changes accountant,finance_manager', 'settings finance_manager', 'settings_use finance_manager', 'party_sides accountant,finance_manager', 'journal_create finance_manager', 'journal_update finance_manager',
      'fiscal_year_open finance_manager', 'ice_ok accountant,finance_manager', 'party_create accountant,finance_manager',
      'tva_rate_add finance_manager', 'template_publish finance_manager', 'template_retire finance_manager', 'template_preview accountant', 'engine_lines sync_inv',
      'document_upload accountant', 'document_file ' || readers, 'content_disposition ' || readers,
      'draft_problems ' || readers, 'draft_core_messages ' || readers, 'period_blockers ' || readers, 'draft_from_template accountant', 'draft_regenerate accountant',
      'template_check accountant', 'draft_save accountant', 'draft_check accountant', 'draft_open ' || readers, 'draft_form accountant',
      'draft_finish accountant', 'draft_submit accountant', 'draft_withdraw accountant', 'draft_discard accountant',
      'draft_approve finance_manager', 'draft_reject finance_manager', 'entry_reverse accountant', 'period_close finance_manager', 'period_reopen finance_manager',
      'verify_integrity auditor,sync_ops', 'chain_head ' || readers,
      'trial_balance ' || readers, 'account_balance ' || readers, 'party_balance ' || readers, 'journal_month ' || readers, 'journal_lines ' || readers,
      'journal_entry ' || readers, 'account_month ' || readers, 'months ' || readers, 'entry_story ' || readers, 'entry_audit auditor', 'today ' || readers,
      'fmt_amount ' || plugins, 'fmt_date ' || plugins, 'request_header ' || plugins, 'request_ip ' || plugins, 'error_body ' || plugins,
      'me ' || plugins, 'me_as ' || plugins,
      -- C16.3, C16.4, G5.4: a plugin holds a write of core only when its own functions call it
      'audit sync_bank,sync_close,sync_inbox,sync_inv,sync_tva', 'refusal sync_close,sync_tva',
      'draft_create_lines sync_tva', 'draft_lines_put sync_tva', 'draft_set_meta sync_bank,sync_inv,sync_tva', 'draft_meta_put sync_bank,sync_inv,sync_tva',
      'draft_create_system sync_close', 'year_rollover sync_close', 'close_check_messages sync_close'];
  added text[] := ARRAY[
      'inv today sync_inv', 'inv company_ready_for_sales sync_inv', 'inv draft_from_template sync_inv', 'inv draft_regenerate sync_inv',
      'bank is_postable sync_bank', 'bank account_balance sync_bank', 'bank draft_from_template sync_bank',
      'tva today sync_tva', 'tva is_postable sync_tva', 'tva draft_from_template sync_tva', 'tva draft_discard sync_tva', 'tva signed sync_tva',
      'close today sync_close', 'bank today sync_bank', 'rep today sync_rep', 'inbox draft_from_template sync_inbox'];
  want text[];
BEGIN
  SELECT array_agg(y.f || ' ' || y.rs) INTO want FROM (
    SELECT x.f, string_agg(x.r, ',' ORDER BY x.r) rs FROM (
      SELECT split_part(c, ' ', 1) f, unnest(string_to_array(split_part(c, ' ', 2), ',')) r FROM unnest(callers) c
      UNION
      SELECT split_part(a, ' ', 2), split_part(a, ' ', 3) FROM unnest(added) a WHERE to_regnamespace(split_part(a, ' ', 1)) IS NOT NULL) x
     GROUP BY x.f) y;
  RETURN NEXT is_empty($q$
    SELECT p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace,
           aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
     WHERE n.nspname IN ('core', 'inbox', 'inv', 'bank', 'tva', 'rep', 'close', 'home', 'cmd', 'ops', 'ext') AND a.grantee = 0$q$, 'PUBLIC executes nothing');
  RETURN NEXT set_eq($q$
    SELECT p.proname || ' ' || string_agg(r.rolname, ',' ORDER BY r.rolname)
      FROM pg_proc p, aclexplode(p.proacl) a JOIN pg_roles r ON r.oid = a.grantee
     WHERE p.pronamespace = 'core'::regnamespace AND r.rolname NOT IN ('sync_engine', 'sync_owner', 'postgres')
     GROUP BY p.oid, p.proname$q$,
    want, 'every other role, only as listed');
  -- C16.18 (the proof, only for the plugins that call core.draft_create_lines or core.draft_set_meta)
  RETURN NEXT is((SELECT string_agg(r.rolname, ',' ORDER BY r.rolname) FROM pg_roles r
                   WHERE r.rolname = ANY (string_to_array(plugins || ',sync_engine', ',')) AND has_table_privilege(r.oid, 'core.plugin_secret', 'SELECT')),
                 'sync_bank,sync_engine,sync_inv,sync_tva', 'the proof is read by the plugins that need it');
  RETURN NEXT is((SELECT string_agg(r.rolname, ',' ORDER BY r.rolname) FROM pg_policy p, unnest(p.polroles) x JOIN pg_roles r ON r.oid = x
                   WHERE p.polrelid = 'core.plugin_secret'::regclass AND p.polcmd = 'r'),
                 'sync_bank,sync_engine,sync_inv,sync_tva', 'with one policy each');
END $$;

CREATE FUNCTION test."C16-5 plugin reactions run in their declared order"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
BEGIN
  RETURN NEXT is(
    (SELECT string_agg(g.tgname::text, ' ' ORDER BY g.tgname) FROM pg_trigger g WHERE g.tgrelid = 'core.entry'::regclass AND g.tgname LIKE 'm\_%'),
    (SELECT string_agg(format('m_%s_%s', p.reaction_order, p.code), ' ' ORDER BY p.reaction_order) FROM core.plugin p
      WHERE p.reaction_order IS NOT NULL AND to_regnamespace(p.code) IS NOT NULL),
    'each trigger name carries its plugin''s order, and name order is that order');
  RETURN NEXT is(
    (SELECT string_agg(g.tgname::text, ' ' ORDER BY g.tgname) FROM pg_trigger g WHERE g.tgrelid = 'core.entry'::regclass AND g.tgname LIKE 'm\_%'),
    CASE WHEN to_regnamespace('inv') IS NOT NULL THEN 'm_10_inv m_20_bank m_30_tva' END,
    'the full build: invoice, bank, then TVA (core alone: none)');
  RETURN NEXT is((SELECT count(*) FROM pg_trigger g WHERE g.tgrelid = 'core.entry'::regclass AND g.tgname LIKE 'm\_%'
                    AND NOT (g.tgdeferrable AND g.tginitdeferred)), 0::bigint, 'all deferred, so they run after the lines exist');
END $$;

-- Run on core alone by `make test-core`; on the full build, the dependencies that would stop core building alone. (A
-- plugin's triggers on core tables, its reactions and the TVA wall, belong to the plugin.)
CREATE FUNCTION test."C16-3 core builds without any plugin"() RETURNS SETOF text
  LANGUAGE plpgsql AS $$
DECLARE
  who text;
BEGIN
  -- C16.14, R.3 (each in a session of its own: no plan another role cached earlier is reused)
  FOREACH who IN ARRAY ARRAY['aya', 'ilyas', 'omar'] LOOP
    DISCARD PLANS;
    RETURN NEXT is((t.run(who, 'SELECT core.journal_month()')).code, NULL, who || ' reads the Journal''s month');
  END LOOP;
  RETURN NEXT is_empty($q$
    WITH obj AS (
      SELECT 'pg_proc'::regclass AS cls, p.oid, p.pronamespace AS nsp FROM pg_proc p
      UNION ALL SELECT 'pg_class'::regclass, c.oid, c.relnamespace FROM pg_class c
      UNION ALL SELECT 'pg_type'::regclass, t.oid, t.typnamespace FROM pg_type t
      UNION ALL SELECT 'pg_rewrite'::regclass, r.oid, c.relnamespace FROM pg_rewrite r JOIN pg_class c ON c.oid = r.ev_class
      UNION ALL SELECT 'pg_constraint'::regclass, k.oid, k.connamespace FROM pg_constraint k)
    SELECT pg_describe_object(d.classid, d.objid, d.objsubid) || ' needs ' || pg_describe_object(d.refclassid, d.refobjid, d.refobjsubid)
      FROM pg_depend d
      JOIN obj a ON a.cls = d.classid AND a.oid = d.objid
      JOIN obj b ON b.cls = d.refclassid AND b.oid = d.refobjid
     WHERE a.nsp IN ('core'::regnamespace, 'ops'::regnamespace)
       AND b.nsp IN (SELECT n.oid FROM pg_namespace n WHERE n.nspname IN ('inbox', 'inv', 'bank', 'tva', 'rep', 'close', 'home', 'cmd'))$q$,
    'no core object depends on a plugin''s');
  RETURN NEXT is((SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'core'::regnamespace AND p.prosqlbody IS NULL
                    AND p.prosrc ~ '\m(inbox|inv|bank|tva|rep|close|home|cmd)\.[a-z_]+\s*\('), 0::bigint,
                 'nor does a core function body call one');
END $$;
