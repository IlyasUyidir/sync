import type { Amount, IsoDate } from '../../core/format';

/** F5.43: what a statement line could be: an entry, a draft (`tied`: made for it, F5.23), an open invoice, or an account a line like it went to. */
export type Likely =
  | { kind: 'entry'; entry_line_id: number; entry_id: number; ref: string; label: string; date: IsoDate; days: number }
  | { kind: 'draft'; draft_id: string; version: number; status: string; ref: string | null; label: string; date: IsoDate; mine: boolean; maker: string; tied: boolean; days?: number }
  | { kind: 'invoice'; invoice_id: string; ref: string; party_id: string; party: string; date: IsoDate; named: boolean }
  | { kind: 'like'; account_no: string; tax_code: string | null; party_id: string | null };
export type StatementRow = { side: 'statement'; id: number; date: IsoDate; label: string; ref: string | null; amount: Amount; match: Likely | null };
export type BooksRow = { side: 'books'; id: number; date: IsoDate; label: string; ref: string; amount: Amount; entry_id: number; days: number };
export type Row = StatementRow | BooksRow;
/** F5.42: `from` and `to`: where the step stands, for drawing. */
export type Step = { kind: 'books' | 'start' | 'statement' | 'waits' | 'bank'; id?: number | null; label: string | null; count?: number; amount: Amount; from: Amount; to: Amount };
export type Group = { group_id: number; date: IsoDate; amount: Amount; lines: number; label: string; entries: { entry_id: number; ref: string; date: IsoDate; piece_ref: string }[] };
/** F5.41: bank.screen(). */
export type Page = {
  as_of: IsoDate; accounts: { account_no: string; bank: string }[]; account_no: string | null; bank: string | null; journal: string | null; ending: string | null;
  statement: { id: number; date_from: IsoDate; date_to: IsoDate; filename: string } | null; reconciled: IsoDate | null;
  statement_balance: Amount | null; ledger_balance: Amount | null; apart: Amount | null; even: boolean; open: number; waits: number;
  rows: Row[]; more: number; steps: Step[]; matched: { lines: number; entries: number; amount: Amount; groups: Group[] };
};
