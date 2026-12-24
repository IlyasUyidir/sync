-- The mockup's June (C14.15): what is booked by 28/06/2025, in both scenarios.
\set ok `sh :here/day.sh 2025-06-28`
SELECT pg_temp.need(:'ok', 'demo date 28/06/2025');
SELECT pg_temp.act('aya', $q$INSERT INTO core.party (kind, name, is_professional, ice, address, city) VALUES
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
