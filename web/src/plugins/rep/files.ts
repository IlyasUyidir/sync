import { rpc } from '../../core/api/client';
import type { Amount } from '../../core/format';
import { formatDate, type IsoDate } from '../../core/format';
import type { Column, Doc, Row, Stamp, Table } from '../../core/export/doc';
import type { FileOf } from '../../core/export/exportFile';
import type { Page } from './types';
import { msg, sayDb, tr } from '../../core/lang';

// Amounts come as the text the database wrote and go to the file as they are (P8.3); a whole one reads as a number (parseJson).
type Money = Amount | number | null;
const m = (a: Money) => (a === null ? null : String(a));
const PENDING = msg('Opening entries not posted yet');

type Trial = { account_no: string | null; label: string | null; opening: Money; debit: Money; credit: Money; closing: Money };
type Move = { account_no: string; ref: string | null; entry_date: IsoDate; journal_code: string | null; label: string; party_name: string | null; debit: Money; credit: Money; balance: Money };
type Posted = { ref: string | null; entry_date: IsoDate | null; label: string; debit: Money; credit: Money };
type CpcLine = { label: string; kind: 'rubric' | 'total'; amount: Money; amount_n1: Money };
type BilanLine = { label: string; side: 'actif' | 'passif'; kind: 'rubric' | 'total'; gross: Money; amort: Money; net: Money; net_n1: Money; pending: boolean };

type Aged = { party_name: string | null; not_due: Money; d1_30: Money; d31_60: Money; d61_90: Money; d91_120: Money; over_120: Money; unapplied: Money; total: Money };
type Apart = { ref: string | null; label: string; amount: Money };
type Proof = {
  statement_balance: Money; ledger_balance: Money; start_difference: Money; unmatched_statement_total: Money; unmatched_ledger_total: Money; holds: boolean;
  unmatched_statement: (Apart & { op_date: IsoDate })[]; unmatched_ledger: (Apart & { entry_date: IsoDate })[];
};

const text = (title: string, share: number): Column => ({ title, kind: 'text', share });
const amount = (title: string, share = 1.4): Column => ({ title, kind: 'amount', share });
const date = (title: string): Column => ({ title, kind: 'date', share: 1.1 });
const tone = (kind: 'rubric' | 'total'): Pick<Row, 'tone'> => (kind === 'total' ? { tone: 'total' } : {});

async function trial(year: number, from: IsoDate, to: IsoDate, seal: Stamp['upto_seal']): Promise<Table> {
  const rows = await rpc<Trial[]>('rep', 'trial_balance', { year_id: year, date_from: from, date_to: to, level: 'full', upto_seal: seal });
  return {
    name: tr('Trial balance'), columns: [text(tr('Account'), 1), text(tr('Label'), 3.6), amount(tr('Opening')), amount(tr('Debit')), amount(tr('Credit')), amount(tr('Closing'))],
    rows: rows.map((r) => ({ cells: [r.account_no, r.account_no === null ? sayDb(r.label ?? '') : r.label, m(r.opening), m(r.debit), m(r.credit), m(r.closing)], ...(r.account_no === null ? { tone: 'total' as const } : {}) })),
  };
}

async function ledger(from: IsoDate, to: IsoDate, seal: Stamp['upto_seal']): Promise<Table> {
  // F7.33
  const { rows } = await rpc<{ rows: Move[] }>('rep', 'ledger_lines', { account_from: '1', account_to: '9', date_from: from, date_to: to, upto_seal: seal });
  return {
    name: tr('General ledger'),
    columns: [text(tr('Account'), 0.9), date(tr('Date')), text(tr('Entry'), 1.5), text(tr('Journal'), 0.7), text(tr('Label'), 3.4), text(tr('Party'), 2.2), amount(tr('Debit')), amount(tr('Credit')), amount(tr('Balance'))],
    rows: rows.map((r) => ({ cells: [r.account_no, r.entry_date, r.ref, r.journal_code, r.ref === null ? sayDb(r.label) : r.label, r.party_name, m(r.debit), m(r.credit), m(r.balance)], ...(r.ref === null ? { tone: 'head' as const } : {}) })),
  };
}

async function cpc(year: number, seal: Stamp['upto_seal']): Promise<Table> {
  const rows = await rpc<CpcLine[]>('rep', 'cpc', { year_id: year, upto_seal: seal });
  return { name: 'Compte de produits et charges', columns: [text('Libellé', 5), amount('Exercice'), amount('Exercice précédent')], rows: rows.map((r) => ({ cells: [r.label, m(r.amount), m(r.amount_n1)], ...tone(r.kind) })) };
}

async function bilan(year: number, day: IsoDate, seal: Stamp['upto_seal']): Promise<{ tables: Table[]; notes: string[] }> {
  const rows = await rpc<BilanLine[]>('rep', 'bilan', { year_id: year, as_of: day, upto_seal: seal });
  return {
    notes: rows.some((r) => r.pending) ? [tr(PENDING)] : [],
    tables: [
      { name: 'Actif', columns: [text('Actif', 4), amount('Brut'), amount('Amort. et prov.'), amount('Net'), amount('Exercice précédent')],
        rows: rows.filter((r) => r.side === 'actif').map((r) => ({ cells: [r.label, m(r.gross), m(r.amort), m(r.net), m(r.net_n1)], ...tone(r.kind) })) },
      { name: 'Passif', columns: [text('Passif', 4), amount('Exercice'), amount('Exercice précédent')],
        rows: rows.filter((r) => r.side === 'passif').map((r) => ({ cells: [r.label, m(r.net), m(r.net_n1)], ...tone(r.kind) })) },
    ],
  };
}

/** F11.17: the statement against the books, and what is on one side alone. */
function proof(account: string, name: string, day: IsoDate): FileOf {
  return { label: tr`Reconciliation of ${name}, ${formatDate(day)}`, kind: 'bank_reconciliation', params: { as_of: day, account_no: account }, exts: ['pdf', 'xlsx'],
    read: async (s) => {
      const [r] = await rpc<Proof[]>('bank', 'reconciliation', { account_no: account, as_of: day, upto_seal: s.upto_seal });
      const doc = { title: tr('Bank reconciliation'), subtitle: tr`${name}, on ${formatDate(day)}` };
      if (!r) return { ...doc, notes: [tr('No statement of this account on this day')], tables: [] };
      const apart: Column[] = [date(tr('Date')), text(tr('Reference'), 1.5), text(tr('Label'), 4), amount(tr('Amount'))];
      return { ...doc, notes: r.holds ? [] : [tr('The two sides differ')], tables: [
        { name: tr('Balances'), columns: [text('', 4), amount(tr('Amount'))], rows: [
          { cells: [tr('Balance of the books'), m(r.ledger_balance)] }, { cells: [tr('Less: difference before the first statement'), m(r.start_difference)] },
          { cells: [tr('Plus: on the statement, not in the books'), m(r.unmatched_statement_total)] }, { cells: [tr('Less: in the books, not on the statement'), m(r.unmatched_ledger_total)] },
          { cells: [tr('Balance of the statement'), m(r.statement_balance)], tone: 'total' }] },
        { name: tr('On the statement, not in the books'), columns: apart, rows: r.unmatched_statement.map((l) => ({ cells: [l.op_date, l.ref, l.label, m(l.amount)] })) },
        { name: tr('In the books, not on the statement'), columns: apart, rows: r.unmatched_ledger.map((l) => ({ cells: [l.entry_date, l.ref, l.label, m(l.amount)] })) }] };
    } };
}

/** F11.11 to F11.14, F11.16, F11.17, F11.19, F11.20: what Reports can put in a file, for the period it shows. */
export function filesOf(page: Page & { day: IsoDate }): FileOf[] {
  const { year, day } = page;
  const span = { date_from: year.starts_on, date_to: day };
  const range = tr`${formatDate(year.starts_on)} to ${formatDate(day)}#dates`;
  const notes = page.pending ? [tr(PENDING)] : [];
  const one = (title: string, subtitle: string, read: (s: Stamp) => Promise<Table>) => async (s: Stamp): Promise<Doc> => ({ title, subtitle, notes, tables: [await read(s)] });
  const files: FileOf[] = [
    { label: tr`Income statement (CPC), ${year.label}`, kind: 'cpc', params: { year_id: year.id }, exts: ['pdf', 'xlsx'],
      read: one('Compte de produits et charges', `Exercice ${year.label}`, (s) => cpc(year.id, s.upto_seal)) },
    { label: tr`Balance sheet (Bilan), ${formatDate(day)}`, kind: 'bilan', params: { as_of: day }, exts: ['pdf', 'xlsx'],
      read: async (s) => ({ title: 'Bilan', subtitle: `Au ${formatDate(day)}`, ...await bilan(year.id, day, s.upto_seal) }) },
    { label: tr`Trial balance, ${range}`, kind: 'trial_balance', params: span, exts: ['pdf', 'xlsx'], read: one(tr('Trial balance'), range, (s) => trial(year.id, year.starts_on, day, s.upto_seal)) },
    { label: tr`General ledger, ${range}`, kind: 'general_ledger', params: span, exts: ['pdf', 'xlsx'], read: one(tr('General ledger'), range, (s) => ledger(year.starts_on, day, s.upto_seal)) },
    { label: tr`Journals, ${range}`, kind: 'journal', params: span, exts: ['pdf', 'xlsx'],
      read: async (s) => {
        const tables = await Promise.all(page.journals.map(async (j): Promise<Table> => {
          const rows = await rpc<Posted[]>('rep', 'journal_lines', { journal: j.code, ...span, upto_seal: s.upto_seal });
          return { name: `${j.code} ${sayDb(j.label)}`, columns: [date(tr('Date')), text(tr('Entry'), 1.5), text(tr('Label'), 4), amount(tr('Debit')), amount(tr('Credit'))],
            rows: rows.map((r) => ({ cells: [r.entry_date, r.ref, r.ref === null ? sayDb(r.label) : r.label, m(r.debit), m(r.credit)], ...(r.ref === null ? { tone: 'total' as const } : {}) })) };
        }));
        return { title: tr('Journals'), subtitle: range, notes, tables: tables.filter((t) => t.rows.some((r) => r.tone !== 'total')) };
      } },
    { label: tr`General ledger, ${range}`, kind: 'ledger_csv', params: span, exts: ['csv'], read: one(tr('General ledger'), range, (s) => ledger(year.starts_on, day, s.upto_seal)) },
  ];
  // F7.31: the books of two other screens, exported from here
  files.push({ label: tr`Aged balance, ${formatDate(day)}`, kind: 'aged_balance', params: { as_of: day }, exts: ['pdf', 'xlsx'],
    read: async (s) => ({ title: tr('Aged balance'), subtitle: tr`On ${formatDate(day)}`, notes, tables: await Promise.all((['customers', 'suppliers'] as const).map(async (side): Promise<Table> => {
      const rows = await rpc<Aged[]>('inv', 'aged_balance', { as_of: day, side, upto_seal: s.upto_seal });
      return { name: side === 'customers' ? tr('Customers') : tr('Suppliers'),
        columns: [text(tr('Name'), 2.6), amount(tr('Not due')), amount(tr('1 to 30 days')), amount(tr('31 to 60')), amount(tr('61 to 90')), amount(tr('91 to 120')), amount(tr('Over 120')), amount(tr('Not matched')), amount(tr('Total'))],
        rows: rows.map((r) => ({ cells: [r.party_name, m(r.not_due), m(r.d1_30), m(r.d31_60), m(r.d61_90), m(r.d91_120), m(r.over_120), m(r.unapplied), m(r.total)] })) };
    })) }) });
  for (const j of page.journals) if (j.bank !== null) files.push(proof(j.bank, `${sayDb(j.label)} ${j.bank}`, day));
  // F7.6
  if (year.status === 'closed') files.push({ label: tr`Inventory book, ${year.label}`, kind: 'inventory_book', params: { year_id: year.id }, exts: ['pdf', 'xlsx'],
    read: async (s) => {
      const [t, b, c] = await Promise.all([trial(year.id, year.starts_on, year.ends_on, s.upto_seal), bilan(year.id, year.ends_on, s.upto_seal), cpc(year.id, s.upto_seal)]);
      return { title: 'Livre d\'inventaire', subtitle: `Exercice ${year.label}`, notes: b.notes, tables: [t, ...b.tables, c] };
    } });
  return files;
}
