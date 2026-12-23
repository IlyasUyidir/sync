-- migrate:up

-- The bank accounts, their import profiles and the bank rules, as Settings shows them. Rule: docs/build/features/bank.md (F5.49).

SET LOCAL ROLE sync_bank;

-- F5.49 (as the caller: their tables are the books readers')
CREATE FUNCTION bank.settings() RETURNS json
  LANGUAGE sql STABLE
  SET search_path = bank, pg_temp
AS $$
  SELECT json_build_object(
    'accounts', (SELECT coalesce(json_agg(json_build_object('account_no', a.account_no, 'journal_code', a.journal_code, 'bank_name', a.bank_name, 'rib', btrim(a.rib), 'active', a.active) ORDER BY a.account_no), '[]') FROM bank.account a),
    'profiles', (SELECT coalesce(json_agg(to_json(p) ORDER BY p.account_no, p.id), '[]') FROM bank.import_profile p),
    'rules', (SELECT coalesce(json_agg(json_build_object('id', r.id, 'pattern', r.pattern, 'template_code', r.template_code, 'account_no', r.account_no, 'priority', r.priority, 'active', r.active,
                                                         'template', (SELECT t.label FROM core.template t WHERE t.code = r.template_code ORDER BY t.version DESC LIMIT 1)) ORDER BY r.active DESC, r.priority, r.id), '[]') FROM bank.rule r),
    -- F5.1 (what a new one can be)
    'journals', (SELECT coalesce(json_agg(json_build_object('code', j.code, 'label', j.label, 'account_no', j.account_no) ORDER BY j.code), '[]') FROM core.journal j WHERE j.kind = 'bank' AND j.active),
    'templates', (SELECT coalesce(json_agg(json_build_object('code', t.code, 'label', t.label) ORDER BY t.label), '[]') FROM core.template t JOIN core.journal j ON j.code = t.journal_code WHERE t.active AND j.kind = 'bank'))
$$;

RESET ROLE;

-- R.29, R.30
REVOKE EXECUTE ON FUNCTION bank.settings() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bank.settings() TO finance_manager;

-- migrate:down
