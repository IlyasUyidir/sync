// F10.4, F10.5: the command as it is typed, cut into its parts. Amounts and dates go as text: the database reads them (F10.6).
export type Action = 'supplier_payment' | 'customer_payment' | 'bank_fee' | 'sale_invoice';
export type Words = { words: { word: string; action: Action }[]; codes: string[] };
export type Parsed =
  | { kind: 'empty' }
  | { kind: 'search'; text: string }
  /** A command with a part missing or unreadable (SYNC-CMD-02). */
  | ({ kind: 'part'; amount: string | null } & Parts)
  | ({ kind: 'command'; amount: string } & Parts);
type Parts = { action: Action; party_text: string | null; date: string | null; cash: boolean; code: string | null };

/** The one key of the bar's comparisons: trimmed, spaces collapsed, composed, lowercased, its accents kept. */
export const key = (s: string) => s.normalize('NFC').replace(/\s+/g, ' ').trim().toLowerCase();

const CASH = new Set(['cash', 'espèces']);
const DATE = /^(?:today|yesterday|\d{1,2}\/\d{1,2}(?:\/\d{4})?)$/;
/** G2: 2700, 2 700, 2700,5 or 2700.50: groups of three between single spaces. */
const AMOUNT = /^(?:\d+|\d{1,3}(?: \d{3})+)(?:[.,]\d{1,2})?$/;
/** A word an amount could be made of, right or wrong: the database says why a wrong one is refused (SYNC-CMD-01). */
const DIGITS = /^-?\d[\d.,]*$/;

export function parse(typed: string, { words, codes }: Words): Parsed {
  const text = typed.normalize('NFC').replace(/[\s\u00a0\u202f]+/g, ' ').trim();
  if (text === '') return { kind: 'empty' };
  const parts = text.split(' ');
  const action = words.find((w) => key(w.word) === key(parts[0] ?? ''))?.action;
  if (!action) return { kind: 'search', text };
  const rest = parts.slice(1);
  const pays = action === 'supplier_payment' || action === 'customer_payment';
  const last = () => key(rest.at(-1) ?? '');
  let cash = false;
  if (pays && CASH.has(last())) { cash = true; rest.pop(); }
  let date: string | null = null;
  if (DATE.test(last())) { date = last(); rest.pop(); }
  let code: string | null = null;
  if (action === 'sale_invoice' && codes.includes(last())) { code = last().toUpperCase(); rest.pop(); }
  // the longest run of the last words that reads as one amount; with none, the last word when it was meant as one
  let run = 0;
  for (let n = 1; n <= rest.length && DIGITS.test(rest.at(-n) ?? ''); n += 1) if (AMOUNT.test(rest.slice(-n).join(' '))) run = n;
  if (run === 0 && DIGITS.test(rest.at(-1) ?? '')) run = 1;
  const amount = rest.slice(rest.length - run).join(' ');
  const party = rest.slice(0, rest.length - run).join(' ');
  const read = { action, party_text: party || null, date, cash, code };
  return run === 0 || (action === 'bank_fee') !== (party === '') ? { kind: 'part', ...read, amount: amount || null } : { kind: 'command', ...read, amount };
}

/** F10.3: what can be written, as the empty slip shows it: the word, then what goes after it. One picked is written as an example. */
export const FORMS: { action: Action; word: string; holes: string[]; example: string }[] = [
  { action: 'supplier_payment', word: 'paid', holes: ['supplier', 'amount', 'date'], example: 'paid atlas 2 520 28/06 cash' },
  { action: 'customer_payment', word: 'received', holes: ['customer', 'amount', 'date'], example: 'received sahara 15 120' },
  { action: 'bank_fee', word: 'fee', holes: ['amount', 'date'], example: 'fee 100 28/06' },
  { action: 'sale_invoice', word: 'invoice', holes: ['customer', 'amount', 'TVA'], example: 'invoice acme 1 000 t20' },
];
const FORMS_FR: typeof FORMS = [
  { action: 'supplier_payment', word: 'payé', holes: ['supplier', 'amount', 'date'], example: 'payé atlas 2 520 28/06 espèces' },
  { action: 'customer_payment', word: 'reçu', holes: ['customer', 'amount', 'date'], example: 'reçu sahara 15 120' },
  { action: 'bank_fee', word: 'frais', holes: ['amount', 'date'], example: 'frais 100 28/06' },
  { action: 'sale_invoice', word: 'facture', holes: ['customer', 'amount', 'TVA'], example: 'facture acme 1 000 t20' },
];
/** The words of both languages are understood in both; the examples are in the one of the screens. */
export const formsIn = (lang: 'en' | 'fr') => (lang === 'fr' ? FORMS_FR : FORMS);
