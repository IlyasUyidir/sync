// The groups of the CGNC chart, above its accounts: a digit, then two, then three. The books name accounts only.
import { msg, tr } from '../lang';
const GROUPS: Record<string, string> = {
  1: msg('Permanent funds'), 2: msg('Fixed assets'), 3: msg('Current assets'), 4: msg('Current liabilities'), 5: msg('Cash and bank'), 6: msg('Expenses'), 7: msg('Income'), 8: msg('Results'),
  11: msg('Equity'), 13: msg('Near equity'), 14: msg('Long-term debt'), 15: msg('Provisions'), 16: msg('Head office'), 17: msg('Exchange gains'),
  21: msg('Start-up costs'), 22: msg('Intangible'), 23: msg('Tangible'), 24: msg('Loans, deposits'), 25: msg('Shares held'), 27: msg('Exchange losses'), 28: msg('Depreciation'), 29: msg('Write-downs'),
  31: msg('Stocks'), 34: msg('Receivables'), 35: msg('Securities'), 37: msg('Exchange losses'), 39: msg('Write-downs'), 44: msg('Payables'), 45: msg('Provisions'), 47: msg('Exchange gains'),
  51: msg('Money held'), 55: msg('Overdrafts'), 59: msg('Write-downs'), 61: msg('Operating'), 63: msg('Financial'), 65: msg('Non-current'), 67: msg('Income tax'), 71: msg('Operating'), 73: msg('Financial'), 75: msg('Non-current'),
  111: msg('Capital'), 112: msg('Premiums'), 113: msg('Revaluation'), 114: msg('Legal reserve'), 115: msg('Other reserves'), 116: msg('Carried forward'), 118: msg('Result to allocate'), 119: msg('Result of the year'),
  131: msg('Grants'), 135: msg('Regulated provisions'), 141: msg('Bonds'), 148: msg('Loans'), 151: msg('For risks'), 155: msg('For charges'), 171: msg('On what is owed to us'), 172: msg('On our debts'),
  211: msg('Preliminary costs'), 212: msg('Spread costs'), 213: msg('Bond premiums'), 221: msg('Research'), 222: msg('Patents, brands'), 223: msg('Goodwill'), 228: msg('Others'), 231: msg('Land'), 232: msg('Buildings'), 233: msg('Plant, tools'), 234: msg('Vehicles'), 235: msg('Furniture, computers'), 238: msg('Others'), 239: msg('Under construction'),
  241: msg('Loans given'), 248: msg('Deposits'), 251: msg('Shares'), 258: msg('Others'), 271: msg('On what is owed to us'), 272: msg('On our debts'), 281: msg('Start-up costs'), 282: msg('Intangible'), 283: msg('Tangible'), 292: msg('Intangible'), 293: msg('Tangible'), 294: msg('Loans, deposits'), 295: msg('Shares held'),
  311: msg('Goods'), 312: msg('Materials, supplies'), 313: msg('Work in progress'), 314: msg('Intermediate'), 315: msg('Finished products'), 341: msg('Suppliers, paid ahead'), 342: msg('Customers'), 343: msg('Staff'), 345: msg('The State'), 346: msg('Partners'), 348: msg('Others'), 349: msg('Prepaid, accrued'), 350: msg('Securities'), 391: msg('Stocks'), 394: msg('Receivables'),
  441: msg('Suppliers'), 442: msg('Customers, paid ahead'), 443: msg('Staff'), 444: msg('Social bodies'), 445: msg('The State'), 446: msg('Partners'), 448: msg('Others'), 449: msg('Prepaid, accrued'), 450: msg('Provisions'),
  511: msg('On their way'), 514: msg('Banks'), 516: msg('Cash'), 552: msg('Discount credit'), 553: msg('Cash credit'), 554: msg('Banks'), 590: msg('Write-downs'),
  611: msg('Goods resold'), 612: msg('Supplies used'), 613: msg('External charges'), 614: msg('Other external'), 616: msg('Taxes'), 617: msg('Staff'), 618: msg('Others'), 619: msg('Depreciation'), 631: msg('Interest'), 633: msg('Exchange losses'), 638: msg('Others'), 639: msg('Provisions'), 651: msg('Assets sold'), 658: msg('Others'), 659: msg('Provisions'), 670: msg('Income tax'),
  711: msg('Goods sold'), 712: msg('Products, services'), 713: msg('Change in stocks'), 714: msg('Own work'), 716: msg('Operating grants'), 718: msg('Others'), 719: msg('Taken back'), 732: msg('Dividends'), 733: msg('Exchange gains'), 738: msg('Interest'), 739: msg('Taken back'), 751: msg('Assets sold'), 756: msg('Grants'), 757: msg('Grants taken in'), 758: msg('Others'), 759: msg('Taken back'),
};

export type Row = { path: string; digit: string; label: string; count: number | null; active: boolean; deep: boolean };
export type Account = { number: string; label: string; parent: string | null; active: boolean; needs_party: boolean; postable: boolean };

/** The rows under a path, a digit further: the groups of the chart, then its accounts, with the sub-accounts of the one that is open. */
export function under(all: Account[], path: string, open: string): Row[] {
  if (path.length === 3) {
    const row = (a: Account): Row => ({ path: a.number, digit: a.number.slice(a.parent?.length ?? 3), label: a.label, count: null, active: a.active, deep: a.parent !== null });
    return all.filter((a) => a.number.startsWith(path) && (a.parent === null || open.startsWith(a.parent))).map(row);
  }
  const groups = new Map<string, Account[]>();
  for (const a of all) if (a.number.startsWith(path)) groups.set(a.number.slice(0, path.length + 1), [...(groups.get(a.number.slice(0, path.length + 1)) ?? []), a]);
  return [...groups].map(([p, accounts]) => ({ path: p, digit: p.slice(-1), label: groupName(p) ?? accounts[0]?.label ?? p, count: accounts.length, active: true, deep: false }));
}

export const groupName = (path: string): string | undefined => { const name = GROUPS[path]; return name === undefined ? undefined : tr(name); };

/** Picking a group goes on by itself while there is one way only. */
export function follow(all: Account[], path: string): string {
  let at = path;
  while (at.length < 4) {
    const next = under(all, at, at);
    const [only] = next;
    if (next.length !== 1 || !only) break;
    at = only.path;
  }
  return at;
}
