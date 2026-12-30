// F5.3 to F5.5: a bank's file read with the profile of its account, before anything is sent; the database checks every line again.
import { tr } from '../../core/lang';
export type Profile = {
  id: number; name: string; delimiter: string; encoding: string; date_format: 'dd/mm/yyyy' | 'yyyy-mm-dd' | 'dd-mm-yyyy'; decimal_sep: ',' | '.'; header_rows: number;
  col_date: number; col_label: number; col_ref: number | null; col_amount: number | null; col_debit: number | null; col_credit: number | null;
};
/** One line as bank.statement_import takes it; `amount`: digits and a dot, as it was written. */
export type Read = { op_date: string; label: string; ref: string | null; amount: string };
export type Bad = { row: number; why: string };

/** The cells of a file: quoted ones may hold the delimiter, a quote written twice, or a line break. Each row with its number in the file. */
export function cells(text: string, delimiter: string): { row: number; cells: string[] }[] {
  const out: { row: number; cells: string[] }[] = [];
  let line = [''];
  let quoted = false;
  let row = 1;
  let start = 1;
  const end = () => { if (line.some((c) => c.trim() !== '')) out.push({ row: start, cells: line }); line = ['']; start = row; };
  for (let i = text.startsWith('\uFEFF') ? 1 : 0; i < text.length; i += 1) {
    const c = text[i] ?? '';
    const last = line.length - 1;
    if (c === '\n') row += 1;
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { line[last] += '"'; i += 1; } else if (c === '"') quoted = false;
      else line[last] += c;
    } else if (c === '"' && line[last]?.trim() === '') { line[last] = ''; quoted = true; } else if (c === delimiter) line.push('');
    else if (c === '\n') end();
    else if (c !== '\r') line[last] += c;
  }
  end();
  return out;
}

const DATES = {
  'dd/mm/yyyy': /^(?<d>\d{1,2})\/(?<m>\d{1,2})\/(?<y>\d{4})$/, 'dd-mm-yyyy': /^(?<d>\d{1,2})-(?<m>\d{1,2})-(?<y>\d{4})$/, 'yyyy-mm-dd': /^(?<y>\d{4})-(?<m>\d{1,2})-(?<d>\d{1,2})$/,
} as const;

export function readDate(cell: string, format: Profile['date_format']): string | null {
  const g = DATES[format].exec(cell.trim())?.groups;
  if (!g) return null;
  const iso = `${g.y ?? ''}-${(g.m ?? '').padStart(2, '0')}-${(g.d ?? '').padStart(2, '0')}`;
  const d = new Date(`${iso}T00:00:00Z`);
  return Number.isNaN(d.getTime()) || d.toISOString().slice(0, 10) !== iso ? null : iso;
}

/** F5.5: digits, spaces and the profile's own separator, at most 2 decimals; null when it is no amount. */
export function readAmount(cell: string, sep: ',' | '.'): string | null {
  const t = cell.replace(/[\s\u00A0\u202F]/g, '').replace(/^[−–]/, '-').replace(/^\+/, '');
  const m = (sep === ',' ? /^(-?)(\d{1,12})(?:,(\d{1,2}))?$/ : /^(-?)(\d{1,12})(?:\.(\d{1,2}))?$/).exec(t);
  return m ? `${m[1] ?? ''}${m[2] ?? ''}${m[3] === undefined ? '' : `.${m[3]}`}` : null;
}

const NOUGHT = /^-?0+(\.0+)?$/;
const turned = (a: string) => (a.startsWith('-') ? a.slice(1) : `-${a}`);

/** F5.3: one signed amount, or money out in one column and in in the other; both in one row is no amount. */
function amountOf(at: (col: number | null) => string, p: Profile): string | null {
  if (p.col_amount !== null) return readAmount(at(p.col_amount), p.decimal_sep);
  const [out, into] = [p.col_debit, p.col_credit].map((c) => (at(c).trim() === '' ? '0' : readAmount(at(c), p.decimal_sep)));
  if (out == null || into == null) return null;
  if (NOUGHT.test(out)) return into;
  return NOUGHT.test(into) ? turned(out) : null;
}

export function readFile(bytes: ArrayBuffer, p: Profile): { lines: Read[]; bad: Bad[] } {
  const lines: Read[] = [];
  const bad: Bad[] = [];
  // the heading is the first rows of the file, blank ones left out
  for (const r of cells(new TextDecoder(p.encoding).decode(bytes), p.delimiter).slice(p.header_rows)) {
    const at = (col: number | null) => (col === null ? '' : r.cells[col - 1] ?? '');
    const op_date = readDate(at(p.col_date), p.date_format);
    const amount = amountOf(at, p);
    const label = at(p.col_label).trim();
    const why = op_date === null ? tr`no date ${p.date_format} in column ${p.col_date}` : amount === null ? tr('no amount that can be read') : NOUGHT.test(amount) ? tr('its amount is zero') : label === '' ? tr('no label') : null;
    if (why !== null || op_date === null || amount === null) bad.push({ row: r.row, why: why ?? '' });
    else lines.push({ op_date, label, ref: at(p.col_ref).trim() || null, amount });
  }
  return { lines, bad };
}

/** What the database keeps to know the file again. */
export async function sha256(bytes: ArrayBuffer): Promise<string> {
  return `\\x${[...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))].map((b) => b.toString(16).padStart(2, '0')).join('')}`;
}
