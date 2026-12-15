-- migrate:up

-- P3.4, P3.5, P3.10
-- The CGNC accounts of the statement lines added with the reports (conversion difference details, provisions on
-- financial fixed assets, called unpaid capital) and the provision charges a fresh chart lacked, with their
-- official French labels.

SET LOCAL ROLE sync_owner;
-- P3.10
SELECT set_config('sync.audited', 'on', true);

-- P3.5 (F7.27; F7.10 with 6196 for 394, 6392 for 294 and 295)
INSERT INTO core.account (number, label, needs_party) VALUES
  ('1710', 'Augmentation des créances immobilisées', false),
  ('1720', 'Diminution des dettes de financement', false),
  ('2710', 'Diminution des créances immobilisées', false),
  ('2720', 'Augmentation des dettes de financement', false),
  ('2941', 'Provisions pour dépréciation des prêts immobilisés', false),
  ('2948', 'Provisions pour dépréciation des autres créances financières', false),
  ('2951', 'Provisions pour dépréciation des titres de participation', false),
  ('2958', 'Provisions pour dépréciation des autres titres immobilisés', false),
  ('3462', 'Actionnaires, capital souscrit et appelé, non versé', false),
  ('6196', 'Dotations d''exploitation aux provisions pour dépréciation de l''actif circulant', false),
  ('6392', 'Dotations aux provisions pour dépréciation des immobilisations financières', false);

RESET ROLE;

-- P3.10
SELECT core.audit('referential', 'seed', 'migration', 'ref_report_accounts', NULL,
                  jsonb_build_object('accounts', (SELECT count(*) FROM core.account)),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');
SELECT set_config('sync.audited', '', true);

-- migrate:down
