/** F8.34: a short name for what the opening entries carry over, by its block (close.block_of); the others keep the name of their account. */
import { msg, tr } from '../../core/lang';
export const BLOCKS: Record<string, string> = {
  1111: msg('Capital'), 1112: msg('Share capital'), 1119: msg('Capital not called'), 1121: msg('Share premium'), 1140: msg('Legal reserve'), 1151: msg('Reserves'), 1152: msg('Reserves'), 1155: msg('Reserves'), 1161: msg('Carried forward'), 1169: msg('Losses carried forward'),
  1191: msg('Result to allocate'), 1199: msg('Loss to allocate'), 1481: msg('Long-term loans'), 1486: msg('Suppliers of assets'),
  2111: msg('Start-up costs'), 2210: msg('Research'), 2220: msg('Patents and brands'), 2230: msg('Goodwill'), 2285: msg('Software'), 2311: msg('Land'), 2321: msg('Buildings'), 2331: msg('Machines'), 2332: msg('Machines'), 2340: msg('Vehicles'), 2351: msg('Furniture'), 2352: msg('Office equipment'),
  2355: msg('Computers'), 2356: msg('Fittings'), 2486: msg('Deposits paid'), 28: msg('Depreciation'), 29: msg('Provisions on assets'),
  3111: msg('Goods in stock'), 3121: msg('Materials in stock'), 3122: msg('Supplies in stock'), 3151: msg('Finished products'), 39: msg('Provisions on stock and claims'), 3411: msg('Advances to suppliers'), 3421: msg('Customers'), 3424: msg('Doubtful customers'), 3425: msg('Bills to collect'),
  3431: msg('Advances to staff'), 345: msg('TVA to recover'), 3453: msg('Income tax paid ahead'), 3491: msg('Paid for next year'),
  4411: msg('Suppliers'), 4415: msg('Bills to pay'), 4417: msg('Invoices to come'), 4421: msg('Advances from customers'), 4432: msg('Wages to pay'), 4441: msg('CNSS to pay'), 4452: msg('Other taxes'), 4453: msg('Income tax'), 4455: msg('TVA owed'), 4463: msg('Partners'), 4481: msg('Equipment to pay'),
  4491: msg('Received for next year'), 5111: msg('Cheques to cash'), 5113: msg('Bills to cash'), 5141: msg('Bank'), 5143: msg('Treasury'), 5146: msg('Post office'), 5161: msg('Cash'), 5520: msg('Short-term loans'), 5541: msg('Bank overdraft'),
};
export const blockName = (code: string, label: string, year: string, debit: boolean) => (code === 'result' ? tr`${debit ? tr('Loss') : tr('Result')} of ${year}` : tr(BLOCKS[code] ?? '') || label);
