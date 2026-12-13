-- migrate:up

-- P3.4, P3.7
-- Core reference data: journals, TVA codes and rates, posting templates, plugins, export matrix.
-- Each plugin's migration seeds its own tables.

SET LOCAL ROLE sync_owner;
-- P3.10
SELECT set_config('sync.audited', 'on', true);

-- C5.7, C5.10
INSERT INTO core.journal (code, label, kind, account_no, system_only) VALUES
  ('ACH', 'Purchases', 'purchases', NULL, false),
  ('VTE', 'Sales', 'sales', NULL, false),
  ('BQ', 'Bank', 'bank', '5141', false),
  ('CAI', 'Cash', 'cash', '5161', false),
  ('OD', 'General', 'general', NULL, false),
  ('AN', 'Opening', 'opening', NULL, true);

-- C6.4
INSERT INTO core.tva_code (code, label, treatment) VALUES
  ('T20', 'TVA 20 %', 'taxable'),
  ('T10', 'TVA 10 %', 'taxable'),
  ('T14', 'TVA 14 % (old periods)', 'taxable'),
  ('T7', 'TVA 7 % (old periods)', 'taxable'),
  ('EXO_D', 'Exempt with deduction', 'exempt_with_deduction'),
  ('EXO', 'Exempt without deduction', 'exempt_without_deduction'),
  ('EXPORT', 'Export', 'export'),
  ('SUSP', 'Suspended', 'suspension'),
  ('HC', 'Out of scope', 'out_of_scope');

-- P3.6
-- LF 2024 steps: 7 % goes to 10 % and 14 % to 20 % over 2024, 2025 and 2026.
INSERT INTO core.tva_rate (code, rate, valid_from, label) VALUES
  ('T20', 0.20, '2020-01-01', 'Standard rate'),
  ('T10', 0.10, '2020-01-01', 'Reduced rate'),
  ('T14', 0.14, '2020-01-01', 'Reduced rate'),
  ('T14', 0.16, '2024-01-01', 'LF 2024, step 1'),
  ('T14', 0.18, '2025-01-01', 'LF 2024, step 2'),
  ('T14', 0.20, '2026-01-01', 'LF 2024, step 3'),
  ('T7', 0.07, '2020-01-01', 'Reduced rate'),
  ('T7', 0.08, '2024-01-01', 'LF 2024, step 1'),
  ('T7', 0.09, '2025-01-01', 'LF 2024, step 2'),
  ('T7', 0.10, '2026-01-01', 'LF 2024, step 3'),
  ('EXO_D', 0, '2020-01-01', 'Exempt'),
  ('EXO', 0, '2020-01-01', 'Exempt'),
  ('EXPORT', 0, '2020-01-01', 'Export'),
  ('SUSP', 0, '2020-01-01', 'Suspended'),
  ('HC', 0, '2020-01-01', 'Out of scope');

-- C6.19, C6.20, C6.21, C6.22, C6.23, C6.24, C6.25, C6.26, C6.27, C6.28, C6.29, C6.30, C6.31
INSERT INTO core.template (code, version, label, journal_code)
SELECT x.code, 1, x.label, x.journal FROM (VALUES
  ('PUR_EXP', 'Purchase, expense', 'ACH'),
  ('PUR_ASSET', 'Purchase, fixed asset', 'ACH'),
  ('PUR_CASH', 'Purchase paid in cash', 'CAI'),
  ('PUR_CREDIT', 'Supplier credit note', 'ACH'),
  ('SALE', 'Sale', 'VTE'),
  ('SALE_CREDIT', 'Customer credit note', 'VTE'),
  ('CUST_PAY', 'Customer payment by bank', 'BQ'),
  ('CUST_PAY_CASH', 'Customer payment in cash', 'CAI'),
  ('SUPP_PAY', 'Supplier payment by bank', 'BQ'),
  ('SUPP_PAY_CASH', 'Supplier payment in cash', 'CAI'),
  ('BANK_FEE', 'Bank fee', 'BQ'),
  ('TVA_PAY', 'TVA payment', 'BQ'),
  ('TVA_NONDED', 'Non-deductible TVA', 'OD'),
  ('CUST_ADVANCE', 'Customer advance', 'BQ'),
  ('ADVANCE_APPLY', 'Advance applied to an invoice', 'OD')) x(code, label, journal);

INSERT INTO core.template_line (template_code, template_version, line_no, side, account_source, account_no,
                                account_param, allowed_prefix, amount_kind, with_party)
SELECT x.code, 1, x.n, x.side, x.src, x.acc, x.par, x.pre, x.kind, x.party FROM (VALUES
  ('PUR_EXP', 1, 'D', 'param', NULL, 'expense', '6', 'ht', false),
  ('PUR_EXP', 2, 'D', 'fixed', '34552', NULL, NULL, 'tva', false),
  ('PUR_EXP', 3, 'C', 'fixed', '4411', NULL, NULL, 'ttc', true),
  ('PUR_ASSET', 1, 'D', 'param', NULL, 'asset', '2', 'ht', false),
  ('PUR_ASSET', 2, 'D', 'fixed', '34551', NULL, NULL, 'tva', false),
  ('PUR_ASSET', 3, 'C', 'fixed', '4481', NULL, NULL, 'ttc', true),
  ('PUR_CASH', 1, 'D', 'param', NULL, 'expense', '6', 'ht', false),
  ('PUR_CASH', 2, 'D', 'fixed', '34552', NULL, NULL, 'tva', false),
  ('PUR_CASH', 3, 'C', 'journal', NULL, NULL, NULL, 'ttc', true),
  ('PUR_CREDIT', 1, 'D', 'fixed', '4411', NULL, NULL, 'ttc', true),
  ('PUR_CREDIT', 2, 'C', 'param', NULL, 'expense', '6', 'ht', false),
  ('PUR_CREDIT', 3, 'C', 'fixed', '34552', NULL, NULL, 'tva', false),
  ('SALE', 1, 'D', 'fixed', '3421', NULL, NULL, 'ttc', true),
  ('SALE', 2, 'C', 'param', NULL, 'revenue', '71', 'ht', false),
  ('SALE', 3, 'C', 'fixed', '4455', NULL, NULL, 'tva', false),
  ('SALE_CREDIT', 1, 'D', 'param', NULL, 'revenue', '71', 'ht', false),
  ('SALE_CREDIT', 2, 'D', 'fixed', '4455', NULL, NULL, 'tva', false),
  ('SALE_CREDIT', 3, 'C', 'fixed', '3421', NULL, NULL, 'ttc', true),
  ('CUST_PAY', 1, 'D', 'journal', NULL, NULL, NULL, 'amount', false),
  ('CUST_PAY', 2, 'C', 'fixed', '3421', NULL, NULL, 'amount', true),
  ('CUST_PAY_CASH', 1, 'D', 'journal', NULL, NULL, NULL, 'amount', false),
  ('CUST_PAY_CASH', 2, 'C', 'fixed', '3421', NULL, NULL, 'amount', true),
  ('SUPP_PAY', 1, 'D', 'fixed', '4411', NULL, NULL, 'amount', true),
  ('SUPP_PAY', 2, 'C', 'journal', NULL, NULL, NULL, 'amount', false),
  ('SUPP_PAY_CASH', 1, 'D', 'fixed', '4411', NULL, NULL, 'amount', true),
  ('SUPP_PAY_CASH', 2, 'C', 'journal', NULL, NULL, NULL, 'amount', false),
  ('BANK_FEE', 1, 'D', 'fixed', '6147', NULL, NULL, 'ht', false),
  ('BANK_FEE', 2, 'D', 'fixed', '34552', NULL, NULL, 'tva', false),
  ('BANK_FEE', 3, 'C', 'journal', NULL, NULL, NULL, 'ttc', false),
  ('TVA_PAY', 1, 'D', 'fixed', '4456', NULL, NULL, 'amount', false),
  ('TVA_PAY', 2, 'C', 'journal', NULL, NULL, NULL, 'amount', false),
  ('TVA_NONDED', 1, 'D', 'param', NULL, 'expense', '6', 'amount', false),
  ('TVA_NONDED', 2, 'C', 'fixed', '34552', NULL, NULL, 'amount', false),
  ('CUST_ADVANCE', 1, 'D', 'journal', NULL, NULL, NULL, 'amount', false),
  ('CUST_ADVANCE', 2, 'C', 'fixed', '4421', NULL, NULL, 'amount', true),
  ('ADVANCE_APPLY', 1, 'D', 'fixed', '4421', NULL, NULL, 'amount', true),
  ('ADVANCE_APPLY', 2, 'C', 'fixed', '3421', NULL, NULL, 'amount', true)) x(code, n, side, src, acc, par, pre, kind, party);

-- C16.10
-- C16.6 GUARD
INSERT INTO core.plugin (code, db_role, meta_key, reaction_order) VALUES
  ('inbox', 'sync_inbox', 'inbox', NULL),
  ('inv', 'sync_inv', 'inv', 10),
  ('bank', 'sync_bank', 'bank', 20),
  ('tva', 'sync_tva', 'tva', 30),
  ('rep', 'sync_rep', 'rep', NULL),
  ('close', 'sync_close', 'close', NULL),
  ('home', 'sync_home', 'home', NULL),
  ('cmd', 'sync_cmd', 'cmd', NULL);

-- C15.10, F11.10
INSERT INTO core.export_role (kind, role)
SELECT k::core.export_kind, r::core.app_role
  FROM unnest(ARRAY['trial_balance', 'general_ledger', 'journal', 'cpc', 'bilan', 'tva_return', 'aged_balance',
                    'bank_reconciliation', 'invoice', 'ledger_csv', 'inventory_book']) k,
       unnest(ARRAY['accountant', 'finance_manager', 'auditor']) r
UNION ALL
SELECT x.k::core.export_kind, x.r::core.app_role
  FROM (VALUES ('party_data', 'finance_manager'), ('audit_extract', 'auditor'), ('security_log', 'sysadmin')) x(k, r);

-- C5.1 (the one company row; the Finance manager fills in its profile, C5.3)
INSERT INTO core.company (id, name) VALUES (1, 'My company') ON CONFLICT DO NOTHING;

RESET ROLE;

-- P3.10
SELECT core.audit('rule', 'seed', 'migration', 'ref_rules', NULL,
                  jsonb_build_object('journals', (SELECT count(*) FROM core.journal), 'tva_codes', (SELECT count(*) FROM core.tva_code),
                                     'tva_rates', (SELECT count(*) FROM core.tva_rate), 'templates', (SELECT count(*) FROM core.template),
                                     'plugins', (SELECT count(*) FROM core.plugin), 'export_roles', (SELECT count(*) FROM core.export_role),
                                     'company', (SELECT count(*) FROM core.company)),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');
SELECT set_config('sync.audited', '', true);

-- migrate:down
