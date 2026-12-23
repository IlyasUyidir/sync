import type { Cell, Doc } from './doc';

/** F11.6: text a spreadsheet would run starts with an apostrophe. An amount is a number the database wrote, minus sign included. */
const cell = (value: Cell, text: boolean): string => {
  const v = value === null ? '' : text && /^[=+\-@\t\r]/.test(value) ? `'${value}` : value;
  return /[";\r\n]/.test(v) ? `"${v.replaceAll('"', '""')}"` : v;
};

/** One table, its fields between semicolons (Excel in French opens it as columns), with the byte order mark Excel needs to read accents. */
export function toCsv(doc: Doc): Blob {
  const table = doc.tables[0];
  if (!table) throw new Error('a file with no table');
  const lines = [table.columns.map((c) => cell(c.title, true)).join(';'), ...table.rows.map((r) => r.cells.map((v, i) => cell(v, table.columns[i]?.kind === 'text')).join(';'))];
  return new Blob(['\ufeff', lines.join('\r\n'), '\r\n'], { type: 'text/csv;charset=utf-8' });
}
