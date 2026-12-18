-- Scenario `june` (C14.9 to C14.17): Sync Demo SARL, fiscal year 2025, demo date 29/06/2025.
-- Every request runs as a demo user through pg_temp.act, one statement each (lib.sql); the demo date moves through
-- day.sh (C14.7).

-- ------------------------------------------------------------------ users (C14.10)

SELECT pg_temp.sign_in('ilyas', 'ilyas@sync-demo.ma', :'boot');
SELECT pg_temp.act('ilyas', format('SELECT core.change_password(%L, %L)', :'boot', 'Ilyas-demo-2025'), '/rpc/change_password');

SELECT gen_random_uuid() AS tmp_salma, gen_random_uuid() AS tmp_kenza, gen_random_uuid() AS tmp_omar \gset
SELECT pg_temp.act('ilyas', format('SELECT core.user_create(%L, %L, %L, %L)', 'salma@sync-demo.ma', 'Salma Alaoui', 'accountant', :'tmp_salma'));
SELECT pg_temp.act('ilyas', format('SELECT core.user_create(%L, %L, %L, %L)', 'kenza@sync-demo.ma', 'Kenza Bennani', 'finance_manager', :'tmp_kenza'));
SELECT pg_temp.act('ilyas', format('SELECT core.user_create(%L, %L, %L, %L)', 'omar@sync-demo.ma', 'Omar Tazi', 'auditor', :'tmp_omar'));

SELECT pg_temp.sign_in('salma', 'salma@sync-demo.ma', :'tmp_salma');
SELECT pg_temp.act('salma', format('SELECT core.change_password(%L, %L)', :'tmp_salma', 'Salma-demo-2025'), '/rpc/change_password');
SELECT pg_temp.sign_in('kenza', 'kenza@sync-demo.ma', :'tmp_kenza');
SELECT pg_temp.act('kenza', format('SELECT core.change_password(%L, %L)', :'tmp_kenza', 'Kenza-demo-2025'), '/rpc/change_password');
SELECT pg_temp.sign_in('omar', 'omar@sync-demo.ma', :'tmp_omar');
SELECT pg_temp.act('omar', format('SELECT core.change_password(%L, %L)', :'tmp_omar', 'Omar-demo-2025'), '/rpc/change_password');

-- ------------------------------------------------------------------ company, year, TVA, bank (C14.9, C14.11)

SELECT pg_temp.act('kenza', $q$SELECT core.company_update('{"name": "Sync Demo SARL", "legal_form": "SARL", "address": "12, rue des Orangers", "city": "Agadir", "ice": "001876540000109", "if_number": "40218765", "rc_number": "RC 51287", "tp_number": "48103377", "cnss_number": "8741203", "capital": 100000, "phone": "0528 21 40 50", "email": "contact@sync-demo.ma"}')$q$);
SELECT pg_temp.act('kenza', $q$SELECT core.fiscal_year_open('2025', '2025-01-01', '2025-12-31')$q$);
SELECT pg_temp.act('kenza', $q$SELECT tva.setting_add('2025-01-01', 'encaissements', 'monthly')$q$);
SELECT pg_temp.act('kenza', $q$SELECT bank.account_set('5141', 'BQ', 'Banque Al Amal', '011780514100000000000053')$q$);

-- ------------------------------------------------------------------ customers and suppliers (C14.8)

SELECT pg_temp.act('salma', $q$INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES
  ('customer', 'Acme SARL', true, '002451380000205', '8, boulevard Hassan II', 'Agadir'),
  ('customer', 'Atlas Trading', true, '003117760000378', '41, avenue Mohammed V', 'Marrakech'),
  ('customer', 'Hôtel Medina', true, '004229810000408', 'Place Assarag', 'Taroudant'),
  ('customer', 'Sahara Foods', true, '005113670000516', 'Zone industrielle Tassila', 'Agadir'),
  ('supplier', 'Imprimerie Nour', true, '006337720000618', '3, rue Ibn Battouta', 'Agadir'),
  ('supplier', 'Énergie du Souss', true, '007286450000765', 'Avenue des FAR', 'Agadir'),
  ('supplier', 'Al Baraka Market', true, '008194530000810', 'Route de Marrakech', 'Inezgane'),
  ('supplier', 'Atlas Logistique', true, '009001230000969', 'Port d''Agadir', 'Agadir')$q$);

-- ------------------------------------------------------------------ bank statement format

SELECT pg_temp.act('kenza', $q$SELECT bank.profile_set(NULL, '{"account_no": "5141", "name": "Banque Al Amal CSV", "delimiter": ";", "encoding": "utf-8", "date_format": "dd/mm/yyyy", "decimal_sep": ",", "col_date": 1, "col_label": 2, "col_amount": 3}')$q$);

-- ------------------------------------------------------------------ opening balances on 1 January (C14.13)

\set ok `sh :here/day.sh 2025-01-02`
SELECT pg_temp.need(:'ok', 'demo date 02/01/2025');

SELECT * FROM pg_temp.hand('OPEN', 'OD', '2025-01-01', 'Opening balances', 'OUV-2025',
  '[["2340", 60000, 0], ["3111", 14000, 0], ["5141", 24000, 0], ["5161", 2000, 0], ["1111", 0, 100000]]') \gexec

-- ------------------------------------------------------------------ January to May (C14.12, C14.14)
-- Each month's documents are booked in the first days of the next; that month's statement is then imported and
-- matched, its TVA return validated and filed, its checklist ticked and the month closed; its TVA is paid on the 20th.

\set ok `sh :here/day.sh 2025-02-03`
SELECT pg_temp.need(:'ok', 'demo date 03/02/2025');
SELECT * FROM pg_temp.invoice('P1', 'purchase', 'Al Baraka Market', '2025-01-08', 3000, '6111', 'BA-0114') \gexec
SELECT * FROM pg_temp.invoice('S1', 'sale', 'Acme SARL', '2025-01-10', 8000, '7111') \gexec
SELECT * FROM pg_temp.invoice('S2', 'sale', 'Atlas Trading', '2025-01-15', 5000, '7111') \gexec
SELECT * FROM pg_temp.pay('P1', '2025-01-20') \gexec
SELECT * FROM pg_temp.invoice('P2', 'purchase', 'Imprimerie Nour', '2025-01-22', 500, '6122', 'IN-2025-03', 'T20', 'Office supplies') \gexec
SELECT * FROM pg_temp.pay('S1', '2025-01-28') \gexec
SELECT * FROM pg_temp.statement('jan', '2025-01-02', '2025-01-31', '24000') \gexec
SELECT * FROM pg_temp.matches('jan') \gexec
SELECT * FROM pg_temp.tva_return('2025-01-01') \gexec
SELECT * FROM pg_temp.close_month('2025-01-01') \gexec
\set ok `sh :here/day.sh 2025-02-20`
SELECT pg_temp.need(:'ok', 'demo date 20/02/2025');
SELECT * FROM pg_temp.tva_pay('2025-01-01') \gexec

\set ok `sh :here/day.sh 2025-03-03`
SELECT pg_temp.need(:'ok', 'demo date 03/03/2025');
SELECT * FROM pg_temp.pay('P2', '2025-02-05') \gexec
SELECT * FROM pg_temp.invoice('S3', 'sale', 'Hôtel Medina', '2025-02-06', 6000, '7111') \gexec
SELECT * FROM pg_temp.invoice('P3', 'purchase', 'Al Baraka Market', '2025-02-10', 2500, '6111', 'BA-0151') \gexec
SELECT * FROM pg_temp.pay('S2', '2025-02-12') \gexec
SELECT * FROM pg_temp.invoice('S4', 'sale', 'Acme SARL', '2025-02-18', 9000, '7111') \gexec
SELECT * FROM pg_temp.invoice('P4', 'purchase', 'Atlas Logistique', '2025-02-20', 1200, '6142', 'AL-778', 'T20', 'Transport') \gexec
SELECT * FROM pg_temp.pay('P3', '2025-02-25') \gexec
SELECT * FROM pg_temp.statement('feb', '2025-02-01', '2025-02-28', 'jan-closing') \gexec
SELECT * FROM pg_temp.matches('feb') \gexec
SELECT * FROM pg_temp.tva_return('2025-02-01') \gexec
SELECT * FROM pg_temp.close_month('2025-02-01') \gexec
\set ok `sh :here/day.sh 2025-03-20`
SELECT pg_temp.need(:'ok', 'demo date 20/03/2025');
SELECT * FROM pg_temp.tva_pay('2025-02-01') \gexec

\set ok `sh :here/day.sh 2025-04-03`
SELECT pg_temp.need(:'ok', 'demo date 03/04/2025');
SELECT * FROM pg_temp.pay('S3', '2025-03-05') \gexec
SELECT * FROM pg_temp.invoice('S5', 'sale', 'Sahara Foods', '2025-03-08', 10000, '7111') \gexec
SELECT * FROM pg_temp.pay('P4', '2025-03-10') \gexec
SELECT * FROM pg_temp.invoice('P5', 'purchase', 'Énergie du Souss', '2025-03-12', 400, '6125', 'ES-25-0312', 'T14', 'Electricity') \gexec
SELECT * FROM pg_temp.pay('S4', '2025-03-14') \gexec
SELECT * FROM pg_temp.invoice('P6', 'purchase', 'Al Baraka Market', '2025-03-15', 3500, '6111', 'BA-0203') \gexec
SELECT * FROM pg_temp.invoice('S6', 'sale', 'Acme SARL', '2025-03-20', 4000, '7111') \gexec
SELECT * FROM pg_temp.pay('P5', '2025-03-25') \gexec
SELECT * FROM pg_temp.pay('S5', '2025-03-30') \gexec
SELECT * FROM pg_temp.statement('mar', '2025-03-01', '2025-03-31', 'feb-closing') \gexec
SELECT * FROM pg_temp.matches('mar') \gexec
SELECT * FROM pg_temp.tva_return('2025-03-01') \gexec
SELECT * FROM pg_temp.close_month('2025-03-01') \gexec
\set ok `sh :here/day.sh 2025-04-20`
SELECT pg_temp.need(:'ok', 'demo date 20/04/2025');
SELECT * FROM pg_temp.tva_pay('2025-03-01') \gexec

\set ok `sh :here/day.sh 2025-05-03`
SELECT pg_temp.need(:'ok', 'demo date 03/05/2025');
SELECT * FROM pg_temp.pay('P6', '2025-04-02') \gexec
SELECT * FROM pg_temp.invoice('S7', 'sale', 'Acme SARL', '2025-04-05', 11000, '7111') \gexec
SELECT * FROM pg_temp.invoice('P7', 'purchase', 'Imprimerie Nour', '2025-04-09', 900, '6122', 'IN-2025-11', 'T20', 'Office supplies') \gexec
SELECT * FROM pg_temp.invoice('P8', 'purchase', 'Atlas Logistique', '2025-04-14', 1500, '6142', 'AL-812', 'T20', 'Transport') \gexec
SELECT * FROM pg_temp.invoice('S8', 'sale', 'Hôtel Medina', '2025-04-18', 7000, '7111') \gexec
SELECT * FROM pg_temp.invoice('S13', 'sale', 'Atlas Trading', '2025-04-25', 4000, '7111') \gexec
SELECT * FROM pg_temp.invoice('S14', 'sale', 'Hôtel Medina', '2025-04-28', 3500, '7111') \gexec
SELECT * FROM pg_temp.pay('S7', '2025-04-28') \gexec
SELECT * FROM pg_temp.pay('P8', '2025-04-29') \gexec
SELECT * FROM pg_temp.pay('P7', '2025-04-30') \gexec
SELECT * FROM pg_temp.statement('apr', '2025-04-01', '2025-04-30', 'mar-closing') \gexec
SELECT * FROM pg_temp.matches('apr') \gexec
SELECT * FROM pg_temp.tva_return('2025-04-01') \gexec
SELECT * FROM pg_temp.close_month('2025-04-01') \gexec
\set ok `sh :here/day.sh 2025-05-20`
SELECT pg_temp.need(:'ok', 'demo date 20/05/2025');
SELECT * FROM pg_temp.tva_pay('2025-04-01') \gexec

-- May: booked, its statement imported and matched; its return not prepared and the month left open (demo steps 5, 7).
-- Result 30 670,00 (C14.14).
\set ok `sh :here/day.sh 2025-06-03`
SELECT pg_temp.need(:'ok', 'demo date 03/06/2025');
SELECT * FROM pg_temp.invoice('S9', 'sale', 'Acme SARL', '2025-05-06', 12000, '7111') \gexec
SELECT * FROM pg_temp.invoice('P9', 'purchase', 'Al Baraka Market', '2025-05-07', 3900, '6111', 'BA-0266') \gexec
SELECT * FROM pg_temp.invoice('S10', 'sale', 'Sahara Foods', '2025-05-12', 14200, '7111') \gexec
SELECT * FROM pg_temp.invoice('P10', 'purchase', 'Atlas Logistique', '2025-05-13', 2100, '6142', 'AL-851', 'T20', 'Transport') \gexec
SELECT * FROM pg_temp.pay('S8', '2025-05-15') \gexec
SELECT * FROM pg_temp.invoice('P11', 'purchase', 'Imprimerie Nour', '2025-05-19', 1100, '6122', 'IN-2025-17', 'T20', 'Office supplies') \gexec
SELECT * FROM pg_temp.invoice('S11', 'sale', 'Atlas Trading', '2025-05-20', 6000, '7111') \gexec
SELECT * FROM pg_temp.pay('P9', '2025-05-21') \gexec
SELECT * FROM pg_temp.invoice('P12', 'purchase', 'Énergie du Souss', '2025-05-23', 430, '6125', 'ES-25-0523', 'T14', 'Electricity') \gexec
SELECT * FROM pg_temp.invoice('S12', 'sale', 'Hôtel Medina', '2025-05-26', 6000, '7111') \gexec
SELECT * FROM pg_temp.pay('S9', '2025-05-27') \gexec
SELECT * FROM pg_temp.pay('P12', '2025-05-29') \gexec
SELECT * FROM pg_temp.pay('S10', '2025-05-30') \gexec
SELECT * FROM pg_temp.pay('S11', '2025-05-30') \gexec
SELECT * FROM pg_temp.statement('may', '2025-05-01', '2025-05-31', 'apr-closing') \gexec
SELECT * FROM pg_temp.matches('may') \gexec

-- ------------------------------------------------------------------ June (C14.15): the mockup's month, up to 29/06/2025

\set ok `sh :here/day.sh 2025-06-28`
SELECT pg_temp.need(:'ok', 'demo date 28/06/2025');
SELECT pg_temp.act('salma', $q$INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES
  ('supplier', 'Souss Carburants', true, '004700110000287', 'Station Tikiouine', 'Agadir')$q$);
SELECT * FROM pg_temp.invoice('S15', 'sale', 'Acme SARL', '2025-06-02', 5000, '7111') \gexec
SELECT * FROM pg_temp.invoice('P13', 'purchase', 'Al Baraka Market', '2025-06-03', 1850, '6122', 'F-87990', 'T20', 'Office supplies') \gexec
SELECT * FROM pg_temp.pay('S15', '2025-06-05') \gexec
SELECT * FROM pg_temp.invoice('S16', 'sale', 'Atlas Trading', '2025-06-08', 7400, '7111') \gexec
SELECT * FROM pg_temp.invoice('P14', 'purchase', 'Imprimerie Nour', '2025-06-10', 3200, '6111', 'IN-2025-21', 'T20', 'Printing') \gexec
SELECT * FROM pg_temp.hand('CAI0612', 'CAI', '2025-06-12', 'Counter sale', 'TK-0612', '[["5161", 960, 0], ["7111", 0, 800, "T20"], ["4455", 0, 160, "T20"]]') \gexec
SELECT * FROM pg_temp.pay('P13', '2025-06-16') \gexec
SELECT * FROM pg_temp.invoice('S17', 'sale', 'Sahara Foods', '2025-06-17', 12600, '7111') \gexec
SELECT * FROM pg_temp.invoice('P15', 'purchase', 'Atlas Logistique', '2025-06-19', 2400, '6142', 'AL-903', 'T20', 'Transport') \gexec
SELECT * FROM pg_temp.pay('S13', '2025-06-20', 2400) \gexec
SELECT * FROM pg_temp.hand('FEE0621', 'BQ', '2025-06-21', 'Account fees', 'FR-0621', '[["6147", 180, 0], ["5141", 0, 180]]') \gexec
SELECT * FROM pg_temp.pay('P14', '2025-06-26', NULL, 'cheque', '000417') \gexec
SELECT * FROM pg_temp.pay('S16', '2025-06-27') \gexec
SELECT * FROM pg_temp.invoice('S19', 'sale', 'Sahara Foods', '2025-06-28', 8800, '7111') \gexec

-- The bank's June statement up to 27/06: the cheque is not on it yet; a transfer, a card fee and the electricity
-- direct debit are not in the books yet (Home's bank task, the Bank screen).
SELECT * FROM pg_temp.statement('jun', '2025-06-01', '2025-06-27', 'may-closing', ARRAY['pay-P14'],
  '[{"op_date": "2025-06-23", "label": "FRAIS CARTE", "amount": -65},
    {"op_date": "2025-06-24", "label": "PRLV ENERGIE DU SOUSS", "amount": -430.20},
    {"op_date": "2025-06-25", "label": "VIR SAHARA FOODS", "amount": 15120}]') \gexec
SELECT * FROM pg_temp.matches('jun') \gexec

-- Three drafts (C14.15): Acme's sale and the electricity wait for Kenza; Imprimerie Nour's has no piece yet.
SELECT * FROM pg_temp.invoice('S18', 'sale', 'Acme SARL', '2025-06-24', 5300, '7111', NULL, 'T20', 'Goods', 'submitted') \gexec
SELECT * FROM pg_temp.hand('ELEC0624', 'BQ', '2025-06-24', 'Electricity June', 'ES-25-0624',
  '[["6125", 377.37, 0, "T14"], ["34552", 52.83, 0, "T14"], ["5141", 0, 430.20]]', 'submitted') \gexec
SELECT * FROM pg_temp.hand('NOUR0626', 'ACH', '2025-06-26', 'Printing', NULL,
  '[["6111", 1420, 0, "T20"], ["34552", 284, 0, "T20"], ["4411", 0, 1704, null, "Imprimerie Nour"]]', 'saved') \gexec

-- The Inbox: four documents in, none booked yet.
\set f1 `base64 -w0 :here/documents/al-baraka-F-88214.pdf`
\set f2 `base64 -w0 :here/documents/souss-carburants-ticket.pdf`
\set f3 `base64 -w0 :here/documents/energie-du-souss-juin.pdf`
\set f4 `base64 -w0 :here/documents/imprimerie-nour-devis.pdf`
SELECT pg_temp.upload('D1', :'f1', 'Al Baraka F-88214.pdf');
SELECT pg_temp.upload('D2', :'f2', 'Ticket carburant 25-06.pdf');
SELECT pg_temp.upload('D3', :'f3', 'Energie du Souss juin.pdf');
SELECT pg_temp.upload('D4', :'f4', 'Devis Imprimerie Nour.pdf');

\set ok `sh :here/day.sh 2025-06-29`
SELECT pg_temp.need(:'ok', 'demo date 29/06/2025');

-- Kenza's email locked for one address, after her last step (C14.16).
SELECT pg_temp.fail_sign_in('kenza@sync-demo.ma', '192.0.2.66', 1);
SELECT pg_temp.fail_sign_in('kenza@sync-demo.ma', '192.0.2.66', 2);
SELECT pg_temp.fail_sign_in('kenza@sync-demo.ma', '192.0.2.66', 3);
SELECT pg_temp.fail_sign_in('kenza@sync-demo.ma', '192.0.2.66', 4);
SELECT pg_temp.fail_sign_in('kenza@sync-demo.ma', '192.0.2.66', 5) AS lock \gset
SELECT pg_temp.need(CASE WHEN :'lock' = 'SYNC-AUTH-02' THEN 'ok' END, 'the lock of Kenza''s email from 192.0.2.66');
