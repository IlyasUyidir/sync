// F3.7, F3.24: a draft as its maker types it, and as core.draft_save, core.draft_check and core.template_check take it.
import { formatAmount, formatDate, isZero, type Amount, type IsoDate } from '../format';
import { amountArg, dateArg } from './JournalList';
import type { Line } from './rows';

/** C7.29: core.draft_form(), what the fields choose from. */
export type Template = {
  code: string; label: string; journal: string; kind: string; items: boolean; party: 'customer' | 'supplier' | 'any' | null; tva: boolean;
  accounts: { param: string; prefix: string }[]; debit: string[]; credit: string[];
};
export type Form = {
  today: IsoDate; journals: { code: string; label: string; kind: string }[]; accounts: { number: string; label: string; needs_party?: boolean }[];
  parties: { id: string; name: string; kind: 'customer' | 'supplier' | 'both'; ice?: string | null }[]; tax_codes: { code: string; label: string }[]; templates: Template[];
};

/** C7.27: one thing the checks say of a draft; `line`: the line it is about, counted from 1. */
export type Problem = { line: number | null; severity: 'block' | 'warn'; code: string | null; message: string };
export type Checked = { debit: Amount; credit: Amount; balanced: boolean; difference: Amount; problems: Problem[] };

/** C7.28: core.draft_open(). */
export type Opened = Checked & {
  id: string; version: number; status: string; mine: boolean; journal: string; date: IsoDate; label: string; piece_ref: string | null;
  document_id: string | null; document: string | null; reason: string | null; lines: (Line & { party_id: string | null; party: string | null })[];
};

/** What a field with a list holds: its text, and the id of the choice it names (null: none does). */
export type Chosen = { text: string; id: string | null };
/** `find`: what also finds it, unseen; `late`: its hint says something is late. */
export type Option = { id: string; text: string; hint?: string; find?: string; late?: boolean };
export const NONE: Chosen = { text: '', id: null };

export type TypedLine = { key: number; account: Chosen; party: Chosen; label: string; tax: Chosen; debit: string; credit: string };
export type Sheet = {
  journal: string; date: string; label: string; piece: string; document: { id: string; name: string } | null; lines: TypedLine[];
};
export type TypedItem = { key: number; accounts: Record<string, Chosen>; amount: string; tax: Chosen; initialTax: string };
export type TypedTemplate = {
  code: string; journal: string; initialJournal: string; date: string; label: string; piece: string; party: Chosen; items: TypedItem[];
};

/** F3.7: the draft being written: the one it was opened from (null: a new one) at the version opened, `base` what the books
 * hold of it, and what its maker typed since; `template`: the step that fills it from a template (F3.24). */
export type Work = {
  key: number; id: string | null; version: number | null; reason: string | null; base: string; sheet: Sheet; template: TypedTemplate | null;
};

let keys = 0;
const nextKey = () => { keys += 1; return keys; };

const blankLine = (): TypedLine => ({ key: nextKey(), account: NONE, party: NONE, label: '', tax: NONE, debit: '', credit: '' });
export const isBlank = (l: TypedLine) => [l.account.text, l.party.text, l.label, l.tax.text, l.debit, l.credit].every((t) => t.trim() === '');

/** The grid always ends with an empty line to write on. */
export function withBlank(lines: TypedLine[]): TypedLine[] {
  const last = lines.at(-1);
  return last && isBlank(last) ? lines : [...lines, blankLine()];
}

export const accountText = (no: string, label: string) => `${no} ${label}`;
const typedAmount = (a: Amount) => (isZero(a) ? '' : formatAmount(a));

/** G2: what was typed as the database reads it; what is not an amount goes as typed, and the database says so (P8.4). */
const amountOf = (typed: string): string | null => {
  const read = amountArg(typed);
  return read === undefined ? typed.trim() : read;
};
const orNull = (s: string) => (s === '' ? null : s);
/** A choice, or what was typed that names none, which the database refuses by its name. */
const choiceOf = (c: Chosen) => c.id ?? orNull(c.text.trim());

/** C7.26: the sheet as core.draft_save takes it, as text; null while its date is not one. The empty lines at the end are
 * not sent; one between two others is, and counts, so the number of a line is the one it shows at. */
export function draftOf(s: Sheet): string | null {
  const date = dateArg(s.date);
  if (typeof date !== 'string') return null;
  const lines = s.lines.slice(0, s.lines.findLastIndex((l) => !isBlank(l)) + 1);
  return JSON.stringify({
    journal: s.journal, date, label: s.label, piece_ref: orNull(s.piece), document_id: s.document?.id ?? null,
    lines: lines.map((l) => ({
      account_no: choiceOf(l.account), party_id: choiceOf(l.party), label: orNull(l.label),
      tax_code: choiceOf(l.tax), debit: amountOf(l.debit), credit: amountOf(l.credit),
    })),
  });
}

const written = (w: Omit<Work, 'base' | 'key'>): Work => ({ ...w, key: nextKey(), base: draftOf(w.sheet) ?? '' });

/** F3.7: a new draft: the books' day, the first journal, nothing else. */
export function newWork(form: Form): Work {
  return written({
    id: null, version: null, reason: null, template: null,
    sheet: { journal: form.journals[0]?.code ?? '', date: formatDate(form.today), label: '', piece: '', document: null, lines: withBlank([]) },
  });
}

export function openedWork(o: Opened): Work {
  return written({
    id: o.id, version: o.version, reason: o.reason, template: null,
    sheet: {
      journal: o.journal, date: formatDate(o.date), label: o.label, piece: o.piece_ref ?? '',
      document: o.document_id === null ? null : { id: o.document_id, name: o.document ?? '' },
      lines: withBlank(o.lines.map((l) => ({
        key: nextKey(), account: { id: l.account_no, text: accountText(l.account_no, l.account) },
        party: l.party_id === null ? NONE : { id: l.party_id, text: l.party ?? '' }, label: l.label ?? '',
        tax: l.tax_code === null ? NONE : { id: l.tax_code, text: l.tax_code }, debit: typedAmount(l.debit), credit: typedAmount(l.credit),
      }))),
    },
  });
}

const isTyped = (i: TypedItem) => i.tax.text !== i.initialTax || i.amount !== '' || Object.values(i.accounts).some((a) => a.text !== '');

/** Whether a template's own fields hold something typed or picked: its journal, its amounts, their accounts or their codes. */
export const hasLines = (t: TypedTemplate) => t.journal !== t.initialJournal || t.items.some(isTyped);

/** F3.24: whether the step holds what a blank draft has no field for: its party too. */
export const hasOwn = (t: TypedTemplate) => t.party.text !== '' || hasLines(t);

/** Whether the maker typed something the books do not hold. */
export function isDirty(w: Work): boolean {
  const { template: t, sheet } = w;
  return draftOf(sheet) !== w.base || (t !== null && (hasOwn(t) || t.piece !== sheet.piece || t.label !== sheet.label || t.date !== sheet.date));
}

export function newItem(t: Template, form: Form): TypedItem {
  // the rate most papers carry, shown in its field; another is picked there
  const tax = t.tva && form.tax_codes.some((c) => c.code === 'T20') ? { id: 'T20', text: 'T20' } : NONE;
  return { key: nextKey(), accounts: Object.fromEntries(t.accounts.map((a) => [a.param, NONE])), amount: '', tax, initialTax: tax.text };
}

/** F2.28, F3.24: the amounts typed for one template as another takes them: each with its code, and an account it takes. */
export function itemsFor(t: Template, form: Form, items: TypedItem[]): TypedItem[] {
  const kept = items.map((i) => {
    const fresh = newItem(t, form);
    const [was] = Object.values(i.accounts);
    const accounts = Object.fromEntries(t.accounts.map((a) => [a.param, was?.id?.startsWith(a.prefix) ? was : fresh.accounts[a.param] ?? NONE]));
    return { ...fresh, amount: i.amount, tax: t.tva && i.tax.id !== null ? i.tax : fresh.tax, accounts };
  });
  return t.items ? kept : kept.slice(0, 1);
}

/** F3.24: whether another template has no place for something typed or picked: a party of another kind, a journal, more than one
 * amount, an account, a code. */
export function dropsTyped(from: Template, w: TypedTemplate, to: Template, form: Form): boolean {
  const kept = itemsFor(to, form, w.items);
  return (w.party.text !== '' && to.party !== from.party) || w.journal !== w.initialJournal || w.items.some((i, n) => {
    const k = kept[n];
    return k === undefined ? isTyped(i)
      : (i.tax.text !== i.initialTax && k.tax !== i.tax) || Object.values(i.accounts).some((a) => a.text !== '' && !Object.values(k.accounts).includes(a));
  });
}

/** F3.24: the step opens with what the sheet already says; another template keeps what it shares with the one before. */
export function templateStep(t: Template, form: Form, from: Pick<TypedTemplate, 'date' | 'label' | 'piece'> & { party?: Chosen; items?: TypedItem[] }): TypedTemplate {
  return { code: t.code, journal: t.journal, initialJournal: t.journal, date: from.date, label: from.label, piece: from.piece, party: from.party ?? NONE,
    items: from.items ? itemsFor(t, form, from.items) : [newItem(t, form)] };
}

/** C6.33: the step as core.template_check and core.draft_from_template take it, as text; null while a field they need is empty
 * or cannot be read. */
export function paramsOf(t: Template, w: TypedTemplate, document: string | null): string | null {
  const date = dateArg(w.date);
  // a template without a party takes none: what an earlier one was given is hidden, and would decide its TVA (C6.39)
  const party = t.party === null ? NONE : w.party;
  if (typeof date !== 'string' || (party.id === null && party.text.trim() !== '')) return null;
  const items = w.items.map((i) => ({
    ht: amountArg(i.amount), tva_code: i.tax.id, accounts: Object.fromEntries(t.accounts.map((a) => [a.param, i.accounts[a.param]?.id ?? null])),
  }));
  if (items.some((i) => typeof i.ht !== 'string' || (t.tva && i.tva_code === null) || Object.values(i.accounts).includes(null))) return null;
  const [one] = items;
  return JSON.stringify({
    journal: w.journal, date, label: orNull(w.label.trim()), piece_ref: orNull(w.piece.trim()), document_id: document, party_id: party.id,
    ...(t.items ? { items } : { amount: one?.ht, tva_code: one?.tva_code ?? null, accounts: one?.accounts }),
  });
}
