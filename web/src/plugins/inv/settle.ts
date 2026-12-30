// F4.81, F4.84: a payment and a credit note as their accountant types them, and as the database takes them.
import { formatAmount, formatDate, type Amount, type IsoDate } from '../../core/format';
import { amountArg, dateArg } from '../../core/journal/JournalList';
import { numberArg, type BookLine, type Opened, type Tax } from './desk';
import { keep } from '../../core/kept';
import { msg, tr } from '../../core/lang';

export type Problem = { severity: 'block' | 'warn'; code: string | null; message: string };
/** The paper it is booked from, attached to its draft (C17). */
export type Attached = { id: string; name: string };

// ---- a payment

/** F4.26: how it was paid, and the name of its proof (F4.27); cash has none. A compensation is posted by hand (F4.28). */
export const METHODS = [
  { key: 'transfer', name: msg('Transfer'), proof: msg('Transfer reference') }, { key: 'cheque', name: msg('Cheque'), proof: msg('Cheque number') },
  { key: 'card', name: msg('Card'), proof: msg('Authorisation number') }, { key: 'bill', name: msg('Bill'), proof: msg('Bill number') }, { key: 'cash', name: msg('Cash'), proof: null },
] as const;
export type Method = (typeof METHODS)[number]['key'];

/** F4.82: inv.payment_form(). */
export type PaymentForm = { today: IsoDate; letter: string; journals: { code: string; kind: 'bank' | 'cash'; account_no: string; account: string }[] };
export type Paid = { id: string; number: string; date: IsoDate; due: IsoDate; late: number | null; open: Amount; waits: Amount; pays: Amount; left: Amount };
/** F4.83: inv.payment_check(). */
export type PaymentTold = {
  date: IsoDate; journal: string; amount: Amount; placed: Amount; over: Amount; open: Amount; left: Amount; more: number; invoices: Paid[]; lines: BookLine[]; problems: Problem[];
};

/** `amount`: null while it is what the invoices picked add up to; `journal`: null while it is the method's own; `lines`: the invoices typed on, by id: left
 * out, or paid what is typed, null for what the database gives it. */
export type TypedPayment = {
  amount: string | null; date: string; method: Method; reference: string; journal: string | null; document: Attached | null; lines: Record<string, { pay: boolean; amount: string | null }>;
};

const payments = keep<TypedPayment>();
export const changePayment = payments.change;
export const dropPayment = payments.drop;
export const usePayments = payments.use;

export const newPayment = (form: PaymentForm): TypedPayment => ({ amount: null, date: formatDate(form.today), method: 'transfer', reference: '', journal: null, document: null, lines: {} });

/** F4.83: what is typed as inv.payment_check takes it; `whole`: nothing typed is left out of it. */
export function paymentOf(t: TypedPayment, invoice_id: string): { payment: Record<string, unknown>; whole: boolean } {
  const date = dateArg(t.date);
  const amount = t.amount === null ? null : amountArg(t.amount);
  const lines = Object.entries(t.lines).map(([id, l]) => ({ id, pay: l.pay, amount: l.amount === null ? null : amountArg(l.amount) }));
  return {
    payment: {
      invoice_id, amount: amount ?? null, date: date ?? null, method: t.method, reference: t.method === 'cash' ? null : t.reference.trim() || null, journal: t.journal,
      lines: lines.map((l) => ({ invoice_id: l.id, pay: l.pay, amount: l.amount ?? null })),
    },
    whole: amount !== undefined && typeof date === 'string' && lines.every((l) => l.amount !== undefined) && (t.method === 'cash' || t.reference.trim() !== ''),
  };
}

// ---- a credit note

/** F4.85: inv.credit_form(). */
export type CreditForm = {
  today: IsoDate; invoice: Opened; lines: { line_no: number; left: Amount; quantity: string | null; price: Amount | null }[];
  note: {
    id: string; date: IsoDate; notes: string | null; supplier_number: string | null; piece_ref: string | null; document_id: string | null;
    items: { line_no: number; quantity: string; unit_price: Amount }[]; draft: { id: string; version: number; status: string; mine: boolean; reason: string | null; by: string | null };
  } | null;
};
/** F4.85: inv.credit_check(). */
export type CreditTold = {
  date: IsoDate; posting_date: IsoDate; items: { line_no: number; ht: Amount }[]; ht: Amount; taxes: Tax[]; ttc: Amount; lines: BookLine[]; open: Amount; left: Amount; over: Amount; problems: Problem[];
};

/** `rows`: by the line of the invoice; `price`: null while it is the invoice's; `version`: of the draft it changes, null for a new one. */
export type TypedCredit = { version: number | null; date: string; number: string; notes: string; document: Attached | null; rows: { quantity: string; price: string | null }[] };

const credits = keep<TypedCredit>();
export const changeCredit = credits.change;
export const dropCredit = credits.drop;
export const useCredits = credits.use;

const typedNumber = (q: string) => q.replace('.', ',');

/** F4.84: a new one, nothing credited yet; or a draft as its maker takes it up again. */
export function openedCredit(f: CreditForm): TypedCredit {
  const { note } = f;
  const rows = f.lines.map((l, n) => {
    const i = note?.items.find((x) => x.line_no === l.line_no);
    const same = i !== undefined && i.unit_price === f.invoice.items[n]?.unit_price;
    return { quantity: i ? typedNumber(i.quantity) : '', price: i && !same ? formatAmount(i.unit_price) : null };
  });
  return {
    version: note?.draft.version ?? null, date: formatDate(note?.date ?? f.today), number: note?.supplier_number ?? '', notes: note?.notes ?? '',
    document: note?.document_id ? { id: note.document_id, name: tr('The paper it was booked from') } : null, rows,
  };
}

/** Every line, for what is left of it. */
export const creditAll = (f: CreditForm): TypedCredit['rows'] => f.lines.map((l, n) => ({
  quantity: l.quantity === null ? '' : typedNumber(l.quantity), price: l.price === null || l.price === f.invoice.items[n]?.unit_price ? null : formatAmount(l.price),
}));

const NOUGHT = /^0+(\.0+)?$/;

/** F4.85: what is typed as inv.credit_check takes it: the lines that can be read; `whole`: nothing typed is left out of it. Null while no line is credited. */
export function creditOf(t: TypedCredit, f: CreditForm): { note: Record<string, unknown>; whole: boolean } | null {
  const date = dateArg(t.date);
  let whole = typeof date === 'string' && (f.invoice.kind === 'sale' || t.number.trim() !== '');
  const items = t.rows.flatMap((r, n) => {
    const quantity = numberArg(r.quantity, 3);
    const price = r.price === null ? null : amountArg(r.price);
    const none = quantity === null || (quantity !== undefined && NOUGHT.test(quantity));
    if (none && (price === null || quantity !== null)) return [];
    if (none || quantity === undefined || price === undefined) { whole = false; return []; }
    return [{ line_no: f.lines[n]?.line_no, quantity, ...(price === null ? {} : { unit_price: price }) }];
  });
  if (!items.length || typeof date !== 'string') return null;
  return {
    note: { invoice_date: date, notes: t.notes.trim() || null, items, ...(f.invoice.kind === 'purchase' ? { supplier_number: t.number.trim() || null, document_id: t.document?.id ?? null } : {}) },
    whole,
  };
}

export const isCreditChanged = (t: TypedCredit | undefined, from: TypedCredit) => {
  const all = (x: TypedCredit) => JSON.stringify([x.date, x.number, x.notes.trim(), x.document?.id ?? null, x.rows]);
  return t !== undefined && all(t) !== all(from);
};
