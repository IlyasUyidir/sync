-- Scenario `yearend` (C14.18, demo step 9): the same company, demo date 05/01/2026. January to November are closed;
-- December closes on its own; the year waits for its last checklist item, the corporate tax.
\ir base.sql

-- ------------------------------------------------------------------ May closed, its TVA paid

SELECT * FROM pg_temp.tva_return('2025-05-01') \gexec
SELECT * FROM pg_temp.close_month('2025-05-01') \gexec
\set ok `sh :here/day.sh 2025-06-20`
SELECT pg_temp.need(:'ok', 'demo date 20/06/2025');
SELECT * FROM pg_temp.tva_pay('2025-05-01') \gexec

-- ------------------------------------------------------------------ June: the mockup's month, then what `june` leaves open

\ir june-books.sql

\set ok `sh :here/day.sh 2025-07-03`
SELECT pg_temp.need(:'ok', 'demo date 03/07/2025');
SELECT * FROM pg_temp.hand('CARD0623', 'BQ', '2025-06-23', 'Card fee', 'FR-0623', '[["6147", 65, 0], ["5141", 0, 65]]') \gexec
SELECT * FROM pg_temp.hand('ELEC0624', 'BQ', '2025-06-24', 'Electricity June', 'ES-25-0624',
  '[["6125", 377.37, 0, "T14"], ["34552", 52.83, 0, "T14"], ["5141", 0, 430.20]]') \gexec
SELECT * FROM pg_temp.invoice('S18', 'sale', 'Acme SARL', '2025-06-24', 5300, '7111') \gexec
SELECT * FROM pg_temp.pay('S17', '2025-06-25') \gexec
SELECT * FROM pg_temp.invoice('P16', 'purchase', 'Imprimerie Nour', '2025-06-26', 1420, '6111', 'IN-2025-24', 'T20', 'Printing') \gexec
SELECT * FROM pg_temp.statement('jun', '2025-06-01', '2025-06-30', 'may-closing') \gexec
SELECT * FROM pg_temp.matches('jun') \gexec
SELECT * FROM pg_temp.tva_return('2025-06-01') \gexec
SELECT * FROM pg_temp.close_month('2025-06-01') \gexec
\set ok `sh :here/day.sh 2025-07-20`
SELECT pg_temp.need(:'ok', 'demo date 20/07/2025');
SELECT * FROM pg_temp.tva_pay('2025-06-01') \gexec

-- ------------------------------------------------------------------ July to November: a warehouse rented from July

\set ok `sh :here/day.sh 2025-08-04`
SELECT pg_temp.need(:'ok', 'demo date 04/08/2025');
SELECT pg_temp.act('aya', $q$INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES
  ('supplier', 'Immobilière Tassila', true, '010265040000080', 'Zone industrielle Tassila', 'Agadir')$q$);
SELECT * FROM pg_temp.invoice('P17', 'purchase', 'Immobilière Tassila', '2025-07-01', 4000, '6131', 'LOY-07', 'T20', 'Warehouse rent') \gexec
SELECT * FROM pg_temp.pay('P10', '2025-07-02') \gexec
SELECT * FROM pg_temp.pay('P11', '2025-07-03') \gexec
SELECT * FROM pg_temp.pay('P17', '2025-07-04') \gexec
SELECT * FROM pg_temp.invoice('S20', 'sale', 'Acme SARL', '2025-07-07', 9500, '7111') \gexec
SELECT * FROM pg_temp.pay('S14', '2025-07-10') \gexec
SELECT * FROM pg_temp.invoice('P18', 'purchase', 'Al Baraka Market', '2025-07-11', 9200, '6111', 'BA-0318') \gexec
SELECT * FROM pg_temp.pay('S12', '2025-07-15') \gexec
SELECT * FROM pg_temp.invoice('S21', 'sale', 'Atlas Trading', '2025-07-18', 7800, '7111') \gexec
SELECT * FROM pg_temp.invoice('P19', 'purchase', 'Imprimerie Nour', '2025-07-21', 640, '6122', 'IN-2025-28', 'T20', 'Office supplies') \gexec
SELECT * FROM pg_temp.pay('S18', '2025-07-24') \gexec
SELECT * FROM pg_temp.pay('P15', '2025-07-25') \gexec
SELECT * FROM pg_temp.pay('S19', '2025-07-30') \gexec
SELECT * FROM pg_temp.statement('jul', '2025-07-01', '2025-07-31', 'jun-closing') \gexec
SELECT * FROM pg_temp.matches('jul') \gexec
SELECT * FROM pg_temp.tva_return('2025-07-01') \gexec
SELECT * FROM pg_temp.close_month('2025-07-01') \gexec
\set ok `sh :here/day.sh 2025-08-20`
SELECT pg_temp.need(:'ok', 'demo date 20/08/2025');
SELECT * FROM pg_temp.tva_pay('2025-07-01') \gexec

\set ok `sh :here/day.sh 2025-09-03`
SELECT pg_temp.need(:'ok', 'demo date 03/09/2025');
SELECT * FROM pg_temp.invoice('P20', 'purchase', 'Immobilière Tassila', '2025-08-01', 4000, '6131', 'LOY-08', 'T20', 'Warehouse rent') \gexec
SELECT * FROM pg_temp.pay('P20', '2025-08-04') \gexec
SELECT * FROM pg_temp.invoice('S22', 'sale', 'Hôtel Medina', '2025-08-05', 8200, '7111') \gexec
SELECT * FROM pg_temp.pay('P18', '2025-08-12') \gexec
SELECT * FROM pg_temp.pay('P16', '2025-08-13') \gexec
SELECT * FROM pg_temp.invoice('P21', 'purchase', 'Atlas Logistique', '2025-08-14', 1300, '6142', 'AL-951', 'T20', 'Transport') \gexec
SELECT * FROM pg_temp.pay('S20', '2025-08-20') \gexec
SELECT * FROM pg_temp.invoice('P22', 'purchase', 'Énergie du Souss', '2025-08-22', 510, '6125', 'ES-25-0822', 'T14', 'Electricity') \gexec
SELECT * FROM pg_temp.pay('P22', '2025-08-27') \gexec
SELECT * FROM pg_temp.statement('aug', '2025-08-01', '2025-08-31', 'jul-closing') \gexec
SELECT * FROM pg_temp.matches('aug') \gexec
SELECT * FROM pg_temp.tva_return('2025-08-01') \gexec
SELECT * FROM pg_temp.close_month('2025-08-01') \gexec
-- August leaves a TVA credit: nothing to pay, September's return takes it.

\set ok `sh :here/day.sh 2025-10-03`
SELECT pg_temp.need(:'ok', 'demo date 03/10/2025');
SELECT * FROM pg_temp.invoice('P23', 'purchase', 'Immobilière Tassila', '2025-09-01', 4000, '6131', 'LOY-09', 'T20', 'Warehouse rent') \gexec
SELECT * FROM pg_temp.pay('P23', '2025-09-03') \gexec
-- Acme's March invoice, five months late, paid by cheque
SELECT * FROM pg_temp.pay('S6', '2025-09-04', NULL, 'cheque', '000932') \gexec
SELECT * FROM pg_temp.invoice('S23', 'sale', 'Sahara Foods', '2025-09-08', 14500, '7111') \gexec
SELECT * FROM pg_temp.invoice('P24', 'purchase', 'Al Baraka Market', '2025-09-10', 12600, '6111', 'BA-0377') \gexec
SELECT * FROM pg_temp.pay('P19', '2025-09-15') \gexec
SELECT * FROM pg_temp.pay('S21', '2025-09-16') \gexec
SELECT * FROM pg_temp.invoice('S24', 'sale', 'Acme SARL', '2025-09-17', 10200, '7111') \gexec
SELECT * FROM pg_temp.pay('P21', '2025-09-19') \gexec
SELECT * FROM pg_temp.hand('FEE0921', 'BQ', '2025-09-21', 'Account fees', 'FR-0921', '[["6147", 180, 0], ["5141", 0, 180]]') \gexec
SELECT * FROM pg_temp.pay('S13', '2025-09-22') \gexec
SELECT * FROM pg_temp.statement('sep', '2025-09-01', '2025-09-30', 'aug-closing') \gexec
SELECT * FROM pg_temp.matches('sep') \gexec
SELECT * FROM pg_temp.tva_return('2025-09-01') \gexec
SELECT * FROM pg_temp.close_month('2025-09-01') \gexec
\set ok `sh :here/day.sh 2025-10-20`
SELECT pg_temp.need(:'ok', 'demo date 20/10/2025');
SELECT * FROM pg_temp.tva_pay('2025-09-01') \gexec

\set ok `sh :here/day.sh 2025-11-03`
SELECT pg_temp.need(:'ok', 'demo date 03/11/2025');
SELECT * FROM pg_temp.invoice('P25', 'purchase', 'Immobilière Tassila', '2025-10-01', 4000, '6131', 'LOY-10', 'T20', 'Warehouse rent') \gexec
SELECT * FROM pg_temp.pay('P25', '2025-10-03') \gexec
SELECT * FROM pg_temp.invoice('S25', 'sale', 'Atlas Trading', '2025-10-06', 9600, '7111') \gexec
SELECT * FROM pg_temp.pay('S22', '2025-10-07') \gexec
SELECT * FROM pg_temp.invoice('P26', 'purchase', 'Atlas Logistique', '2025-10-08', 1800, '6142', 'AL-1004', 'T20', 'Transport') \gexec
SELECT * FROM pg_temp.pay('P24', '2025-10-10') \gexec
SELECT * FROM pg_temp.invoice('S26', 'sale', 'Hôtel Medina', '2025-10-14', 6500, '7111') \gexec
SELECT * FROM pg_temp.invoice('P27', 'purchase', 'Al Baraka Market', '2025-10-16', 8400, '6111', 'BA-0421') \gexec
SELECT * FROM pg_temp.invoice('P28', 'purchase', 'Imprimerie Nour', '2025-10-20', 1500, '6144', 'IN-2025-37', 'T20', 'Leaflets') \gexec
SELECT * FROM pg_temp.pay('S23', '2025-10-28') \gexec
SELECT * FROM pg_temp.statement('oct', '2025-10-01', '2025-10-31', 'sep-closing') \gexec
SELECT * FROM pg_temp.matches('oct') \gexec
SELECT * FROM pg_temp.tva_return('2025-10-01') \gexec
SELECT * FROM pg_temp.close_month('2025-10-01') \gexec
\set ok `sh :here/day.sh 2025-11-20`
SELECT pg_temp.need(:'ok', 'demo date 20/11/2025');
SELECT * FROM pg_temp.tva_pay('2025-10-01') \gexec

\set ok `sh :here/day.sh 2025-12-03`
SELECT pg_temp.need(:'ok', 'demo date 03/12/2025');
SELECT * FROM pg_temp.invoice('P29', 'purchase', 'Immobilière Tassila', '2025-11-03', 4000, '6131', 'LOY-11', 'T20', 'Warehouse rent') \gexec
SELECT * FROM pg_temp.pay('P29', '2025-11-04') \gexec
SELECT * FROM pg_temp.invoice('S27', 'sale', 'Acme SARL', '2025-11-05', 12800, '7111') \gexec
SELECT * FROM pg_temp.invoice('P30', 'purchase', 'Al Baraka Market', '2025-11-10', 11800, '6111', 'BA-0466') \gexec
SELECT * FROM pg_temp.pay('P26', '2025-11-12') \gexec
SELECT * FROM pg_temp.pay('S24', '2025-11-14') \gexec
SELECT * FROM pg_temp.pay('P27', '2025-11-17') \gexec
SELECT * FROM pg_temp.invoice('S28', 'sale', 'Sahara Foods', '2025-11-18', 11300, '7111') \gexec
SELECT * FROM pg_temp.invoice('P31', 'purchase', 'Énergie du Souss', '2025-11-20', 540, '6125', 'ES-25-1120', 'T14', 'Electricity') \gexec
SELECT * FROM pg_temp.pay('P28', '2025-11-21') \gexec
SELECT * FROM pg_temp.pay('P31', '2025-11-26') \gexec
SELECT * FROM pg_temp.pay('S25', '2025-11-27') \gexec
SELECT * FROM pg_temp.statement('nov', '2025-11-01', '2025-11-30', 'oct-closing') \gexec
SELECT * FROM pg_temp.matches('nov') \gexec
SELECT * FROM pg_temp.tva_return('2025-11-01') \gexec
SELECT * FROM pg_temp.close_month('2025-11-01') \gexec
\set ok `sh :here/day.sh 2025-12-20`
SELECT pg_temp.need(:'ok', 'demo date 20/12/2025');
SELECT * FROM pg_temp.tva_pay('2025-11-01') \gexec

-- ------------------------------------------------------------------ December: its last entries, ready to close

\set ok `sh :here/day.sh 2026-01-03`
SELECT pg_temp.need(:'ok', 'demo date 03/01/2026');
SELECT * FROM pg_temp.invoice('P32', 'purchase', 'Immobilière Tassila', '2025-12-01', 4000, '6131', 'LOY-12', 'T20', 'Warehouse rent') \gexec
SELECT * FROM pg_temp.pay('P32', '2025-12-03') \gexec
SELECT * FROM pg_temp.invoice('S29', 'sale', 'Atlas Trading', '2025-12-04', 13500, '7111') \gexec
SELECT * FROM pg_temp.invoice('P33', 'purchase', 'Al Baraka Market', '2025-12-09', 14300, '6111', 'BA-0519') \gexec
SELECT * FROM pg_temp.pay('P30', '2025-12-10') \gexec
SELECT * FROM pg_temp.invoice('S30', 'sale', 'Hôtel Medina', '2025-12-11', 9200, '7111') \gexec
SELECT pg_temp.act('aya', $q$INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES
  ('supplier', 'Souss Informatique', true, '011374820000096', '27, rue de Marrakech', 'Agadir')$q$);
SELECT * FROM pg_temp.hand('PC1215', 'ACH', '2025-12-15', 'Two laptops', 'SI-2025-208',
  '[["2355", 18000, 0, "T20"], ["34551", 3600, 0, "T20"], ["4481", 0, 21600, null, "Souss Informatique"]]') \gexec
SELECT * FROM pg_temp.invoice('P34', 'purchase', 'Atlas Logistique', '2025-12-16', 2000, '6142', 'AL-1077', 'T20', 'Transport') \gexec
SELECT * FROM pg_temp.invoice('S31', 'sale', 'Acme SARL', '2025-12-19', 8700, '7111') \gexec
SELECT * FROM pg_temp.hand('FEE1221', 'BQ', '2025-12-21', 'Account fees', 'FR-1221', '[["6147", 180, 0], ["5141", 0, 180]]') \gexec
SELECT * FROM pg_temp.pay('S27', '2025-12-22') \gexec
SELECT * FROM pg_temp.pay('S28', '2025-12-29') \gexec

-- The year's own entries, dated 31/12/2025. Stock: the opening 14 000,00 out, the 16 500,00 counted in. Depreciation at
-- 20 % a year: the van 12 000,00, the laptops 300,00 for one month. Corporate tax: 17,5 % (2025, profits up to
-- 300 000,00) of the result before tax, 138 127,63.
SELECT * FROM pg_temp.hand('STOCK', 'OD', '2025-12-31', 'Closing stock', 'INV-2025',
  '[["6114", 14000, 0], ["3111", 0, 14000], ["3111", 16500, 0], ["6114", 0, 16500]]') \gexec
SELECT * FROM pg_temp.hand('DEPR', 'OD', '2025-12-31', 'Depreciation 2025', 'AMORT-2025',
  '[["6193", 12300, 0], ["2834", 0, 12000], ["2835", 0, 300]]') \gexec
SELECT * FROM pg_temp.hand('IS', 'OD', '2025-12-31', 'Corporate tax 2025', 'IS-2025',
  '[["6701", 24172.34, 0], ["4453", 0, 24172.34]]') \gexec
SELECT * FROM pg_temp.statement('dec', '2025-12-01', '2025-12-31', 'nov-closing') \gexec
SELECT * FROM pg_temp.matches('dec') \gexec
SELECT * FROM pg_temp.tva_return('2025-12-01', filed => false) \gexec
SELECT * FROM pg_temp.tick_month('2025-12-01') \gexec

-- The year's checklist, all but the corporate tax: ticking it is step 9's.
SELECT pg_temp.act('aya', $q$SELECT close.tick_set('stock_counted', (SELECT id FROM core.fiscal_year WHERE label = '2025'), true, 'Counted on 31/12: 16 500,00')$q$);
SELECT pg_temp.act('aya', $q$SELECT close.tick_set('depreciation_booked', (SELECT id FROM core.fiscal_year WHERE label = '2025'), true, NULL)$q$);

\set ok `sh :here/day.sh 2026-01-05`
SELECT pg_temp.need(:'ok', 'demo date 05/01/2026');

-- What step 9 starts from (C14.18), read as Ilyas: December has no blocker, and only December and the corporate tax
-- keep the year open.
SELECT pg_temp.act('ilyas', $q$SELECT string_agg(to_char(starts_on, 'MM') || cardinality(core.period_blockers(id)), ' ') FROM core.period WHERE status = 'open'$q$) AS months,
       pg_temp.act('ilyas', $q$SELECT string_agg(t.code, ' ' ORDER BY t.code) FROM core.fiscal_year y, close.year_track(y.id) t WHERE y.label = '2025' AND NOT t.ok$q$) AS year_waits \gset
SELECT pg_temp.need(CASE WHEN :'months' = '120' THEN 'ok' END, 'December, the only open month, ready to close (' || :'months' || ')');
SELECT pg_temp.need(CASE WHEN :'year_waits' = 'corporate_tax_booked months_closed' THEN 'ok' END, 'the year waiting for December and the corporate tax (' || :'year_waits' || ')');
