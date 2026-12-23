import { formatAmount, formatDate, formatStamp, type Amount, type IsoDate } from '../format';

/** What a file holds, before it is a PDF, a workbook or a CSV: tables of what the database gave, as it gave it. */
export type Cell = string | null;
/** `text` is data and stays text (F11.5); `count` a whole number; `amount` the database's text of it. `share`: of the page's width. */
export type Column = { title: string; kind: 'text' | 'amount' | 'date' | 'count'; share: number };
export type Row = { cells: Cell[]; tone?: 'total' | 'head' };
export type Table = { name: string; columns: Column[]; rows: Row[] };
/** `notes`: sentences printed under the title (F7.14's banner). */
export type Doc = { title: string; subtitle: string; notes?: string[]; tables: Table[] };

export type Kind = 'trial_balance' | 'general_ledger' | 'journal' | 'cpc' | 'bilan' | 'tva_return' | 'aged_balance' | 'bank_reconciliation' | 'invoice' | 'ledger_csv'
  | 'inventory_book' | 'party_data' | 'audit_extract' | 'security_log';
export type Ext = 'pdf' | 'xlsx' | 'csv';

/** C15.5: what core.export_log answers. */
export type Stamp = {
  export_id: number | string; generated_at: string; user_name: string; role: string; kind: Kind; params: Record<string, unknown>;
  period_from: IsoDate | null; period_to: IsoDate | null; upto_seal: number | string; head_hash: string | null; copy_no: number;
};

/** F11.7 */
export const PDF_LINES = 5000;
export const linesOf = (doc: Doc) => doc.tables.reduce((n, t) => n + t.rows.length, 0);

/** A cell as a reader sees it, in a PDF. */
export function shown(cell: Cell, kind: Column['kind']): string {
  if (cell === null || cell === '') return '';
  return kind === 'amount' ? formatAmount(cell as unknown as Amount) : kind === 'date' ? formatDate(cell as IsoDate) : cell;
}

export function period(s: Stamp): string {
  if (s.period_from && s.period_to) return `${formatDate(s.period_from)} to ${formatDate(s.period_to)}`;
  return s.period_from ? `from ${formatDate(s.period_from)}` : s.period_to ? `to ${formatDate(s.period_to)}` : 'All dates';
}

/** C15.6, F11.3: the head of the chain, short: enough to find it. */
export const short = (hash: string | null) => (hash ? hash.slice(0, 16) : 'empty chain');

const ROLES: Record<string, string> = { accountant: 'Accountant', finance_manager: 'Finance manager', auditor: 'Auditor', sysadmin: 'System admin' };

/** F11.3, F11.4: the stamp, as name and value. */
export function stampLines(s: Stamp): [string, string][] {
  return [
    ['Export', String(s.export_id)], ['Generated at', formatStamp(s.generated_at)], ['By', `${s.user_name}, ${ROLES[s.role] ?? s.role}`], ['Period', period(s)],
    ['Up to seal', String(s.upto_seal)], ['Chain head', s.head_hash ?? 'empty chain'], ['Copy', String(s.copy_no)],
  ];
}

/** F11.2: sync_<kind>_<period>_<export id>.<ext>; `of`: what the file is about when no period says it (an invoice's number). */
export function fileName(s: Stamp, ext: Ext, of?: string): string {
  const days = [s.period_from, s.period_to].filter((d) => d !== null).map((d) => d.replaceAll('-', ''));
  return `sync_${s.kind}_${of?.replace(/[^\w-]+/g, '-') ?? (days.length ? days.join('-') : 'all')}_${s.export_id}.${ext}`;
}
