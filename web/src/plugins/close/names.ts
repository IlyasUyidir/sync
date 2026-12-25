/** F8.34: a short name for what the opening entries carry over, by its block (close.block_of); the others keep the name of their account. */
export const BLOCKS: Record<string, string> = {
  1111: 'Capital', 1112: 'Share capital', 1119: 'Capital not called', 1121: 'Share premium', 1140: 'Legal reserve', 1151: 'Reserves', 1152: 'Reserves', 1155: 'Reserves', 1161: 'Carried forward', 1169: 'Losses carried forward',
  1191: 'Result to allocate', 1199: 'Loss to allocate', 1481: 'Long-term loans', 1486: 'Suppliers of assets',
  2111: 'Start-up costs', 2210: 'Research', 2220: 'Patents and brands', 2230: 'Goodwill', 2285: 'Software', 2311: 'Land', 2321: 'Buildings', 2331: 'Machines', 2332: 'Machines', 2340: 'Vehicles', 2351: 'Furniture', 2352: 'Office equipment',
  2355: 'Computers', 2356: 'Fittings', 2486: 'Deposits paid', 28: 'Depreciation', 29: 'Provisions on assets',
  3111: 'Goods in stock', 3121: 'Materials in stock', 3122: 'Supplies in stock', 3151: 'Finished products', 39: 'Provisions on stock and claims', 3411: 'Advances to suppliers', 3421: 'Customers', 3424: 'Doubtful customers', 3425: 'Bills to collect',
  3431: 'Advances to staff', 345: 'TVA to recover', 3453: 'Income tax paid ahead', 3491: 'Paid for next year',
  4411: 'Suppliers', 4415: 'Bills to pay', 4417: 'Invoices to come', 4421: 'Advances from customers', 4432: 'Wages to pay', 4441: 'CNSS to pay', 4452: 'Other taxes', 4453: 'Income tax', 4455: 'TVA owed', 4463: 'Partners', 4481: 'Equipment to pay',
  4491: 'Received for next year', 5111: 'Cheques to cash', 5113: 'Bills to cash', 5141: 'Bank', 5143: 'Treasury', 5146: 'Post office', 5161: 'Cash', 5520: 'Short-term loans', 5541: 'Bank overdraft',
};
export const blockName = (code: string, label: string, year: string, debit: boolean) => (code === 'result' ? `${debit ? 'Loss' : 'Result'} of ${year}` : BLOCKS[code] ?? label);
