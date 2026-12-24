-- Scenario `june` (C14.9 to C14.17): demo date 29/06/2025.
\ir base.sql

-- ------------------------------------------------------------------ June (C14.15): the mockup's month, up to 29/06/2025

\ir june-books.sql

-- The bank's June statement up to 27/06: the cheque is not on it yet; a transfer, a card fee and the electricity
-- direct debit are not in the books yet (Home's bank task, the Bank screen).
SELECT * FROM pg_temp.statement('jun', '2025-06-01', '2025-06-27', 'may-closing', ARRAY['pay-P14'],
  '[{"op_date": "2025-06-23", "label": "FRAIS CARTE", "amount": -65},
    {"op_date": "2025-06-24", "label": "PRLV ENERGIE DU SOUSS", "amount": -430.20},
    {"op_date": "2025-06-25", "label": "VIR SAHARA FOODS", "amount": 15120}]') \gexec
SELECT * FROM pg_temp.matches('jun') \gexec

-- Three drafts (C14.15): Acme's sale and the electricity wait for Ilyas; Imprimerie Nour's has no piece yet.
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

-- Ilyas's email locked for one address, after his last step (C14.16).
SELECT pg_temp.fail_sign_in('ilyas@sync-demo.ma', '192.0.2.66', 1);
SELECT pg_temp.fail_sign_in('ilyas@sync-demo.ma', '192.0.2.66', 2);
SELECT pg_temp.fail_sign_in('ilyas@sync-demo.ma', '192.0.2.66', 3);
SELECT pg_temp.fail_sign_in('ilyas@sync-demo.ma', '192.0.2.66', 4);
SELECT pg_temp.fail_sign_in('ilyas@sync-demo.ma', '192.0.2.66', 5) AS lock \gset
SELECT pg_temp.need(CASE WHEN :'lock' = 'SYNC-AUTH-02' THEN 'ok' END, 'the lock of Ilyas''s email from 192.0.2.66');
