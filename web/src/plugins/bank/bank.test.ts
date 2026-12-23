import { describe, expect, test } from 'vitest';
import type { Amount } from '../../core/format';
import { cells, readAmount, readDate, readFile, type Profile } from './csv';
import type { Step } from './types';
import { heights } from './Waterfall';

const profile: Profile = { id: 1, name: 'x', delimiter: ';', encoding: 'utf-8', date_format: 'dd/mm/yyyy', decimal_sep: ',', header_rows: 1, col_date: 1, col_label: 2, col_ref: null, col_amount: 3, col_debit: null, col_credit: null };
const bytes = (s: string) => new TextEncoder().encode(s).buffer;

describe('F5-13 a bank file is read with its profile', () => {
  test('1 234,50 is 1 234,50; what the profile does not say is no amount', () => {
    expect(['1 234,50', '1\u00A0234,50', '-65', '−65,5', '+12,00', '0,10'].map((c) => readAmount(c, ','))).toEqual(['1234.50', '1234.50', '-65', '-65.5', '12.00', '0.10']);
    expect(['1.234,50', '2.700', '2,700', '1,2,3', 'abc', '', '1e3', '12345678901234'].map((c) => readAmount(c, ','))).toEqual(Array(8).fill(null));
    expect(['1234.50', '1,234.50', '2.70'].map((c) => readAmount(c, '.'))).toEqual(['1234.50', null, '2.70']);
  });
  test('dates of each format, days that exist', () => {
    expect([readDate('5/6/2025', 'dd/mm/yyyy'), readDate('2025-06-05', 'yyyy-mm-dd'), readDate('05-06-2025', 'dd-mm-yyyy')]).toEqual(Array(3).fill('2025-06-05'));
    expect([readDate('31/06/2025', 'dd/mm/yyyy'), readDate('2025-06-05', 'dd/mm/yyyy'), readDate('05/13/2025', 'dd/mm/yyyy'), readDate('', 'yyyy-mm-dd')]).toEqual(Array(4).fill(null));
  });
  test('quoted cells, a line break in one, blank rows and the byte order mark', () => {
    expect(cells('\uFEFFa;b\r\n\r\n"x;y";"say ""hi""\nthere"\n;;\nz;1', ';')).toEqual([{ row: 1, cells: ['a', 'b'] }, { row: 3, cells: ['x;y', 'say "hi"\nthere'] }, { row: 6, cells: ['z', '1'] }]);
  });
  test('its lines, and the rows that cannot be read by their number in the file', () => {
    expect(readFile(bytes('Date;Libellé;Montant\n05/06/2025;Virement reçu;1 000,00\n06/06/2025;Frais;1.5\n\n07/06/2025;;3\n08/06/2025;Rien;0,00\n'), profile)).toEqual({
      lines: [{ op_date: '2025-06-05', label: 'Virement reçu', ref: null, amount: '1000.00' }],
      bad: [{ row: 3, why: 'no amount that can be read' }, { row: 5, why: 'no label' }, { row: 6, why: 'its amount is zero' }],
    });
  });
  test('money out and in in two columns, windows-1252', () => {
    const two: Profile = { ...profile, encoding: 'windows-1252', col_amount: null, col_ref: 5, col_debit: 3, col_credit: 4 };
    const file = new Uint8Array([...'D;L;Out;In;R\n05/06/2025;Caf'].map((c) => c.charCodeAt(0)).concat([0xe9], [...';65,00;;R1\n06/06/2025;B;;1 200;\n07/06/2025;C;0,00;5;\n08/06/2025;D;1;2;\n09/06/2025;E;-3;;'].map((c) => c.charCodeAt(0)))).buffer;
    const read = readFile(file, two);
    expect(read.lines.map((l) => [l.label, l.amount, l.ref])).toEqual([['Café', '-65.00', 'R1'], ['B', '1200', null], ['C', '5', null], ['E', '3', null]]);
    expect(read.bad.map((b) => b.row)).toEqual([5]);
  });
});

test('F5.42 the steps stand where the balances put them, below zero too', () => {
  const step = (from: string, to: string, kind: Step['kind']): Step => ({ kind, label: null, amount: to as unknown as Amount, from: from as unknown as Amount, to: to as unknown as Amount });
  expect(heights([step('0.00', '50.00', 'books'), step('50.00', '100.00', 'statement'), step('0.00', '100.00', 'bank')])).toEqual([{ b: 0, h: 47 }, { b: 47, h: 47 }, { b: 0, h: 94 }]);
  expect(heights([step('0.00', '-50.00', 'books'), step('-50.00', '50.00', 'statement'), step('0.00', '50.00', 'bank')])).toEqual([{ b: 0, h: 47 }, { b: 0, h: 94 }, { b: 47, h: 47 }]);
  expect(heights([step('0.00', '0.00', 'books')])).toEqual([{ b: 0, h: 0.1 }]);
});
