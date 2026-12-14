-- migrate:up

-- Reports: trial balance, general ledger, journal report, CPC and bilan on the CGNC normal-model layouts, mapping
-- gaps, the annual close's bilan check and the statements' export check. Rules: docs/build/features/reports.md.
-- Objects belong to sync_rep; functions run as sync_rep, check their caller with core.me() and read core through
-- stud 1 (C16.2) and stud 8 (C16.20).

CREATE SCHEMA rep AUTHORIZATION sync_rep;
GRANT USAGE ON SCHEMA rep TO accountant, finance_manager, auditor, sync_engine, sync_close;

-- ---------------------------------------------------------------- reads of core (stud 1)

-- C16.2
GRANT SELECT ON core.entry, core.entry_line, core.entry_seal, core.account, core.fiscal_year, core.draft_entry,
  core.draft_line, core.party
  TO sync_rep;
CREATE POLICY sync_rep_select ON core.entry       FOR SELECT TO sync_rep USING (true);
CREATE POLICY sync_rep_select ON core.entry_line  FOR SELECT TO sync_rep USING (true);
CREATE POLICY sync_rep_select ON core.entry_seal  FOR SELECT TO sync_rep USING (true);
CREATE POLICY sync_rep_select ON core.account     FOR SELECT TO sync_rep USING (true);
CREATE POLICY sync_rep_select ON core.fiscal_year FOR SELECT TO sync_rep USING (true);
CREATE POLICY sync_rep_select ON core.draft_entry FOR SELECT TO sync_rep USING (true);
CREATE POLICY sync_rep_select ON core.draft_line  FOR SELECT TO sync_rep USING (true);
CREATE POLICY sync_rep_select ON core.party       FOR SELECT TO sync_rep USING (true);

SET LOCAL ROLE sync_rep;

-- ---------------------------------------------------------------- layouts

-- F7.7
CREATE TABLE rep.layout (
  code        text NOT NULL CHECK (code IN ('cpc', 'bilan')),
  version     int NOT NULL CHECK (version >= 1),
  valid_from  date NOT NULL,
  PRIMARY KEY (code, version)
);

CREATE TABLE rep.layout_line (
  layout_code     text NOT NULL,
  layout_version  int NOT NULL,
  line_code       text NOT NULL,
  side            text NOT NULL CHECK (side IN ('actif', 'passif', 'charge', 'produit')),
  label           text NOT NULL,
  sort_order      int NOT NULL,
  kind            text NOT NULL CHECK (kind IN ('rubric', 'total')),
  formula         text CHECK ((kind = 'total') = (formula IS NOT NULL)),
  PRIMARY KEY (layout_code, layout_version, line_code),
  FOREIGN KEY (layout_code, layout_version) REFERENCES rep.layout
);

-- F7.8
CREATE TABLE rep.layout_map (
  layout_code     text NOT NULL,
  layout_version  int NOT NULL,
  account_prefix  text NOT NULL CHECK (account_prefix ~ '^[1-9][0-9]*$'),
  debit_line      text NOT NULL,
  credit_line     text NOT NULL,
  column_kind     text NOT NULL DEFAULT 'net' CHECK (column_kind IN ('gross', 'amort', 'net')),
  PRIMARY KEY (layout_code, layout_version, account_prefix),
  FOREIGN KEY (layout_code, layout_version, debit_line) REFERENCES rep.layout_line,
  FOREIGN KEY (layout_code, layout_version, credit_line) REFERENCES rep.layout_line
);

GRANT SELECT ON ALL TABLES IN SCHEMA rep TO accountant, finance_manager, auditor;

ALTER TABLE rep.layout      ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE rep.layout_line ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;
ALTER TABLE rep.layout_map  ENABLE ROW LEVEL SECURITY, FORCE ROW LEVEL SECURITY;

-- R.35, R.42
DO $$
DECLARE
  t text;
  r text;
BEGIN
  FOREACH t IN ARRAY ARRAY['layout', 'layout_line', 'layout_map'] LOOP
    EXECUTE format('CREATE POLICY sync_rep_select ON rep.%I FOR SELECT TO sync_rep USING (true)', t);
    EXECUTE format('CREATE POLICY sync_rep_insert ON rep.%I FOR INSERT TO sync_rep WITH CHECK (true)', t);
    FOREACH r IN ARRAY ARRAY['accountant', 'finance_manager', 'auditor'] LOOP
      EXECUTE format('CREATE POLICY %I ON rep.%I FOR SELECT TO %I USING (true)', r || '_select', t, r);
    END LOOP;
  END LOOP;
END
$$;

-- ---------------------------------------------------------------- seeds: the CGNC normal model

-- F7.7, P3.7
INSERT INTO rep.layout (code, version, valid_from) VALUES ('bilan', 1, '2000-01-01'), ('cpc', 1, '2000-01-01');

INSERT INTO rep.layout_line (layout_code, layout_version, line_code, side, label, sort_order, kind, formula)
SELECT 'bilan', 1, x.code, x.side, x.label, row_number() OVER (), CASE WHEN x.formula IS NULL THEN 'rubric' ELSE 'total' END, x.formula
  FROM (VALUES
  ('A_FP',      'actif', 'Frais préliminaires', NULL),
  ('A_CR',      'actif', 'Charges à répartir sur plusieurs exercices', NULL),
  ('A_PRO',     'actif', 'Primes de remboursement des obligations', NULL),
  ('A_NV',      'actif', 'Immobilisations en non-valeurs (A)', '+A_FP +A_CR +A_PRO'),
  ('A_RD',      'actif', 'Immobilisation en recherche et développement', NULL),
  ('A_BREV',    'actif', 'Brevets, marques, droits et valeurs similaires', NULL),
  ('A_FC',      'actif', 'Fonds commercial', NULL),
  ('A_AII',     'actif', 'Autres immobilisations incorporelles', NULL),
  ('A_INC',     'actif', 'Immobilisations incorporelles (B)', '+A_RD +A_BREV +A_FC +A_AII'),
  ('A_TER',     'actif', 'Terrains', NULL),
  ('A_CONS',    'actif', 'Constructions', NULL),
  ('A_ITMO',    'actif', 'Installations techniques, matériel et outillage', NULL),
  ('A_MT',      'actif', 'Matériel de transport', NULL),
  ('A_MOB',     'actif', 'Mobilier, matériel de bureau et aménagements divers', NULL),
  ('A_ACORP',   'actif', 'Autres immobilisations corporelles', NULL),
  ('A_ICEC',    'actif', 'Immobilisations corporelles en cours', NULL),
  ('A_CORP',    'actif', 'Immobilisations corporelles (C)', '+A_TER +A_CONS +A_ITMO +A_MT +A_MOB +A_ACORP +A_ICEC'),
  ('A_PRETS',   'actif', 'Prêts immobilisés', NULL),
  ('A_ACF',     'actif', 'Autres créances financières', NULL),
  ('A_TP',      'actif', 'Titres de participation', NULL),
  ('A_ATI',     'actif', 'Autres titres immobilisés', NULL),
  ('A_FIN',     'actif', 'Immobilisations financières (D)', '+A_PRETS +A_ACF +A_TP +A_ATI'),
  ('A_ECA',     'actif', 'Écarts de conversion – actif (E)', NULL),
  ('A_T1',      'actif', 'Total I (A+B+C+D+E)', '+A_NV +A_INC +A_CORP +A_FIN +A_ECA'),
  ('A_MARCH',   'actif', 'Marchandises', NULL),
  ('A_MAT',     'actif', 'Matières et fournitures consommables', NULL),
  ('A_PEC',     'actif', 'Produits en cours', NULL),
  ('A_PI',      'actif', 'Produits intermédiaires et produits résiduels', NULL),
  ('A_PF',      'actif', 'Produits finis', NULL),
  ('A_STOCKS',  'actif', 'Stocks (F)', '+A_MARCH +A_MAT +A_PEC +A_PI +A_PF'),
  ('A_FDAA',    'actif', 'Fournisseurs débiteurs, avances et acomptes', NULL),
  ('A_CLIENTS', 'actif', 'Clients et comptes rattachés', NULL),
  ('A_PERS',    'actif', 'Personnel', NULL),
  ('A_ETAT',    'actif', 'État', NULL),
  ('A_ASSOC',   'actif', 'Comptes d''associés', NULL),
  ('A_AD',      'actif', 'Autres débiteurs', NULL),
  ('A_REGA',    'actif', 'Comptes de régularisation – actif', NULL),
  ('A_CREANCES','actif', 'Créances de l''actif circulant (G)', '+A_FDAA +A_CLIENTS +A_PERS +A_ETAT +A_ASSOC +A_AD +A_REGA'),
  ('A_TVP',     'actif', 'Titres et valeurs de placement (H)', NULL),
  ('A_ECAC',    'actif', 'Écarts de conversion – actif (I) (éléments circulants)', NULL),
  ('A_T2',      'actif', 'Total II (F+G+H+I)', '+A_STOCKS +A_CREANCES +A_TVP +A_ECAC'),
  ('A_CVE',     'actif', 'Chèques et valeurs à encaisser', NULL),
  ('A_BANQ',    'actif', 'Banques, T.G. et C.C.P.', NULL),
  ('A_CAISSE',  'actif', 'Caisses, régies d''avances et accréditifs', NULL),
  ('A_TRESO',   'actif', 'Trésorerie – actif', '+A_CVE +A_BANQ +A_CAISSE'),
  ('A_T3',      'actif', 'Total III', '+A_TRESO'),
  ('A_TG',      'actif', 'Total général I+II+III', '+A_T1 +A_T2 +A_T3'),
  ('P_CAP',     'passif', 'Capital social ou personnel', NULL),
  ('P_ACTNA',   'passif', 'moins : Actionnaires, capital souscrit non appelé', NULL),
  ('P_PRIMES',  'passif', 'Primes d''émission, de fusion, d''apport', NULL),
  ('P_ECR',     'passif', 'Écarts de réévaluation', NULL),
  ('P_RL',      'passif', 'Réserve légale', NULL),
  ('P_AR',      'passif', 'Autres réserves', NULL),
  ('P_RAN',     'passif', 'Report à nouveau', NULL),
  ('P_RIA',     'passif', 'Résultats nets en instance d''affectation', NULL),
  ('P_RESULTAT','passif', 'Résultat net de l''exercice', NULL),
  ('P_CP',      'passif', 'Total des capitaux propres (A)', '+P_CAP +P_ACTNA +P_PRIMES +P_ECR +P_RL +P_AR +P_RAN +P_RIA +P_RESULTAT'),
  ('P_SUB',     'passif', 'Subventions d''investissement', NULL),
  ('P_PREG',    'passif', 'Provisions réglementées', NULL),
  ('P_CPA',     'passif', 'Capitaux propres assimilés (B)', '+P_SUB +P_PREG'),
  ('P_EO',      'passif', 'Emprunts obligataires', NULL),
  ('P_ADF',     'passif', 'Autres dettes de financement', NULL),
  ('P_DF',      'passif', 'Dettes de financement (C)', '+P_EO +P_ADF'),
  ('P_PR',      'passif', 'Provisions pour risques', NULL),
  ('P_PC',      'passif', 'Provisions pour charges', NULL),
  ('P_PD',      'passif', 'Provisions durables pour risques et charges (D)', '+P_PR +P_PC'),
  ('P_ECP',     'passif', 'Écarts de conversion – passif (E)', NULL),
  ('P_T1',      'passif', 'Total I (A+B+C+D+E)', '+P_CP +P_CPA +P_DF +P_PD +P_ECP'),
  ('P_FRS',     'passif', 'Fournisseurs et comptes rattachés', NULL),
  ('P_CLCRED',  'passif', 'Clients créditeurs, avances et acomptes', NULL),
  ('P_PERS',    'passif', 'Personnel', NULL),
  ('P_OS',      'passif', 'Organismes sociaux', NULL),
  ('P_ETAT',    'passif', 'État', NULL),
  ('P_ASSOC',   'passif', 'Comptes d''associés', NULL),
  ('P_AC',      'passif', 'Autres créanciers', NULL),
  ('P_REGP',    'passif', 'Comptes de régularisation – passif', NULL),
  ('P_DPC',     'passif', 'Dettes du passif circulant (F)', '+P_FRS +P_CLCRED +P_PERS +P_OS +P_ETAT +P_ASSOC +P_AC +P_REGP'),
  ('P_APRC',    'passif', 'Autres provisions pour risques et charges (G)', NULL),
  ('P_ECPC',    'passif', 'Écarts de conversion – passif (H) (éléments circulants)', NULL),
  ('P_T2',      'passif', 'Total II (F+G+H)', '+P_DPC +P_APRC +P_ECPC'),
  ('P_CE',      'passif', 'Crédits d''escompte', NULL),
  ('P_CT',      'passif', 'Crédits de trésorerie', NULL),
  ('P_BANQ',    'passif', 'Banques (soldes créditeurs)', NULL),
  ('P_TRESO',   'passif', 'Trésorerie – passif', '+P_CE +P_CT +P_BANQ'),
  ('P_T3',      'passif', 'Total III', '+P_TRESO'),
  ('P_TG',      'passif', 'Total général I+II+III', '+P_T1 +P_T2 +P_T3')
  ) x(code, side, label, formula);

INSERT INTO rep.layout_line (layout_code, layout_version, line_code, side, label, sort_order, kind, formula)
SELECT 'cpc', 1, x.code, x.side, x.label, row_number() OVER (), CASE WHEN x.formula IS NULL THEN 'rubric' ELSE 'total' END, x.formula
  FROM (VALUES
  ('C_VM',   'produit', 'Ventes de marchandises (en l''état)', NULL),
  ('C_VBS',  'produit', 'Ventes de biens et services produits', NULL),
  ('C_CA',   'produit', 'Chiffre d''affaires', '+C_VM +C_VBS'),
  ('C_VSP',  'produit', 'Variation de stocks de produits', NULL),
  ('C_IPE',  'produit', 'Immobilisations produites par l''entreprise pour elle-même', NULL),
  ('C_SE',   'produit', 'Subventions d''exploitation', NULL),
  ('C_APE',  'produit', 'Autres produits d''exploitation', NULL),
  ('C_REPX', 'produit', 'Reprises d''exploitation : transferts de charges', NULL),
  ('C_PE',   'produit', 'I – Produits d''exploitation', '+C_CA +C_VSP +C_IPE +C_SE +C_APE +C_REPX'),
  ('C_ARM',  'charge',  'Achats revendus de marchandises', NULL),
  ('C_ACMF', 'charge',  'Achats consommés de matières et fournitures', NULL),
  ('C_ACE',  'charge',  'Autres charges externes', NULL),
  ('C_IT',   'charge',  'Impôts et taxes', NULL),
  ('C_CPERS','charge',  'Charges de personnel', NULL),
  ('C_ACEX', 'charge',  'Autres charges d''exploitation', NULL),
  ('C_DE',   'charge',  'Dotations d''exploitation', NULL),
  ('C_CE',   'charge',  'II – Charges d''exploitation', '+C_ARM +C_ACMF +C_ACE +C_IT +C_CPERS +C_ACEX +C_DE'),
  ('C_RE',   'produit', 'III – Résultat d''exploitation (I − II)', '+C_PE -C_CE'),
  ('C_PTP',  'produit', 'Produits des titres de participation et autres titres immobilisés', NULL),
  ('C_GC',   'produit', 'Gains de change', NULL),
  ('C_IAPF', 'produit', 'Intérêts et autres produits financiers', NULL),
  ('C_RF',   'produit', 'Reprises financières : transferts de charges', NULL),
  ('C_PF',   'produit', 'IV – Produits financiers', '+C_PTP +C_GC +C_IAPF +C_RF'),
  ('C_CI',   'charge',  'Charges d''intérêts', NULL),
  ('C_PC',   'charge',  'Pertes de change', NULL),
  ('C_ACF',  'charge',  'Autres charges financières', NULL),
  ('C_DF',   'charge',  'Dotations financières', NULL),
  ('C_CF',   'charge',  'V – Charges financières', '+C_CI +C_PC +C_ACF +C_DF'),
  ('C_RFI',  'produit', 'VI – Résultat financier (IV − V)', '+C_PF -C_CF'),
  ('C_RC',   'produit', 'VII – Résultat courant (III + VI)', '+C_RE +C_RFI'),
  ('C_PCI',  'produit', 'Produits des cessions d''immobilisations', NULL),
  ('C_SEQ',  'produit', 'Subventions d''équilibre', NULL),
  ('C_RSI',  'produit', 'Reprises sur subventions d''investissement', NULL),
  ('C_APNC', 'produit', 'Autres produits non courants', NULL),
  ('C_RNC',  'produit', 'Reprises non courantes : transferts de charges', NULL),
  ('C_PNC',  'produit', 'VIII – Produits non courants', '+C_PCI +C_SEQ +C_RSI +C_APNC +C_RNC'),
  ('C_VNA',  'charge',  'Valeurs nettes d''amortissements des immobilisations cédées', NULL),
  ('C_SA',   'charge',  'Subventions accordées', NULL),
  ('C_ACNC', 'charge',  'Autres charges non courantes', NULL),
  ('C_DNC',  'charge',  'Dotations non courantes aux amortissements et aux provisions', NULL),
  ('C_CNC',  'charge',  'IX – Charges non courantes', '+C_VNA +C_SA +C_ACNC +C_DNC'),
  ('C_RNCO', 'produit', 'X – Résultat non courant (VIII − IX)', '+C_PNC -C_CNC'),
  ('C_RAI',  'produit', 'XI – Résultat avant impôts (VII + X)', '+C_RC +C_RNCO'),
  ('C_IS',   'charge',  'XII – Impôts sur les résultats', NULL),
  ('C_RN',   'produit', 'XIII – Résultat net (XI − XII)', '+C_RAI -C_IS')
  ) x(code, side, label, formula);

-- F7.8, F7.9, F7.10, F7.24 (no row for 119: the result line is computed)
INSERT INTO rep.layout_map (layout_code, layout_version, account_prefix, debit_line, credit_line, column_kind)
SELECT 'bilan', 1, x.p, x.d, coalesce(x.c, x.d), x.k
  FROM (VALUES
  ('211', 'A_FP', NULL, 'gross'), ('212', 'A_CR', NULL, 'gross'), ('213', 'A_PRO', NULL, 'gross'),
  ('221', 'A_RD', NULL, 'gross'), ('222', 'A_BREV', NULL, 'gross'), ('223', 'A_FC', NULL, 'gross'), ('228', 'A_AII', NULL, 'gross'),
  ('231', 'A_TER', NULL, 'gross'), ('232', 'A_CONS', NULL, 'gross'), ('233', 'A_ITMO', NULL, 'gross'), ('234', 'A_MT', NULL, 'gross'),
  ('235', 'A_MOB', NULL, 'gross'), ('238', 'A_ACORP', NULL, 'gross'), ('239', 'A_ICEC', NULL, 'gross'),
  ('241', 'A_PRETS', NULL, 'gross'), ('248', 'A_ACF', NULL, 'gross'), ('251', 'A_TP', NULL, 'gross'), ('258', 'A_ATI', NULL, 'gross'),
  ('27', 'A_ECA', NULL, 'gross'),
  ('2811', 'A_FP', NULL, 'amort'), ('2812', 'A_CR', NULL, 'amort'), ('2813', 'A_PRO', NULL, 'amort'),
  ('2821', 'A_RD', NULL, 'amort'), ('2822', 'A_BREV', NULL, 'amort'), ('2823', 'A_FC', NULL, 'amort'), ('2828', 'A_AII', NULL, 'amort'),
  ('2831', 'A_TER', NULL, 'amort'), ('2832', 'A_CONS', NULL, 'amort'), ('2833', 'A_ITMO', NULL, 'amort'), ('2834', 'A_MT', NULL, 'amort'),
  ('2835', 'A_MOB', NULL, 'amort'), ('2838', 'A_ACORP', NULL, 'amort'),
  ('292', 'A_AII', NULL, 'amort'), ('293', 'A_ACORP', NULL, 'amort'), ('294', 'A_ACF', NULL, 'amort'), ('295', 'A_ATI', NULL, 'amort'),
  ('311', 'A_MARCH', NULL, 'gross'), ('312', 'A_MAT', NULL, 'gross'), ('313', 'A_PEC', NULL, 'gross'), ('314', 'A_PI', NULL, 'gross'),
  ('315', 'A_PF', NULL, 'gross'),
  ('3911', 'A_MARCH', NULL, 'amort'), ('3912', 'A_MAT', NULL, 'amort'), ('3913', 'A_PEC', NULL, 'amort'), ('3914', 'A_PI', NULL, 'amort'),
  ('3915', 'A_PF', NULL, 'amort'),
  ('341', 'A_FDAA', 'P_AC', 'gross'), ('342', 'A_CLIENTS', 'P_CLCRED', 'gross'), ('343', 'A_PERS', 'P_PERS', 'gross'),
  ('345', 'A_ETAT', 'P_ETAT', 'gross'), ('346', 'A_ASSOC', 'P_ASSOC', 'gross'), ('348', 'A_AD', 'P_AC', 'gross'),
  ('349', 'A_REGA', 'P_REGP', 'gross'),
  ('3941', 'A_FDAA', NULL, 'amort'), ('3942', 'A_CLIENTS', NULL, 'amort'), ('3943', 'A_PERS', NULL, 'amort'),
  ('3945', 'A_ETAT', NULL, 'amort'), ('3946', 'A_ASSOC', NULL, 'amort'), ('3948', 'A_AD', NULL, 'amort'),
  ('35', 'A_TVP', NULL, 'gross'), ('395', 'A_TVP', NULL, 'amort'), ('37', 'A_ECAC', NULL, 'gross'),
  ('511', 'A_CVE', NULL, 'gross'), ('514', 'A_BANQ', 'P_BANQ', 'gross'), ('516', 'A_CAISSE', NULL, 'gross'), ('59', 'A_BANQ', NULL, 'amort'),
  ('111', 'P_CAP', NULL, 'net'), ('1119', 'P_ACTNA', NULL, 'net'), ('112', 'P_PRIMES', NULL, 'net'), ('113', 'P_ECR', NULL, 'net'),
  ('114', 'P_RL', NULL, 'net'), ('115', 'P_AR', NULL, 'net'), ('116', 'P_RAN', NULL, 'net'), ('118', 'P_RIA', NULL, 'net'),
  ('131', 'P_SUB', NULL, 'net'), ('135', 'P_PREG', NULL, 'net'), ('141', 'P_EO', NULL, 'net'), ('148', 'P_ADF', NULL, 'net'),
  ('151', 'P_PR', NULL, 'net'), ('155', 'P_PC', NULL, 'net'), ('17', 'P_ECP', NULL, 'net'),
  ('441', 'A_FDAA', 'P_FRS', 'net'), ('442', 'A_CLIENTS', 'P_CLCRED', 'net'), ('443', 'A_PERS', 'P_PERS', 'net'),
  ('444', 'A_AD', 'P_OS', 'net'), ('445', 'A_ETAT', 'P_ETAT', 'net'), ('446', 'A_ASSOC', 'P_ASSOC', 'net'),
  ('448', 'A_AD', 'P_AC', 'net'), ('449', 'A_REGA', 'P_REGP', 'net'),
  ('45', 'P_APRC', NULL, 'net'), ('47', 'P_ECPC', NULL, 'net'),
  ('552', 'P_CE', NULL, 'net'), ('553', 'P_CT', NULL, 'net'), ('554', 'A_BANQ', 'P_BANQ', 'net')
  ) x(p, d, c, k);

INSERT INTO rep.layout_map (layout_code, layout_version, account_prefix, debit_line, credit_line, column_kind)
SELECT 'cpc', 1, x.p, x.l, x.l, 'net'
  FROM (VALUES
  ('711', 'C_VM'), ('712', 'C_VBS'), ('713', 'C_VSP'), ('714', 'C_IPE'), ('716', 'C_SE'), ('718', 'C_APE'), ('719', 'C_REPX'),
  ('732', 'C_PTP'), ('733', 'C_GC'), ('738', 'C_IAPF'), ('739', 'C_RF'),
  ('751', 'C_PCI'), ('756', 'C_SEQ'), ('757', 'C_RSI'), ('758', 'C_APNC'), ('759', 'C_RNC'),
  ('611', 'C_ARM'), ('612', 'C_ACMF'), ('613', 'C_ACE'), ('614', 'C_ACE'), ('616', 'C_IT'), ('617', 'C_CPERS'),
  ('618', 'C_ACEX'), ('619', 'C_DE'),
  ('631', 'C_CI'), ('633', 'C_PC'), ('638', 'C_ACF'), ('639', 'C_DF'),
  ('651', 'C_VNA'), ('656', 'C_SA'), ('658', 'C_ACNC'), ('659', 'C_DNC'), ('67', 'C_IS')
  ) x(p, l);

-- F7.7 (seeded above; from here not even the owner role writes them)
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON rep.layout, rep.layout_line, rep.layout_map FROM sync_rep;

-- ---------------------------------------------------------------- helpers

-- G6.3
CREATE FUNCTION rep.raise(code text, message text) RETURNS void
  LANGUAGE plpgsql
  SET search_path = rep, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION USING
    ERRCODE = CASE WHEN code IN ('SYNC-REP-02', 'SYNC-REP-03', 'SYNC-REP-04') THEN 'PT409'
                   WHEN code = 'SYNC-PERM-01' THEN 'PT403' ELSE 'PT422' END,
    MESSAGE = message, HINT = code;
END
$$;

-- F7.16 (books readers)
CREATE FUNCTION rep.check_reader() RETURNS void
  LANGUAGE plpgsql STABLE
  SET search_path = rep, pg_temp
AS $$
BEGIN
  IF (SELECT m.role FROM core.me() m) NOT IN ('accountant', 'finance_manager', 'auditor') THEN
    PERFORM rep.raise('SYNC-PERM-01', 'Not allowed for your role');
  END IF;
END
$$;

-- F7.2 (the year and the bounds of a period; a year_id alone means the whole year)
CREATE FUNCTION rep.period(year_id int, date_from date, date_to date, OUT y core.fiscal_year, OUT d_from date, OUT d_to date)
  LANGUAGE plpgsql STABLE
  SET search_path = rep, pg_temp
AS $$
BEGIN
  IF period.year_id IS NOT NULL THEN
    SELECT x.* INTO y FROM core.fiscal_year x WHERE x.id = period.year_id;
    IF y.id IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'no_data_found', MESSAGE = 'No such fiscal year';
    END IF;
  ELSE
    SELECT x.* INTO y FROM core.fiscal_year x WHERE period.date_from BETWEEN x.starts_on AND x.ends_on;
  END IF;
  d_from := coalesce(period.date_from, y.starts_on);
  d_to := coalesce(period.date_to, y.ends_on);
  IF y.id IS NULL OR d_from IS NULL OR d_to IS NULL OR d_from > d_to OR d_from < y.starts_on OR d_to > y.ends_on THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
END
$$;

-- C13.8 GUARD, F7.1: the official lines of a year up to a date, at a seal (by seal id, never by entry id).
CREATE FUNCTION rep.posted(year_id int, upto date, upto_seal bigint)
  RETURNS TABLE (entry_id bigint, entry_date date, journal_code text, number int, ref text, entry_label text,
                 line_no int, account_no text, party_id uuid, debit numeric, credit numeric)
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
AS $$
  SELECT e.id, e.entry_date, e.journal_code, e.number, e.ref, e.label, l.line_no, l.account_no, l.party_id, l.debit, l.credit
    FROM core.entry e
    JOIN core.entry_seal s ON s.entry_id = e.id
    JOIN core.entry_line l ON l.entry_id = e.id
   WHERE e.fiscal_year_id = posted.year_id AND e.entry_date <= posted.upto
     AND (posted.upto_seal IS NULL OR s.id <= posted.upto_seal);
$$;

-- F7.8, F7.9: the balance groups of a year at a date and seal: an exact account, split by party on collective accounts.
CREATE FUNCTION rep.groups(year_id int, as_of date, upto_seal bigint)
  RETURNS TABLE (account_no text, class smallint, party_id uuid, balance numeric)
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
AS $$
  SELECT l.account_no, a.class, CASE WHEN a.needs_party THEN l.party_id END, sum(l.debit - l.credit)
    FROM rep.posted(groups.year_id, groups.as_of, groups.upto_seal) l
    JOIN core.account a ON a.number = l.account_no
   GROUP BY l.account_no, a.class, CASE WHEN a.needs_party THEN l.party_id END
  HAVING sum(l.debit - l.credit) <> 0;
$$;

-- F7.7 (the version of a layout valid on a date: greatest valid_from, then version)
CREATE FUNCTION rep.layout_version(code text, on_date date) RETURNS int
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
  RETURN (SELECT l.version FROM rep.layout l WHERE l.code = layout_version.code AND l.valid_from <= layout_version.on_date
           ORDER BY l.valid_from DESC, l.version DESC LIMIT 1);

-- F7.8 (the map row of an account, by longest prefix)
CREATE FUNCTION rep.map_of(code text, version int, account_no text) RETURNS rep.layout_map
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
  RETURN (SELECT m FROM rep.layout_map m
           WHERE m.layout_code = map_of.code AND m.layout_version = map_of.version
             AND left(map_of.account_no, length(m.account_prefix)) = m.account_prefix
           ORDER BY length(m.account_prefix) DESC LIMIT 1);

-- F7.13, F7.24: the groups with no rubric: classes 6 and 7 against the CPC, every other class against the bilan.
CREATE FUNCTION rep.gaps(year_id int, as_of date, upto_seal bigint)
  RETURNS TABLE (account_no text, party_id uuid, balance numeric)
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
AS $$
  SELECT g.account_no, g.party_id, round(g.balance, 2)
    FROM rep.groups(gaps.year_id, gaps.as_of, gaps.upto_seal) g
   WHERE (rep.map_of(CASE WHEN g.class IN (6, 7) THEN 'cpc' ELSE 'bilan' END,
                     rep.layout_version(CASE WHEN g.class IN (6, 7) THEN 'cpc' ELSE 'bilan' END, gaps.as_of), g.account_no)).account_prefix IS NULL
   ORDER BY g.account_no, g.party_id;
$$;

-- F7.8–F7.11: a statement's lines at a date and seal. Rubrics from the balance groups by their sign; the bilan's
-- result line computed from classes 6 and 7 (F7.11); totals by their formula, in line order.
CREATE FUNCTION rep.statement(code text, year_id int, as_of date, upto_seal bigint)
  RETURNS TABLE (line_code text, side text, label text, sort_order int, kind text, gross numeric, amort numeric, net numeric)
  LANGUAGE plpgsql STABLE
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_ver int := rep.layout_version(statement.code, statement.as_of);
  v     jsonb := '{}';
  v_l   record;
  v_t   text;
  v_g   numeric;
  v_a   numeric;
  v_n   numeric;
  v_s   int;
BEGIN
  IF statement.year_id IS NULL THEN
    RETURN;
  END IF;
  IF v_ver IS NULL THEN
    PERFORM rep.raise('SYNC-REP-03', 'Choose a period with a statement layout');
  END IF;
  -- rubrics: debit balance → debit_line, credit balance → credit_line; asset and charge lines take debit − credit,
  -- liability and product lines credit − debit; an amort column takes credit − debit as a deduction (F7.10)
  FOR v_l IN
    SELECT ll.line_code, ll.side,
           sum(CASE WHEN m.column_kind <> 'amort' THEN CASE WHEN ll.side IN ('actif', 'charge') THEN g.balance ELSE -g.balance END ELSE 0 END) AS gr,
           sum(CASE WHEN m.column_kind = 'amort' THEN -g.balance ELSE 0 END) AS am
      FROM rep.groups(statement.year_id, statement.as_of, statement.upto_seal) g
      CROSS JOIN LATERAL rep.map_of(statement.code, v_ver, g.account_no) m
      JOIN rep.layout_line ll ON ll.layout_code = statement.code AND ll.layout_version = v_ver
                             AND ll.line_code = CASE WHEN g.balance > 0 THEN m.debit_line ELSE m.credit_line END
     WHERE m.account_prefix IS NOT NULL AND (g.class IN (6, 7)) = (statement.code = 'cpc')
     GROUP BY ll.line_code, ll.side LOOP
    v := v || jsonb_build_object(v_l.line_code, jsonb_build_array(v_l.gr, v_l.am));
  END LOOP;
  -- F7.11
  IF statement.code = 'bilan' THEN
    SELECT coalesce(-sum(g.balance), 0) INTO v_g FROM rep.groups(statement.year_id, statement.as_of, statement.upto_seal) g
     WHERE g.class IN (6, 7);
    v := v || jsonb_build_object('P_RESULTAT', jsonb_build_array(v_g, 0));
  END IF;
  FOR v_l IN SELECT ll.* FROM rep.layout_line ll WHERE ll.layout_code = statement.code AND ll.layout_version = v_ver
              ORDER BY ll.sort_order LOOP
    IF v_l.kind = 'total' THEN
      v_g := 0; v_a := 0;
      FOREACH v_t IN ARRAY regexp_split_to_array(btrim(v_l.formula), '\s+') LOOP
        v_s := CASE left(v_t, 1) WHEN '-' THEN -1 ELSE 1 END;
        v_g := v_g + v_s * coalesce((v -> substr(v_t, 2) ->> 0)::numeric, 0);
        v_a := v_a + v_s * coalesce((v -> substr(v_t, 2) ->> 1)::numeric, 0);
      END LOOP;
      v := v || jsonb_build_object(v_l.line_code, jsonb_build_array(v_g, v_a));
    ELSE
      v_g := coalesce((v -> v_l.line_code ->> 0)::numeric, 0);
      v_a := coalesce((v -> v_l.line_code ->> 1)::numeric, 0);
    END IF;
    v_n := v_g - v_a;
    line_code := v_l.line_code; side := v_l.side; label := v_l.label; sort_order := v_l.sort_order; kind := v_l.kind;
    gross := CASE WHEN v_l.side = 'actif' THEN round(v_g, 2) END;
    amort := CASE WHEN v_l.side = 'actif' THEN round(v_a, 2) END;
    net := round(v_n, 2);
    RETURN NEXT;
  END LOOP;
END
$$;

-- F7.12 (the closed year that ends the day before a year starts)
CREATE FUNCTION rep.previous(year_id int) RETURNS core.fiscal_year
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
  RETURN (SELECT p FROM core.fiscal_year p JOIN core.fiscal_year y ON p.ends_on = y.starts_on - 1
           WHERE y.id = previous.year_id AND p.status = 'closed');

-- F7.13 (a valid bilan: totals agree and nothing unmapped)
CREATE FUNCTION rep.valid(year_id int, as_of date, upto_seal bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
  RETURN NOT EXISTS (SELECT 1 FROM rep.gaps(valid.year_id, valid.as_of, valid.upto_seal))
     AND (SELECT sum(CASE s.line_code WHEN 'A_TG' THEN s.net ELSE -s.net END)
            FROM rep.statement('bilan', valid.year_id, valid.as_of, valid.upto_seal) s
           WHERE s.line_code IN ('A_TG', 'P_TG')) = 0;

-- F7.25
CREATE FUNCTION rep.pending(year_id int, upto_seal bigint) RETURNS boolean
  LANGUAGE sql STABLE
  SET search_path = rep, pg_temp
  RETURN NOT EXISTS (SELECT 1 FROM core.entry e JOIN core.entry_seal s ON s.entry_id = e.id
                      WHERE e.fiscal_year_id = pending.year_id AND e.journal_code = 'AN'
                        AND (pending.upto_seal IS NULL OR s.id <= pending.upto_seal))
     AND (EXISTS (SELECT 1 FROM core.draft_entry d JOIN core.fiscal_year y ON y.id = pending.year_id
                   WHERE d.journal_code = 'AN' AND d.status IN ('draft', 'submitted', 'rejected') AND d.entry_date = y.starts_on)
          OR EXISTS (SELECT 1 FROM core.entry e WHERE e.fiscal_year_id = pending.year_id AND e.journal_code = 'AN'));

-- ---------------------------------------------------------------- reports (books readers)

-- F7.16, F7.3, F7.15, F7.26
CREATE FUNCTION rep.trial_balance(year_id int, date_from date, date_to date, level text DEFAULT 'full',
                                  with_drafts boolean DEFAULT false, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (account_no text, label text, opening numeric, debit numeric, credit numeric, closing numeric)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p record;
  v_n int;
BEGIN
  PERFORM rep.check_reader();
  v_p := rep.period(trial_balance.year_id, trial_balance.date_from, trial_balance.date_to);
  v_n := CASE trial_balance.level WHEN 'class' THEN 1 WHEN '2' THEN 2 WHEN '3' THEN 3 WHEN '4' THEN 4 WHEN 'full' THEN NULL ELSE 0 END;
  IF v_n = 0 OR trial_balance.with_drafts IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'invalid_parameter_value', MESSAGE = 'level: class, 2, 3, 4 or full';
  END IF;
  -- F7.15
  IF trial_balance.with_drafts AND trial_balance.upto_seal IS NOT NULL THEN
    PERFORM rep.raise('SYNC-REP-05', 'Remove the seal cutoff to preview live drafts');
  END IF;
  RETURN QUERY
  WITH lines AS (
    SELECT p.account_no, p.entry_date AS d, p.debit, p.credit
      FROM rep.posted((v_p.y).id, v_p.d_to, trial_balance.upto_seal) p
    UNION ALL
    -- F7.1
    SELECT l.account_no, x.entry_date, l.debit, l.credit
      FROM core.draft_entry x JOIN core.draft_line l ON l.draft_id = x.id
     WHERE trial_balance.with_drafts AND x.status IN ('draft', 'submitted', 'rejected')
       AND x.entry_date BETWEEN (v_p.y).starts_on AND v_p.d_to),
  per_key AS (
    SELECT CASE WHEN v_n IS NULL THEN l.account_no ELSE left(l.account_no, v_n) END AS k,
           sum(CASE WHEN l.d < v_p.d_from THEN l.debit - l.credit ELSE 0 END) AS o,
           sum(CASE WHEN l.d >= v_p.d_from THEN l.debit ELSE 0 END) AS dr,
           sum(CASE WHEN l.d >= v_p.d_from THEN l.credit ELSE 0 END) AS cr
      FROM lines l GROUP BY 1)
  SELECT r.* FROM (
    SELECT k.k, a.label, round(k.o, 2), round(k.dr, 2), round(k.cr, 2), round(k.o + k.dr - k.cr, 2)
      FROM per_key k LEFT JOIN core.account a ON a.number = k.k
    UNION ALL
    SELECT NULL, 'Total', round(coalesce(sum(k.o), 0), 2), round(coalesce(sum(k.dr), 0), 2), round(coalesce(sum(k.cr), 0), 2),
           round(coalesce(sum(k.o + k.dr - k.cr), 0), 2)
      FROM per_key k) r
  ORDER BY r.k NULLS LAST;
END
$$;

-- F7.17, F7.4
CREATE FUNCTION rep.general_ledger(account_from text, account_to text, date_from date, date_to date,
                                   upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (account_no text, entry_id bigint, ref text, entry_date date, journal_code text, label text,
                 party_name text, line_no int, debit numeric, credit numeric, balance numeric)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p record;
BEGIN
  PERFORM rep.check_reader();
  IF general_ledger.date_from IS NULL OR general_ledger.date_to IS NULL THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
  v_p := rep.period(NULL, general_ledger.date_from, general_ledger.date_to);
  RETURN QUERY
  WITH lines AS (
    SELECT p.* FROM rep.posted((v_p.y).id, v_p.d_to, general_ledger.upto_seal) p
     WHERE p.account_no >= general_ledger.account_from
       AND (p.account_no <= general_ledger.account_to
            OR left(p.account_no, length(general_ledger.account_to)) = general_ledger.account_to)),
  opening AS (
    SELECT l.account_no, sum(CASE WHEN l.entry_date < v_p.d_from THEN l.debit - l.credit ELSE 0 END) AS o
      FROM lines l GROUP BY l.account_no
    HAVING sum(CASE WHEN l.entry_date < v_p.d_from THEN l.debit - l.credit ELSE 0 END) <> 0
        OR bool_or(l.entry_date >= v_p.d_from))
  SELECT o.account_no, NULL::bigint, NULL::text, v_p.d_from, NULL::text, 'Opening balance'::text, NULL::text, 0,
         NULL::numeric, NULL::numeric, round(o.o, 2)
    FROM opening o
  UNION ALL
  SELECT l.account_no, l.entry_id, l.ref, l.entry_date, l.journal_code, l.entry_label, pa.name, l.line_no, l.debit, l.credit,
         round(o.o + sum(l.debit - l.credit) OVER (PARTITION BY l.account_no ORDER BY l.entry_date, l.entry_id, l.line_no), 2)
    FROM lines l JOIN opening o ON o.account_no = l.account_no LEFT JOIN core.party pa ON pa.id = l.party_id
   WHERE l.entry_date >= v_p.d_from
  ORDER BY 1, 4, 2 NULLS FIRST, 8;
END
$$;

-- F7.18, F7.5
CREATE FUNCTION rep.journal_report(journal text, date_from date, date_to date, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (entry_id bigint, number int, ref text, entry_date date, label text, debit numeric, credit numeric)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p record;
BEGIN
  PERFORM rep.check_reader();
  IF journal_report.date_from IS NULL OR journal_report.date_to IS NULL THEN
    PERFORM rep.raise('SYNC-REP-01', 'One fiscal year at a time');
  END IF;
  v_p := rep.period(NULL, journal_report.date_from, journal_report.date_to);
  RETURN QUERY
  WITH e AS (
    SELECT p.entry_id, p.number, p.ref, p.entry_date, p.entry_label, sum(p.debit) AS dr, sum(p.credit) AS cr
      FROM rep.posted((v_p.y).id, v_p.d_to, journal_report.upto_seal) p
     WHERE p.journal_code = journal_report.journal AND p.entry_date >= v_p.d_from
     GROUP BY p.entry_id, p.number, p.ref, p.entry_date, p.entry_label)
  SELECT r.* FROM (
    SELECT e.entry_id, e.number, e.ref, e.entry_date, e.entry_label, round(e.dr, 2), round(e.cr, 2) FROM e
    UNION ALL
    SELECT NULL, NULL, NULL, NULL, 'Total', round(coalesce(sum(e.dr), 0), 2), round(coalesce(sum(e.cr), 0), 2) FROM e) r
  ORDER BY r.number NULLS LAST;
END
$$;

-- F7.19, F7.12
CREATE FUNCTION rep.cpc(year_id int, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (line_code text, label text, side text, kind text, amount numeric, amount_n1 numeric)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p  record;
  v_y1 core.fiscal_year;
BEGIN
  PERFORM rep.check_reader();
  v_p := rep.period(cpc.year_id, NULL, NULL);
  v_y1 := rep.previous((v_p.y).id);
  RETURN QUERY
  SELECT coalesce(n.line_code, o.line_code), coalesce(n.label, o.label), coalesce(n.side, o.side), coalesce(n.kind, o.kind),
         n.net, o.net
    FROM rep.statement('cpc', (v_p.y).id, (v_p.y).ends_on, cpc.upto_seal) n
    FULL JOIN (SELECT * FROM rep.statement('cpc', v_y1.id, v_y1.ends_on, cpc.upto_seal) WHERE v_y1.id IS NOT NULL) o
      ON o.line_code = n.line_code
   ORDER BY n.sort_order NULLS LAST, o.sort_order;
END
$$;

-- F7.20, F7.11, F7.12, F7.13, F7.14
CREATE FUNCTION rep.bilan(year_id int, as_of date DEFAULT NULL, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (line_code text, label text, side text, kind text, gross numeric, amort numeric, net numeric, net_n1 numeric,
                 valid boolean, pending boolean)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p  record;
  v_y1 core.fiscal_year;
  v_ok boolean;
  v_pe boolean;
BEGIN
  PERFORM rep.check_reader();
  v_p := rep.period(bilan.year_id, NULL, bilan.as_of);
  v_y1 := rep.previous((v_p.y).id);
  v_ok := rep.valid((v_p.y).id, v_p.d_to, bilan.upto_seal);
  v_pe := rep.pending((v_p.y).id, bilan.upto_seal);
  RETURN QUERY
  SELECT coalesce(n.line_code, o.line_code), coalesce(n.label, o.label), coalesce(n.side, o.side), coalesce(n.kind, o.kind),
         n.gross, n.amort, n.net, o.net, v_ok, v_pe
    FROM rep.statement('bilan', (v_p.y).id, v_p.d_to, bilan.upto_seal) n
    FULL JOIN (SELECT * FROM rep.statement('bilan', v_y1.id, v_y1.ends_on, bilan.upto_seal) WHERE v_y1.id IS NOT NULL) o
      ON o.line_code = n.line_code
   ORDER BY n.sort_order NULLS LAST, o.sort_order;
END
$$;

-- F7.21, F7.13
CREATE FUNCTION rep.mapping_gaps(year_id int, as_of date DEFAULT NULL, upto_seal bigint DEFAULT NULL)
  RETURNS TABLE (account_no text, party_id uuid, party_name text, balance numeric)
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_p record;
BEGIN
  PERFORM rep.check_reader();
  v_p := rep.period(mapping_gaps.year_id, NULL, mapping_gaps.as_of);
  RETURN QUERY SELECT g.account_no, g.party_id, pa.name, g.balance
                 FROM rep.gaps((v_p.y).id, v_p.d_to, mapping_gaps.upto_seal) g LEFT JOIN core.party pa ON pa.id = g.party_id
                ORDER BY g.account_no, pa.name NULLS FIRST;
END
$$;

-- F7.22 (live, official, at the year's last day, whatever the year's status; also for sync_close in F8.7)
CREATE FUNCTION rep.bilan_balanced(year_id int) RETURNS boolean
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
DECLARE
  v_p record;
BEGIN
  PERFORM rep.check_reader();
  v_p := rep.period(bilan_balanced.year_id, NULL, NULL);
  RETURN rep.valid((v_p.y).id, (v_p.y).ends_on, NULL);
END
$$;

-- ---------------------------------------------------------------- export check (stud 8)

-- F7.23, F7.6, C16.20 (run by core.export_log as sync_engine, at the stamp's seal, after core checked the period)
CREATE FUNCTION rep.export_check(kind text, params jsonb, upto_seal bigint) RETURNS void
  LANGUAGE plpgsql SECURITY DEFINER
  SET search_path = rep, pg_temp
AS $$
DECLARE
  v_y    core.fiscal_year;
  v_end  date;
  v_gaps text;
BEGIN
  PERFORM core.me();
  IF export_check.kind NOT IN ('cpc', 'bilan', 'inventory_book') THEN
    RETURN;
  END IF;
  v_end := coalesce((export_check.params ->> 'date_to')::date, (export_check.params ->> 'as_of')::date);
  IF export_check.params ->> 'year_id' IS NOT NULL THEN
    SELECT y.* INTO v_y FROM core.fiscal_year y WHERE y.id = (export_check.params ->> 'year_id')::int;
  ELSE
    SELECT y.* INTO v_y FROM core.fiscal_year y WHERE v_end BETWEEN y.starts_on AND y.ends_on;
  END IF;
  v_end := CASE WHEN export_check.kind = 'bilan' THEN coalesce(v_end, v_y.ends_on) ELSE v_y.ends_on END;
  IF (export_check.kind IN ('cpc', 'inventory_book') AND rep.layout_version('cpc', v_end) IS NULL)
     OR (export_check.kind IN ('bilan', 'inventory_book') AND rep.layout_version('bilan', v_end) IS NULL) THEN
    PERFORM rep.raise('SYNC-REP-03', 'Choose a period with a statement layout');
  END IF;
  -- F7.6 (status and the year's last seal read in one statement, after the stamp's seal was taken)
  IF export_check.kind = 'inventory_book' AND NOT (
       SELECT y.status = 'closed' AND coalesce(max(s.id), 0) <= export_check.upto_seal
         FROM core.fiscal_year y LEFT JOIN core.entry e ON e.fiscal_year_id = y.id LEFT JOIN core.entry_seal s ON s.entry_id = e.id
        WHERE y.id = v_y.id GROUP BY y.status) THEN
    PERFORM rep.raise('SYNC-REP-04', 'Close the year before exporting the inventory book');
  END IF;
  IF export_check.kind IN ('bilan', 'inventory_book') AND NOT rep.valid(v_y.id, v_end, export_check.upto_seal) THEN
    SELECT string_agg(g.account_no || coalesce(' ' || pa.name, '') || ' ' || core.fmt_amount(g.balance), ', ') INTO v_gaps
      FROM rep.gaps(v_y.id, v_end, export_check.upto_seal) g LEFT JOIN core.party pa ON pa.id = g.party_id;
    PERFORM rep.raise('SYNC-REP-02', 'Bilan doesn''t balance; see the mapping gaps' || coalesce(': ' || v_gaps, ''));
  END IF;
END
$$;

RESET ROLE;

-- P3.10
SELECT core.audit('rule', 'seed', 'migration', 'rep',
                  NULL, jsonb_build_object('layouts', 2, 'lines', (SELECT count(*) FROM rep.layout_line),
                                           'maps', (SELECT count(*) FROM rep.layout_map)),
                  NULL, (SELECT u.id FROM core.app_user u WHERE u.role = 'system'), 'system@sync.local');

-- C16.20
INSERT INTO core.export_check (code, plugin, fn) VALUES ('rep_statements', 'rep', 'rep.export_check(text, jsonb, bigint)');

-- ---------------------------------------------------------------- grants

-- R.29
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA rep FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
  rep.trial_balance(int, date, date, text, boolean, bigint), rep.general_ledger(text, text, date, date, bigint),
  rep.journal_report(text, date, date, bigint), rep.cpc(int, bigint), rep.bilan(int, date, bigint),
  rep.mapping_gaps(int, date, bigint), rep.bilan_balanced(int)
  TO accountant, finance_manager, auditor;
-- C16.12, F7.22
GRANT EXECUTE ON FUNCTION rep.bilan_balanced(int) TO sync_close;
-- C16.20
GRANT EXECUTE ON FUNCTION rep.export_check(text, jsonb, bigint) TO sync_engine;

-- migrate:down
