/** F7.29: a short name for a block, by its rubric; the accounts under it carry the statement's own label. */
import { msg } from '../../core/lang';
export const NAMES: Record<string, string> = {
  C_VM: msg('Goods sold'), C_VBS: msg('Services and products sold'), C_VSP: msg('Change in stock'), C_IPE: msg('Own work capitalised'), C_SE: msg('Operating grants'), C_APE: msg('Other operating income'), C_REPX: msg('Operating write-backs'),
  C_ARM: msg('Cost of goods'), C_ACMF: msg('Supplies used'), C_ACE: msg('External charges'), C_IT: msg('Taxes and duties'), C_CPERS: msg('Staff'), C_ACEX: msg('Other operating costs'), C_DE: msg('Depreciation'),
  C_PTP: msg('Income from shares'), C_GC: msg('Exchange gains'), C_IAPF: msg('Interest earned'), C_RF: msg('Financial write-backs'), C_CI: msg('Interest paid'), C_PC: msg('Exchange losses'), C_ACF: msg('Other financial costs'),
  C_DF: msg('Financial provisions'), C_PCI: msg('Assets sold'), C_SEQ: msg('Balancing grants'), C_RSI: msg('Investment grants released'), C_APNC: msg('Other unusual income'), C_RNC: msg('Unusual write-backs'),
  C_VNA: msg('Value of assets sold'), C_SA: msg('Grants given'), C_ACNC: msg('Other unusual costs'), C_DNC: msg('Unusual provisions'), C_IS: msg('Income tax'),
  A_FP: msg('Start-up costs'), A_CR: msg('Deferred charges'), A_PRO: msg('Bond premiums'), A_RD: msg('Research'), A_BREV: msg('Patents and brands'), A_FC: msg('Goodwill'), A_AII: msg('Other intangibles'), A_TER: msg('Land'),
  A_CONS: msg('Buildings'), A_ITMO: msg('Machines and tools'), A_MT: msg('Vehicles'), A_MOB: msg('Furniture and office'), A_ACORP: msg('Other fixed assets'), A_ICEC: msg('Assets being built'), A_PRETS: msg('Loans given'),
  A_ACF: msg('Other long-term claims'), A_TP: msg('Shares held'), A_ATI: msg('Other securities'), A_ECA1: msg('Exchange loss on claims'), A_ECA2: msg('Exchange loss on debts'), A_MARCH: msg('Goods in stock'), A_MAT: msg('Supplies in stock'),
  A_PEC: msg('Work in progress'), A_PI: msg('Semi-finished products'), A_PF: msg('Finished products'), A_FDAA: msg('Advances to suppliers'), A_CLIENTS: msg('Customers'), A_PERS: msg('Staff'), A_ETAT: msg('TVA and taxes to recover'),
  A_ASSOC: msg('Partners'), A_AD: msg('Other debtors'), A_REGA: msg('Accruals'), A_TVP: msg('Short-term investments'), A_ECAC: msg('Exchange differences'), A_CVE: msg('Cheques to cash'), A_BANQ: msg('Bank'), A_CAISSE: msg('Cash'),
  P_CAP: msg('Capital'), P_ACTNA: msg('Capital not called'), P_PRIMES: msg('Share premiums'), P_ECR: msg('Revaluation'), P_RL: msg('Legal reserve'), P_AR: msg('Other reserves'), P_RAN: msg('Carried forward'),
  P_RIA: msg('Results to allocate'), P_SUB: msg('Investment grants'), P_PREG: msg('Regulated provisions'), P_EO: msg('Bonds'), P_ADF: msg('Long-term loans'), P_PR: msg('Provisions for risks'), P_PC: msg('Provisions for charges'),
  P_ECP1: msg('Exchange gain on claims'), P_ECP2: msg('Exchange gain on debts'), P_FRS: msg('Suppliers'), P_CLCRED: msg('Advances from customers'), P_PERS: msg('Staff'), P_OS: msg('Social bodies'), P_ETAT: msg('TVA and taxes owed'),
  P_ASSOC: msg('Partners'), P_AC: msg('Other creditors'), P_REGP: msg('Accruals'), P_APRC: msg('Other provisions'), P_ECPC: msg('Exchange differences'), P_CE: msg('Discounted bills'), P_CT: msg('Short-term loans'), P_BANQ: msg('Bank overdraft'),
};
