import { formatAmount, formatDate, type Amount, type IsoDate } from '../../core/format';
import { tr } from '../../core/lang';

export type Profile = {
  id: number; account_no: string; name: string; delimiter: string; encoding: string; date_format: string; decimal_sep: string; header_rows: number; col_date: number; col_label: number; col_ref: number | null; col_amount: number | null;
  col_debit: number | null; col_credit: number | null;
};
/** A line of a statement, as it was read: bank.settings_lines(). */
export type Read = { id: number; account_no: string; date: IsoDate; label: string; ref: string | null; amount: Amount; matched: boolean };

const text = (a: Amount) => a as unknown as string;
/** A day as the bank writes it in its file. */
export function rawDate(d: IsoDate, format: string): string {
  const [y = '', m = '', day = ''] = d.split('-');
  return format.replace('yyyy', y).replace('mm', m).replace('dd', day);
}
/** An amount as the bank writes it: -65,00. `side`: of a file with a column for each, what this one holds. */
export function rawAmount(a: Amount, sep: string, side?: 'debit' | 'credit'): string {
  const t = text(a);
  if (side) return t.startsWith('-') === (side === 'debit') ? t.replace('-', '').replace('.', sep) : '';
  return t.replace('.', sep);
}

type Column = { name: string; head: string; at: number; width: number; raw: (l: Read) => string; read: (l: Read) => string };
/** The columns Sync reads, in the order of the file. */
export function columns(p: Profile): Column[] {
  const all: (Omit<Column, 'at'> & { at: number | null })[] = [
    { name: tr('Date'), head: 'date', at: p.col_date, width: 170, raw: (l) => rawDate(l.date, p.date_format), read: (l) => formatDate(l.date) },
    { name: tr('Label'), head: 'libelle', at: p.col_label, width: 330, raw: (l) => l.label, read: (l) => l.label },
    { name: tr('Reference'), head: 'reference', at: p.col_ref, width: 150, raw: (l) => l.ref ?? '', read: (l) => l.ref ?? tr('None') },
    { name: tr('Amount'), head: 'montant', at: p.col_amount, width: 178, raw: (l) => rawAmount(l.amount, p.decimal_sep), read: (l) => formatAmount(l.amount) },
    { name: tr('Debit'), head: 'debit', at: p.col_debit, width: 150, raw: (l) => rawAmount(l.amount, p.decimal_sep, 'debit'), read: (l) => (text(l.amount).startsWith('-') ? formatAmount(l.amount) : '\u00a0') },
    { name: tr('Credit'), head: 'credit', at: p.col_credit, width: 150, raw: (l) => rawAmount(l.amount, p.decimal_sep, 'credit'), read: (l) => (text(l.amount).startsWith('-') ? '\u00a0' : formatAmount(l.amount)) },
  ];
  return all.flatMap((c) => (c.at === null ? [] : [{ ...c, at: c.at }])).sort((a, b) => a.at - b.at);
}

/** Three lines to show the file with: those that still wait for their entry first, in the order of their days. */
export function sample(lines: Read[]): Read[] {
  return [...lines.filter((l) => !l.matched), ...lines.filter((l) => l.matched)].slice(0, 3).sort((a, b) => (a.date === b.date ? a.id - b.id : a.date < b.date ? -1 : 1));
}
