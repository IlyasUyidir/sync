-- migrate:up

-- P3.4, P3.5, P3.6, P3.10
-- Reference data fixes: official CGNC labels, account 2833, the LF 2024 rate schedules the seeded codes cannot give,
-- the TVA_NONDED template retired, and the seed audit row the TVA defaults lacked.

SET LOCAL ROLE sync_owner;
-- P3.10
SELECT set_config('sync.audited', 'on', true);

-- P3.5 (2832 is the depreciation of buildings; the equipment's is 2833)
INSERT INTO core.account (number, label, needs_party) VALUES
  ('2833', 'Amortissements des installations techniques, matériel et outillage', false);

-- C6.4, P3.6 (LF 2024: the operations whose schedule neither T14 nor T7 follows)
INSERT INTO core.tva_code (code, label, treatment) VALUES
  ('T14_TR', 'TVA 14 % → 10 % (urban and road transport)', 'taxable'),
  ('T14_RI', 'TVA 14 % → 10 % (renewable electricity, insurance brokers)', 'taxable'),
  ('T7_EM', 'TVA 7 % → 20 % (electricity meter rental)', 'taxable');

INSERT INTO core.tva_rate (code, rate, valid_from, label) VALUES
  ('T14_TR', 0.14, '2020-01-01', 'Reduced rate'),
  ('T14_TR', 0.13, '2024-01-01', 'LF 2024, step 1'),
  ('T14_TR', 0.12, '2025-01-01', 'LF 2024, step 2'),
  ('T14_TR', 0.10, '2026-01-01', 'LF 2024, step 3'),
  ('T14_RI', 0.14, '2020-01-01', 'Reduced rate'),
  ('T14_RI', 0.12, '2024-01-01', 'LF 2024, step 1'),
  ('T14_RI', 0.10, '2025-01-01', 'LF 2024, step 2'),
  ('T7_EM', 0.07, '2020-01-01', 'Reduced rate'),
  ('T7_EM', 0.11, '2024-01-01', 'LF 2024, step 1'),
  ('T7_EM', 0.15, '2025-01-01', 'LF 2024, step 2'),
  ('T7_EM', 0.20, '2026-01-01', 'LF 2024, step 3');

RESET ROLE;

-- P3.5 (the labels of the CGNC normal model)
UPDATE core.account a SET label = x.label
  FROM (VALUES
    ('1191', 'Résultat net de l''exercice (créditeur)'),
    ('1199', 'Résultat net de l''exercice (débiteur)'),
    ('2210', 'Immobilisation en recherche et développement'),
    ('2832', 'Amortissements des constructions'),
    ('2835', 'Amortissements du mobilier, matériel de bureau et aménagements divers'),
    ('3111', 'Marchandises (groupe A)'),
    ('3151', 'Produits finis (groupe A)'),
    ('3456', 'État, crédit de TVA (suivant déclarations)'),
    ('4481', 'Dettes sur acquisition d''immobilisations'),
    ('6111', 'Achats de marchandises (groupe A)'),
    ('6114', 'Variation de stocks de marchandises'),
    ('34552', 'État, TVA récupérable sur les charges')) x(number, label)
 WHERE a.number = x.number;

-- C6.4 (the generic codes say which operations follow them)
UPDATE core.tva_code c SET label = x.label
  FROM (VALUES ('T14', 'TVA 14 % → 20 % (electricity, other transport)'),
               ('T7', 'TVA 7 % → 10 % (refined sugar, water)')) x(code, label)
 WHERE c.code = x.code;

-- C6.29 (non-deductible TVA is posted by tva.nonded_draft, F6.56)
UPDATE core.template t SET active = false WHERE t.code = 'TVA_NONDED' AND t.active;

-- P3.10 (this migration's row, then the one the TVA defaults of the tva migration lacked)
SELECT core.audit('referential', 'seed', 'migration', 'ref_fixes', NULL,
                  jsonb_build_object('accounts', (SELECT count(*) FROM core.account), 'tva_codes', (SELECT count(*) FROM core.tva_code),
                                     'tva_rates', (SELECT count(*) FROM core.tva_rate),
                                     'active_templates', (SELECT count(*) FROM core.template WHERE active)),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');
-- C16.14 (only where tva is installed: core migrations alone build a database)
DO $$
BEGIN
  IF to_regclass('tva.deadline_rule') IS NOT NULL THEN
    EXECUTE $q$
      SELECT core.audit('rule', 'seed', 'migration', 'tva', NULL,
                        jsonb_build_object('deadline_rules', (SELECT count(*) FROM tva.deadline_rule),
                                           'cash_limits', (SELECT count(*) FROM tva.cash_limit),
                                           'nondeductible_prefixes', (SELECT count(*) FROM tva.nondeductible_prefix),
                                           'account_roles', (SELECT count(*) FROM tva.account_role)),
                        NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local')$q$;
  END IF;
END
$$;
SELECT set_config('sync.audited', '', true);

-- migrate:down
