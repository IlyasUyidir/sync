// The groups of the CGNC chart, above its accounts: a digit, then two, then three. The books name accounts only.
const GROUPS: Record<string, string> = {
  1: 'Permanent funds', 2: 'Fixed assets', 3: 'Current assets', 4: 'Current liabilities', 5: 'Cash and bank', 6: 'Expenses', 7: 'Income', 8: 'Results',
  11: 'Equity', 13: 'Near equity', 14: 'Long-term debt', 15: 'Provisions', 16: 'Head office', 17: 'Exchange gains',
  21: 'Start-up costs', 22: 'Intangible', 23: 'Tangible', 24: 'Loans, deposits', 25: 'Shares held', 27: 'Exchange losses', 28: 'Depreciation', 29: 'Write-downs',
  31: 'Stocks', 34: 'Receivables', 35: 'Securities', 37: 'Exchange losses', 39: 'Write-downs', 44: 'Payables', 45: 'Provisions', 47: 'Exchange gains',
  51: 'Money held', 55: 'Overdrafts', 59: 'Write-downs', 61: 'Operating', 63: 'Financial', 65: 'Non-current', 67: 'Income tax', 71: 'Operating', 73: 'Financial', 75: 'Non-current',
  111: 'Capital', 112: 'Premiums', 113: 'Revaluation', 114: 'Legal reserve', 115: 'Other reserves', 116: 'Carried forward', 118: 'Result to allocate', 119: 'Result of the year',
  131: 'Grants', 135: 'Regulated provisions', 141: 'Bonds', 148: 'Loans', 151: 'For risks', 155: 'For charges', 171: 'On what is owed to us', 172: 'On our debts',
  211: 'Preliminary costs', 212: 'Spread costs', 213: 'Bond premiums', 221: 'Research', 222: 'Patents, brands', 223: 'Goodwill', 228: 'Others', 231: 'Land', 232: 'Buildings', 233: 'Plant, tools', 234: 'Vehicles', 235: 'Furniture, computers', 238: 'Others', 239: 'Under construction',
  241: 'Loans given', 248: 'Deposits', 251: 'Shares', 258: 'Others', 271: 'On what is owed to us', 272: 'On our debts', 281: 'Start-up costs', 282: 'Intangible', 283: 'Tangible', 292: 'Intangible', 293: 'Tangible', 294: 'Loans, deposits', 295: 'Shares held',
  311: 'Goods', 312: 'Materials, supplies', 313: 'Work in progress', 314: 'Intermediate', 315: 'Finished products', 341: 'Suppliers, paid ahead', 342: 'Customers', 343: 'Staff', 345: 'The State', 346: 'Partners', 348: 'Others', 349: 'Prepaid, accrued', 350: 'Securities', 391: 'Stocks', 394: 'Receivables',
  441: 'Suppliers', 442: 'Customers, paid ahead', 443: 'Staff', 444: 'Social bodies', 445: 'The State', 446: 'Partners', 448: 'Others', 449: 'Prepaid, accrued', 450: 'Provisions',
  511: 'On their way', 514: 'Banks', 516: 'Cash', 552: 'Discount credit', 553: 'Cash credit', 554: 'Banks', 590: 'Write-downs',
  611: 'Goods resold', 612: 'Supplies used', 613: 'External charges', 614: 'Other external', 616: 'Taxes', 617: 'Staff', 618: 'Others', 619: 'Depreciation', 631: 'Interest', 633: 'Exchange losses', 638: 'Others', 639: 'Provisions', 651: 'Assets sold', 658: 'Others', 659: 'Provisions', 670: 'Income tax',
  711: 'Goods sold', 712: 'Products, services', 713: 'Change in stocks', 714: 'Own work', 716: 'Operating grants', 718: 'Others', 719: 'Taken back', 732: 'Dividends', 733: 'Exchange gains', 738: 'Interest', 739: 'Taken back', 751: 'Assets sold', 756: 'Grants', 757: 'Grants taken in', 758: 'Others', 759: 'Taken back',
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

export const groupName = (path: string): string | undefined => GROUPS[path];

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
