// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { columns, rawAmount, rawDate, sample, type Profile, type Read } from '../../plugins/bank/reading';
import { headline as listed, synced, syncRows, ticked, waiting, yearly, type Grid } from '../../plugins/close/checklist';
import type { Amount, IsoDate } from '../format';
import { follow, under, type Account } from './chart';
import type { Core } from './core';
import { told, type Change } from './frame';
import { shelf } from './Journals';
import { drawing, headline } from './drawing';
import { nameOf, sum } from './Templates';

const amount = (s: string) => s as unknown as Amount;
const day = (s: string) => s as IsoDate;

describe('F1.15 Settings, as it is drawn', () => {
  const account = (number: string, parent: string | null = null): Account => ({ number, label: `A ${number}`, parent, active: true, needs_party: false, postable: true });
  const all = ['3455', '6111', '6141', '6147', '7111'].map((n) => account(n)).concat(account('34551', '3455'), account('34552', '3455')).sort((a, b) => (a.number < b.number ? -1 : 1));

  it('an account is found digit by digit, its group counted, its sub-accounts under it once it is open', () => {
    expect(under(all, '', '').map((r) => `${r.digit} ${r.label} ${r.count}`)).toEqual(['3 Current assets 3', '6 Expenses 3', '7 Income 1']);
    expect(under(all, '614', '6147').map((r) => r.digit)).toEqual(['1', '7']);
    expect(under(all, '345', '34').map((r) => r.path)).toEqual(['3455']);
    expect(under(all, '345', '34552').map((r) => [r.digit, r.deep])).toEqual([['5', false], ['1', true], ['2', true]]);
    expect(under([account('9911')], '99', '')[0]?.label).toBe('A 9911'); // no group by that name
  });
  it('a group with one way on goes on by itself', () => {
    expect([follow(all, '7'), follow(all, '6'), follow(all, '61'), follow(all, '3')]).toEqual(['7111', '61', '61', '3455']);
  });

  it('the books fill the shelf by what they hold, and never go over it', () => {
    const june = [['BQ', 30], ['VTE', 18], ['ACH', 15], ['OD', 5], ['CAI', 1], ['AN', 0]].map(([code, entries]) => ({ code: String(code), entries: Number(entries) }));
    expect(shelf(june).map((b) => b.width)).toEqual([174, 128, 117, 79, 64, 60]);
    const nine = Array.from({ length: 9 }, (_, n) => ({ code: `J${n}`, entries: 100 }));
    expect(shelf(nine).reduce((n, b) => n + b.width + 6, 70)).toBeLessThanOrEqual(729);
    expect(shelf([{ code: 'BQ', entries: 0 }])[0]?.width).toBe(60);
  });

  const code = (c: string, treatment: string, ...rates: [string, string][]) => ({ code: c, label: c, treatment, active: true, rates: rates.map(([rate, from]) => ({ rate, valid_from: day(from), label: '' })) });
  const codes: Core['codes'] = [code('EXPORT', 'export', ['0', '2020-01-01']), code('T10', 'taxable', ['10', '2020-01-01']), code('T20', 'taxable', ['20', '2020-01-01']), code('T7', 'taxable', ['10', '2026-01-01'], ['9', '2025-01-01'], ['8', '2024-01-01'], ['7', '2020-01-01']),
    code('T14', 'taxable', ['20', '2026-01-01'], ['18', '2025-01-01'], ['16', '2024-01-01'], ['14', '2020-01-01'])];
  it('C6.7 each rate goes from the year before the first change to what it becomes, today marked', () => {
    const d = drawing({ codes, as_of: day('2025-06-29') });
    expect(d.steps.map((s) => `${s.label}${s.now ? '*' : ''}`)).toEqual(['2023', '2024', '2025*', '2026']);
    expect(d.ticks.map((t) => t.rate)).toEqual(['20', '14', '10', '7']);
    expect(d.ends.map((e) => [e.rate, e.codes.map((c) => c.code)])).toEqual([['20', ['T20', 'T14']], ['10', ['T10', 'T7']]]);
    expect([d.paths[0]?.points[0]?.y, d.paths.find((p) => p.code.code === 'T7')?.points[0]?.y]).toEqual([44, 330]);
    expect(headline(d)).toBe('4 rates become 2 in 2026');
  });
  it('once nothing is to come it counts them; a change in the middle of a year has its month', () => {
    expect(headline(drawing({ codes, as_of: day('2027-02-01') }))).toBe('2 rates');
    const july = drawing({ codes: [code('T20', 'taxable', ['19', '2027-07-01'], ['20', '2020-01-01'])], as_of: day('2027-02-01') });
    expect(july.steps.map((s) => s.label)).toEqual(['2026', '07/2027']);
    const flat = drawing({ codes: [code('T20', 'taxable', ['20', '2020-01-01'])], as_of: day('2025-06-29') });
    expect([flat.steps.length, flat.paths[0]?.points[0]?.y, headline(flat)]).toEqual([2, 187, '1 rate']);
  });

  it('the block of a template says its account, and who it is', () => {
    const line = (over: object) => ({ side: 'D' as const, account_source: 'fixed' as const, account_no: '4411', account_param: null, allowed_prefix: null, amount_kind: 'ttc' as const, with_party: true, ...over });
    const bank = { code: 'BQ', label: 'Bank', kind: 'bank', account_no: '5141', active: true, system: false };
    expect([nameOf(line({}), bank), nameOf(line({ account_no: '3421' }), bank), nameOf(line({ account_no: '34552', with_party: false }), bank), nameOf(line({ account_source: 'param', allowed_prefix: '6', with_party: false }), bank), nameOf(line({ account_source: 'journal', account_no: null, with_party: false }), bank)])
      .toEqual(['4411, the supplier', '3421, the customer', '34552', '6…, chosen each time', '5141, the bank']);
    expect([sum([{ side: 'D', kind: 'ht' }, { side: 'D', kind: 'tva' }, { side: 'C', kind: 'ttc' }], 'D'), sum([{ side: 'C', kind: 'ttc' }], 'C')]).toEqual([120000, 120000]);
  });

  const change = (before: Change['before'], after: Change['after'], action = 'company_update'): Change => ({ id: 1, at: '2025-06-29T10:00:00Z', user: 'Ilyas Bouazza', action, object_type: 'company', object_id: '1', before, after });
  it('F1.31 a change says what moved, first what matters, amounts as amounts', () => {
    const first = told(change({ id: 1, name: 'My company', city: null, ice: null, email: null, capital: null, mode: 'demo' }, { id: 1, name: 'Sync', city: 'Agadir', ice: '1', email: 'a@b', capital: 100000, mode: 'live' }), true);
    expect(first).toEqual({ said: 'filled it in', rows: [{ field: 'Name', was: 'My company', is: 'Sync' }, { field: 'City', was: '', is: 'Agadir' }, { field: 'ICE', was: '', is: '1' }, { field: 'Capital', was: '', is: '100 000,00' }, { field: 'Email', was: '', is: 'a@b' }] });
    expect(told(change({ name: 'A' }, { name: 'B' }), false).said).toBe('changed B');
    expect(told(change(null, { label: 'Rent' }, 'checklist_item_set'), false)).toEqual({ said: 'added Rent', rows: [] });
  });
});

describe('F5.4 their file, as the bank writes it', () => {
  const p: Profile = { id: 1, account_no: '5141', name: 'CSV', delimiter: ';', encoding: 'utf-8', date_format: 'dd-mm-yyyy', decimal_sep: '.', header_rows: 1, col_date: 2, col_label: 1, col_ref: null, col_amount: null, col_debit: 3, col_credit: 4 };
  const line = (id: number, date: string, sum_: string, matched: boolean): Read => ({ id, account_no: '5141', date: day(date), label: `L${id}`, ref: null, amount: amount(sum_), matched });
  it('days and amounts are written back in its format, the columns in its order', () => {
    expect([rawDate(day('2025-06-23'), 'dd/mm/yyyy'), rawDate(day('2025-06-23'), 'yyyy-mm-dd'), rawAmount(amount('-65.00'), ','), rawAmount(amount('15120.00'), '.')]).toEqual(['23/06/2025', '2025-06-23', '-65,00', '15120.00']);
    expect(columns(p).map((c) => [c.name, c.raw(line(1, '2025-06-23', '-65.00', false))])).toEqual([['Label', 'L1'], ['Date', '23-06-2025'], ['Debit', '65.00'], ['Credit', '']]);
  });
  it('the lines that still wait for their entry are shown first, in the order of their days', () => {
    expect(sample([line(5, '2025-06-27', '1.00', true), line(4, '2025-06-25', '1.00', false), line(3, '2025-06-24', '1.00', false), line(2, '2025-06-21', '1.00', true)]).map((l) => l.id)).toEqual([3, 4, 5]);
  });
});

describe('F8.32 the checklist over the months', () => {
  const month = (n: number, status: string, over: boolean, checks: Record<string, boolean> | null) => ({ starts_on: day(`2025-0${n}-01`), status, over, checks });
  const grid: Grid = { year: { label: '2025', status: 'open' }, given: ['stock'], months: [month(1, 'closed', true, { cash: true }), month(2, 'open', true, { drafts: true, tva_filed: false, an_posted: true, cash: false }), month(3, 'open', false, null)] };
  const items = [{ code: 'cash', label: 'Cash', scope: 'month' as const, active: true }, { code: 'tax', label: 'Tax', scope: 'year' as const, active: true }];
  it('a closed month held, one that is over says what it misses, the others wait', () => {
    expect(grid.months.map((m) => synced(m, 'tva_filed'))).toEqual(['yes', 'no', 'open']);
    expect(grid.months.map((m) => ticked(m, 'cash'))).toEqual(['yes', 'no', 'open']);
    expect(grid.months.map((m) => ticked(m, 'rent'))).toEqual(['none', 'no', 'open']); // added since January closed
    expect([yearly(grid, 'stock'), yearly(grid, 'tax'), yearly({ ...grid, months: [month(1, 'closed', true, {})] }, 'tax')]).toEqual(['yes', 'open', 'no']);
    expect(syncRows(grid).map((r) => r.code)).toEqual(['drafts', 'bank_matched', 'tva_filed']);
  });
  it('its headline is the month to close', () => {
    expect([waiting(grid)?.starts_on, listed(grid, items)]).toEqual(['2025-02-01', 'February waits for 2 ticks']);
    expect(listed({ ...grid, months: [month(1, 'open', true, { drafts: true })] }, items)).toBe('January is ready to close');
    expect(listed({ ...grid, months: [month(1, 'open', false, null)] }, items)).toBe('Every month over is closed');
    expect(listed({ ...grid, months: [month(1, 'closed', true, {})] }, items)).toBe('2025 waits for 1 tick');
    expect(listed({ year: null, months: [], given: [] }, items)).toBe('No year yet');
  });
});
