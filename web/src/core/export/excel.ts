import type { Cell as ExcelCell } from 'exceljs';
import { stampLines, type Cell, type Column, type Doc, type Stamp } from './doc';
import { tr } from '../lang';

const AMOUNT = '#,##0.00';

/** F11.5: an amount is a number, a date a date, and everything else text, never a formula. */
function fill(at: ExcelCell, value: Cell, kind: Column['kind']): void {
  if (value === null || value === '') return;
  if (kind === 'amount') { at.value = Number(value); at.numFmt = AMOUNT; }
  else if (kind === 'count') at.value = Number(value);
  else if (kind === 'date') { at.value = new Date(`${value.slice(0, 10)}T00:00:00Z`); at.numFmt = 'dd/mm/yyyy'; }
  else at.value = value;
}

const name = (s: string, taken: Set<string>): string => {
  const base = s.replace(/[\\/?*[\]:]/g, ' ').slice(0, 28);
  let n = base;
  for (let i = 2; taken.has(n.toLowerCase()); i++) n = `${base.slice(0, 25)} ${i}`;
  taken.add(n.toLowerCase());
  return n;
};

/** F11.4, F11.5: one sheet per table, then the stamp, which the document's properties repeat. */
export async function toExcel(doc: Doc, stamp: Stamp, company: string): Promise<Blob> {
  // W.9
  const { default: excel } = await import('exceljs');
  const book = new excel.Workbook();
  const lines = stampLines(stamp);
  book.creator = stamp.user_name;
  book.lastModifiedBy = stamp.user_name;
  book.created = new Date(stamp.generated_at);
  book.modified = book.created;
  book.title = doc.title;
  book.subject = doc.subtitle;
  book.company = company;
  book.description = lines.map(([k, v]) => `${k}: ${v}`).join('\n');
  const taken = new Set(['stamp']);
  for (const table of doc.tables) {
    const sheet = book.addWorksheet(name(table.name, taken));
    const head = [company, doc.title, doc.subtitle, ...(doc.notes ?? [])].filter((x) => x !== '');
    head.forEach((text, i) => { const c = sheet.getCell(i + 1, 1); c.value = text; c.font = { bold: i < 2, size: i === 1 ? 14 : 11 }; });
    const top = head.length + 2;
    const width = table.columns.reduce((n, c) => n + c.share, 0);
    table.columns.forEach((c, i) => {
      const at = sheet.getCell(top, i + 1);
      at.value = c.title;
      at.font = { bold: true };
      at.border = { bottom: { style: 'medium' } };
      if (c.kind === 'amount' || c.kind === 'count') at.alignment = { horizontal: 'right' };
      sheet.getColumn(i + 1).width = Math.max(c.kind === 'text' ? 10 : 14, Math.round((c.share / width) * 120));
    });
    sheet.views = [{ state: 'frozen', ySplit: top }];
    table.rows.forEach((row, n) => {
      row.cells.forEach((value, i) => {
        const at = sheet.getCell(top + 1 + n, i + 1);
        fill(at, value, table.columns[i]?.kind ?? 'text');
        if (row.tone) at.font = { bold: true };
        if (row.tone === 'total') at.border = { top: { style: 'thin' } };
      });
    });
  }
  const sheet = book.addWorksheet(tr('Stamp'));
  sheet.getColumn(1).width = 18;
  sheet.getColumn(2).width = 72;
  lines.forEach(([k, v], i) => { sheet.getCell(i + 1, 1).value = k; sheet.getCell(i + 1, 1).font = { bold: true }; sheet.getCell(i + 1, 2).value = v; });
  return new Blob([await book.xlsx.writeBuffer()], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' });
}
