// F4.77, F4.80: what is typed of each invoice, as its accountant types it and as the database takes it.
import { formatAmount, formatDate, isZero, type Amount, type IsoDate, plural } from '../../core/format';
import { accountText, NONE, type Chosen } from '../../core/journal/draft';
import { amountArg, dateArg } from '../../core/journal/JournalList';
import type { NewParty } from '../../core/journal/NewParty';
import { keep } from '../../core/kept';
import { tr } from '../../core/lang';

export type Company = {
  name: string; address: string | null; city: string | null; ice: string | null; if_number: string | null; rc_number: string | null; tp_number: string | null; capital: Amount | null;
};
export type Customer = { id: string; name: string; ice: string | null; address: string | null; city: string | null; late: Amount; late_days: number | null; not_due: Amount };
/** F4.77: inv.invoice_form(). */
export type InvoiceForm = {
  today: IsoDate; company: Company; customers: Customer[]; accounts: { number: string; label: string }[]; account_no: string | null; tax_codes: { code: string; label: string }[];
};
export type BookLine = { account_no: string; account: string; tax_code: string | null; debit: Amount; credit: Amount };
/** A TVA not deducted has its own row beside the one that is, under the same code. */
export type Tax = { code: string; label: string; amount: Amount };
/** F4.78: inv.invoice_check(). */
export type Told = {
  date: IsoDate; due: IsoDate; days: number; terms: number; posting_date: IsoDate; items: Amount[]; ht: Amount; taxes: Tax[]; ttc: Amount; lines: BookLine[];
  problems: { severity: 'block' | 'warn'; code: string | null; message: string }[];
};
export type Settled = { entry_id: number | string; ref: string; entry_date: IsoDate; date: IsoDate; amount: Amount; letter: string | null };
/** F4.86: a payment's draft or a credit note on its way to an invoice. */
export type Coming = {
  kind: 'payment' | 'credit'; draft_id: string; credit_id: string | null; piece_ref: string | null; date: IsoDate; amount: Amount; status: string; mine: boolean;
};
/** F4.79: inv.invoice_open(). */
export type Opened = {
  as_of: IsoDate; id: string; kind: 'sale' | 'purchase'; number: string | null; piece_ref: string | null; date: IsoDate; due: IsoDate; posting_date: IsoDate; days: number; terms: number;
  notes: string | null; party: { id: string; name: string; ice: string | null; address: string | null; city: string | null }; company: Company;
  items: { description: string; quantity: string; unit_price: Amount; discount_pct: string; tva_code: string; account_no: string; account: string; ht: Amount }[];
  ht: Amount; taxes: Tax[]; ttc: Amount; lines: BookLine[]; document_id: string | null;
  draft: { id: string; version: number; status: string; mine: boolean; maker: string; reason: string | null; by: string | null };
  entry: { id: number | string; ref: string; date: IsoDate } | null; reversed: boolean; leaving: boolean; settled_by: Settled[]; total: Amount | null; settled: Amount; open: Amount | null; late: number | null; reminded: boolean;
  waiting: Coming[]; creditable: boolean;
};

/** One line of the invoice; `account`: its own, once each line has one. */
export type TypedRow = { key: number; what: string; quantity: string; price: string; discount: string; tax: Chosen; account: Chosen };
/** `due`: null while it is the customer's own terms (F4.3); `version`: of the draft it changes, null for a new invoice; `notes`: null while there is no note;
 * `split`: each line has its own account; `adding`: the customer being made for it (F2.8). */
export type Typed = {
  version: number | null; customer: Chosen; date: string; due: string | null; notes: string | null; account: Chosen; split: boolean; rows: TypedRow[]; adding: NewParty | null;
};

/** The key of the invoice that is not in the books yet. */
export const NEW = 'new';
const desk = keep<Typed>();
export const changeInvoice = desk.change;
export const dropInvoice = desk.drop;
export const useInvoices = desk.use;

let keys = 0;
const nextKey = () => { keys += 1; return keys; };
const tax = (code: string): Chosen => ({ id: code, text: code });

export function blankRow(form: InvoiceForm): TypedRow {
  // the rate most invoices carry, shown in its field; another is picked there
  return { key: nextKey(), what: '', quantity: '', price: '', discount: '', tax: form.tax_codes.some((c) => c.code === 'T20') ? tax('T20') : NONE, account: NONE };
}
export const isBlankRow = (r: TypedRow) => [r.what, r.quantity, r.price, r.discount].every((x) => x.trim() === '');

/** The invoice always ends with an empty line to write on. */
export function withBlank(rows: TypedRow[], form: InvoiceForm): TypedRow[] {
  const last = rows.at(-1);
  return last && isBlankRow(last) ? rows : [...rows, blankRow(form)];
}

const accountOf = (form: InvoiceForm, no: string | null, label = ''): Chosen => {
  const a = form.accounts.find((x) => x.number === no);
  return no === null ? NONE : { id: no, text: accountText(no, a?.label ?? label) };
};

export function newInvoice(form: InvoiceForm): Typed {
  return { version: null, customer: NONE, date: formatDate(form.today), due: null, notes: null, account: accountOf(form, form.account_no), split: false, rows: withBlank([], form), adding: null };
}

/** F4.60: a draft as its maker takes it up again. */
export function openedInvoice(o: Opened, form: InvoiceForm): Typed {
  const [first] = o.items;
  const split = o.items.some((i) => i.account_no !== first?.account_no);
  return {
    version: o.draft.version, customer: { id: o.party.id, text: o.party.name }, date: formatDate(o.date), due: o.days === o.terms ? null : formatDate(o.due), notes: o.notes,
    account: first ? accountOf(form, first.account_no, first.account) : NONE, split, adding: null,
    rows: withBlank(o.items.map((i) => ({
      key: nextKey(), what: i.description, quantity: i.quantity.replace('.', ','), price: formatAmount(i.unit_price), discount: i.discount_pct === '0' ? '' : i.discount_pct.replace('.', ','),
      tax: tax(i.tva_code), account: accountOf(form, i.account_no, i.account),
    })), form),
  };
}

/** A quantity or a percentage as typed, as the database reads it: up to `places` decimals; null when empty, undefined if it is not one. */
export function numberArg(typed: string, places: number): string | null | undefined {
  const t = typed.replace(/[\s\u00a0\u202f%]/g, '').replace(',', '.');
  if (t === '') return null;
  return /^\d+(\.\d+)?$/.test(t) && (t.split('.')[1]?.length ?? 0) <= places ? t : undefined;
}

/** A line as F4.6 takes it; null while a field it needs is empty or cannot be read. */
function itemOf(r: TypedRow, t: Typed): Record<string, unknown> | null {
  const quantity = numberArg(r.quantity, 3);
  const price = amountArg(r.price);
  const discount = numberArg(r.discount, 2);
  const account = (t.split ? r.account : t.account).id;
  if (r.what.trim() === '' || quantity === undefined || typeof price !== 'string' || discount === undefined || r.tax.id === null || account === null) return null;
  return { description: r.what.trim(), quantity: quantity ?? '1', unit_price: price, discount_pct: discount ?? '0', tva_code: r.tax.id, account_no: account };
}

/** F4.78: what is typed as inv.invoice_check takes it: the lines that can be read, `keys` which they are; `whole`: nothing typed is left out of
 * it, so inv.invoice_create or inv.invoice_update takes it too. Null while there is no customer, no date or no line. */
export function invoiceOf(t: Typed): { invoice: Record<string, unknown>; keys: number[]; whole: boolean } | null {
  const date = dateArg(t.date);
  const due = t.due === null ? null : dateArg(t.due);
  if (t.customer.id === null || typeof date !== 'string') return null;
  const typed = t.rows.filter((r) => !isBlankRow(r));
  const read = typed.flatMap((r) => { const item = itemOf(r, t); return item ? [{ key: r.key, item }] : []; });
  if (!read.length) return null;
  return {
    invoice: { kind: 'sale', party_id: t.customer.id, invoice_date: date, due_date: due ?? null, notes: t.notes?.trim() || null, items: read.map((x) => x.item) },
    keys: read.map((x) => x.key), whole: read.length === typed.length && due !== undefined,
  };
}

/** Whether something typed differs from what the invoice started from. */
export function isChanged(t: Typed | undefined, from: Typed): boolean {
  if (!t) return false;
  const all = (x: Typed) => JSON.stringify([x.customer, x.date, x.due, x.notes ?? '', x.split, x.split ? null : x.account, x.adding,
    x.rows.filter((r) => !isBlankRow(r)).map((r) => [r.what, r.quantity, r.price, r.discount, r.tax, x.split ? r.account : null])]);
  return all(t) !== all(from);
}

/** What a customer owes, beside its name in the list. */
export function owes(c: Customer): { hint?: string; late?: boolean } {
  if (!isZero(c.late)) return { hint: tr`${formatAmount(c.late)} late, ${plural(c.late_days ?? 0, 'day', 'days')}`, late: true };
  return isZero(c.not_due) ? {} : { hint: tr`${formatAmount(c.not_due)} not due yet` };
}
