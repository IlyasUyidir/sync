// F3.14, F3.17, C7.9, P8.7: the Journal on months the test writes, the books' read replaced by the test.
import { act } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, describe, expect, test, vi } from 'vitest';
import { parseJson } from '../api/client';
import type { IsoDate } from '../format';
import type { Session } from '../session/session';
import { JournalScreen, type Month } from './JournalScreen';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const books: { month: Month | undefined; reading: boolean } = { month: undefined, reading: false };
vi.mock('../api/useRpc', () => ({ useRpc: () => books.month, useReading: () => books.reading }));

const ilyas: Session = { userId: 'u1', fullName: 'Ilyas Bouazza', role: 'finance_manager', today: '2025-06-29' as IsoDate, demo: true };

type R = { key: string; day: number; kind?: 'entry' | 'draft'; debit?: string; credit?: string; label?: string };

/** A month as the API client reads it: amounts keep the text the database wrote. */
function month(rows: R[]): Month {
  const rs = rows.map((r) => {
    const [debit = '100.00', credit = debit] = [r.debit, r.credit];
    const kind = r.kind ?? 'entry';
    return {
      key: r.key, kind, journal: 'OD', date: `2025-06-${String(r.day).padStart(2, '0')}`, number: kind === 'entry' ? r.key : null,
      piece_ref: kind === 'draft' ? r.key : null, label: r.label ?? r.key, party: null, status: kind === 'entry' ? 'validated' : 'draft',
      receipt: false, document: null, debit: `__A${debit}`, credit: `__A${credit}`, balanced: debit === credit,
      amount: `__A${Number(debit) > Number(credit) ? debit : credit}`, difference: `__A${(Number(debit) - Number(credit)).toFixed(2)}`,
      maker: 'Aya Baha', checker: kind === 'entry' ? 'Ilyas Bouazza' : null, validated_at: null,
      checkers: kind === 'draft' ? ['Ilyas Bouazza'] : null, reversed_by: null, reverses: null, draft_id: null, version: null,
      lines: [{ account_no: '6131', account: 'Locations', label: null, tax_code: null, debit: `__A${debit}`, credit: '__A0.00' },
        { account_no: '5141', account: 'Banques', label: null, tax_code: null, debit: '__A0.00', credit: `__A${credit}` }],
    };
  });
  const m = { as_of: '2025-06-29', from: '2025-06-01', to: '2025-06-30', journals: [{ code: 'OD', label: 'General', count: rs.length }],
    count: rs.length, drafts: rs.filter((r) => r.kind === 'draft').length, debit: '__A0.00', credit: '__A0.00', balanced: true, rows: rs };
  return parseJson(JSON.stringify(m).replace(/"__A(-?\d+\.\d\d)"/g, '$1')) as Month;
}

let cleanup: () => void = () => undefined;
afterEach(() => { cleanup(); books.month = undefined; books.reading = false; });

async function open(m: Month) {
  books.month = m;
  const el = document.createElement('div');
  document.body.append(el);
  const root = createRoot(el);
  const render = async () => { await act(async () => { root.render(<JournalScreen session={ilyas} />); }); };
  await render();
  cleanup = () => { act(() => { root.unmount(); }); el.remove(); };
  const button = (name: string) => [...el.querySelectorAll('button')].find((b) => b.textContent?.startsWith(name));
  return {
    el, render,
    click: async (name: string) => { await act(async () => { button(name)?.click(); }); },
    panel: () => el.querySelector('aside .sel-meta span')?.textContent,
    pressedDay: () => el.querySelector('.strip-day[aria-pressed="true"] .strip-d')?.textContent,
  };
}

describe('Journal', () => {
  test('C7.9, F3.14 an unbalanced draft is listed and drawn by its larger side, and its panel shows the difference', async () => {
    const j = await open(month([{ key: 'D-1', day: 10, kind: 'draft', debit: '0.00', credit: '90.00' }]));
    expect(j.el.querySelector('.item-amt')?.textContent).toBe('90,00');
    expect(j.el.querySelector('.bar')?.getAttribute('style')).toContain('--h: 8px');
    expect(j.el.querySelector('.difference')?.textContent).toBe('Difference −90,00');
    expect(j.el.querySelector('.line-mark')).toBeNull();
  });

  test('P8.7, F3.17 nothing is picked while the books are read again; a picked row they no longer hold gives way to its day\'s first row', async () => {
    const j = await open(month([{ key: 'A', day: 24, kind: 'draft' }, { key: 'B', day: 24 }, { key: 'C', day: 26, kind: 'draft' }]));
    expect(j.panel()).toBe('C');
    await j.click('T24');
    expect([j.pressedDay(), j.panel()]).toEqual(['24', 'A']);
    books.reading = true;
    await j.click('General');
    await j.click('B');
    expect(j.panel()).toBe('A');
    // A is discarded meanwhile: the new books show B, the first row left on 24, and 24 stays the day
    books.reading = false;
    books.month = month([{ key: 'B', day: 24 }, { key: 'C', day: 26, kind: 'draft' }]);
    await j.render();
    expect([j.pressedDay(), j.panel()]).toEqual(['24', 'B']);
    // nothing left on 24: the opening row, and its day
    books.month = month([{ key: 'C', day: 26, kind: 'draft' }]);
    await j.render();
    expect([j.pressedDay(), j.panel()]).toEqual(['26', 'C']);
  });
});
