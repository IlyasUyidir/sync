/** F7.29: a short name for a block, by its rubric; the accounts under it carry the statement's own label. */
export const NAMES: Record<string, string> = {
  C_VM: 'Goods sold', C_VBS: 'Services and products sold', C_VSP: 'Change in stock', C_IPE: 'Own work capitalised', C_SE: 'Operating grants', C_APE: 'Other operating income', C_REPX: 'Operating write-backs',
  C_ARM: 'Cost of goods', C_ACMF: 'Supplies used', C_ACE: 'External charges', C_IT: 'Taxes and duties', C_CPERS: 'Staff', C_ACEX: 'Other operating costs', C_DE: 'Depreciation',
  C_PTP: 'Income from shares', C_GC: 'Exchange gains', C_IAPF: 'Interest earned', C_RF: 'Financial write-backs', C_CI: 'Interest paid', C_PC: 'Exchange losses', C_ACF: 'Other financial costs',
  C_DF: 'Financial provisions', C_PCI: 'Assets sold', C_SEQ: 'Balancing grants', C_RSI: 'Investment grants released', C_APNC: 'Other unusual income', C_RNC: 'Unusual write-backs',
  C_VNA: 'Value of assets sold', C_SA: 'Grants given', C_ACNC: 'Other unusual costs', C_DNC: 'Unusual provisions', C_IS: 'Income tax',
  A_FP: 'Start-up costs', A_CR: 'Deferred charges', A_PRO: 'Bond premiums', A_RD: 'Research', A_BREV: 'Patents and brands', A_FC: 'Goodwill', A_AII: 'Other intangibles', A_TER: 'Land',
  A_CONS: 'Buildings', A_ITMO: 'Machines and tools', A_MT: 'Vehicles', A_MOB: 'Furniture and office', A_ACORP: 'Other fixed assets', A_ICEC: 'Assets being built', A_PRETS: 'Loans given',
  A_ACF: 'Other long-term claims', A_TP: 'Shares held', A_ATI: 'Other securities', A_ECA1: 'Exchange loss on claims', A_ECA2: 'Exchange loss on debts', A_MARCH: 'Goods in stock', A_MAT: 'Supplies in stock',
  A_PEC: 'Work in progress', A_PI: 'Semi-finished products', A_PF: 'Finished products', A_FDAA: 'Advances to suppliers', A_CLIENTS: 'Customers', A_PERS: 'Staff', A_ETAT: 'TVA and taxes to recover',
  A_ASSOC: 'Partners', A_AD: 'Other debtors', A_REGA: 'Accruals', A_TVP: 'Short-term investments', A_ECAC: 'Exchange differences', A_CVE: 'Cheques to cash', A_BANQ: 'Bank', A_CAISSE: 'Cash',
  P_CAP: 'Capital', P_ACTNA: 'Capital not called', P_PRIMES: 'Share premiums', P_ECR: 'Revaluation', P_RL: 'Legal reserve', P_AR: 'Other reserves', P_RAN: 'Carried forward',
  P_RIA: 'Results to allocate', P_SUB: 'Investment grants', P_PREG: 'Regulated provisions', P_EO: 'Bonds', P_ADF: 'Long-term loans', P_PR: 'Provisions for risks', P_PC: 'Provisions for charges',
  P_ECP1: 'Exchange gain on claims', P_ECP2: 'Exchange gain on debts', P_FRS: 'Suppliers', P_CLCRED: 'Advances from customers', P_PERS: 'Staff', P_OS: 'Social bodies', P_ETAT: 'TVA and taxes owed',
  P_ASSOC: 'Partners', P_AC: 'Other creditors', P_REGP: 'Accruals', P_APRC: 'Other provisions', P_ECPC: 'Exchange differences', P_CE: 'Discounted bills', P_CT: 'Short-term loans', P_BANQ: 'Bank overdraft',
};
