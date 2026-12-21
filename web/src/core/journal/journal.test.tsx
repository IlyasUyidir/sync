// F3.14, F3.17, C7.9, P8.7: the Journal on months the test writes, the books' read replaced by the test.
import { act } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, describe, expect, test, vi } from 'vitest';
import { parseJson } from '../api/client';
import type { IsoDate } from '../format';
import type { Session } from '../session/session';
import { amountArg, dateArg } from './JournalList';
import { JournalScreen, reasonLength, type Month } from './JournalScreen';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const books: { month: Month | undefined; reading: boolean; lines: unknown; entry: unknown; asked: Record<string, unknown> } =
  { month: undefined, reading: false, lines: undefined, entry: undefined, asked: {} };
vi.mock('../api/useRpc', () => ({
  useRpc: (_schema: string, name: string, args?: unknown) => {
    if (args !== undefined) books.asked[name] = args;
    if (args === null) return undefined;
    return name === 'journal_month' ? books.month : name === 'journal_lines' ? books.lines : books.entry;
  },
  useReading: () => books.reading,
}));

const ilyas: Session = { userId: 'u1', fullName: 'Ilyas Bouazza', role: 'finance_manager', today: '2025-06-29' as IsoDate, demo: true };
const aya: Session = { userId: 'u2', fullName: 'Aya Baha', role: 'accountant', today: '2025-06-29' as IsoDate, demo: true };

type R = { key: string; day: number; kind?: 'entry' | 'draft'; debit?: string; credit?: string; label?: string; status?: string;
  reason?: string; reverses?: string; id?: number; reversesId?: number; number?: string };

/** A month as the API client reads it: amounts keep the text the database wrote. */
function month(rows: R[]): Month {
  const rs = rows.map((r, i) => {
    const [debit = '100.00', credit = debit] = [r.debit, r.credit];
    const kind = r.kind ?? 'entry';
    return {
      key: r.key, kind, journal: 'OD', date: `2025-06-${String(r.day).padStart(2, '0')}`, number: kind === 'entry' ? r.number ?? r.key : null,
      piece_ref: kind === 'draft' ? r.key : null, label: r.label ?? r.key, party: null, status: r.status ?? (kind === 'entry' ? 'validated' : 'draft'),
      receipt: false, document: null, debit: `__A${debit}`, credit: `__A${credit}`, balanced: debit === credit,
      amount: `__A${Number(debit) > Number(credit) ? debit : credit}`, difference: `__A${(Number(debit) - Number(credit)).toFixed(2)}`,
      maker: 'Aya Baha', checker: kind === 'entry' ? 'Ilyas Bouazza' : null, validated_at: null,
      checkers: kind === 'draft' ? ['Ilyas Bouazza'] : null, reversed_by: null, reverses: r.reverses ?? null, reverses_id: r.reversesId ?? null,
      draft_id: kind === 'draft' ? `id-${r.key}` : null, version: kind === 'draft' ? 1 : null, entry_id: kind === 'entry' ? r.id ?? i + 1 : null,
      reason: r.reason ?? null,
      lines: [{ account_no: '6131', account: 'Locations', label: null, tax_code: null, debit: `__A${debit}`, credit: '__A0.00' },
        { account_no: '5141', account: 'Banques', label: null, tax_code: null, debit: '__A0.00', credit: `__A${credit}` }],
    };
  });
  const m = { as_of: '2025-06-29', from: '2025-06-01', to: '2025-06-30', journals: [{ code: 'OD', label: 'General', count: rs.length }],
    count: rs.length, drafts: rs.filter((r) => r.kind === 'draft').length, debit: '__A0.00', credit: '__A0.00', balanced: true, rows: rs };
  return parseJson(JSON.stringify(m).replace(/"__A(-?\d+\.\d\d)"/g, '$1')) as Month;
}

let cleanup: () => void = () => undefined;
afterEach(() => { cleanup(); Object.assign(books, { month: undefined, reading: false, lines: undefined, entry: undefined, asked: {} }); });

async function open(m: Month, session: Session = ilyas) {
  books.month = m;
  const el = document.createElement('div');
  document.body.append(el);
  const root = createRoot(el);
  const render = async () => { await act(async () => { root.render(<JournalScreen session={session} />); }); };
  await render();
  cleanup = () => { act(() => { root.unmount(); }); el.remove(); };
  const button = (name: string) => [...el.querySelectorAll('button')].find((b) => b.textContent?.startsWith(name));
  return {
    el, render,
    click: async (name: string) => { await act(async () => { button(name)?.click(); }); },
    button,
    type: async (text: string) => {
      const t = el.querySelector('textarea');
      if (!t) throw new Error('no reason field');
      const set = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')?.set;
      await act(async () => { set?.call(t, text); t.dispatchEvent(new Event('input', { bubbles: true })); });
    },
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

  test('F3.9 the reason counts as core.draft_reject counts it: without the spaces around it, one per character', () => {
    expect(reasonLength('  Wrong account  ')).toBe(13);
    expect(reasonLength('\nabc\n')).toBe(5);
    expect(reasonLength('TVA à 20 %')).toBe(10);
    expect(reasonLength('🙂'.repeat(10))).toBe(10);
  });

  test('F3.9 Send back opens a field for the reason, and sends nothing before it holds 10 characters', async () => {
    const j = await open(month([{ key: 'D-1', day: 24, kind: 'draft', status: 'submitted' }]));
    const actions = () => [...j.el.querySelectorAll('aside .sel-actions button')].map((b) => b.textContent);
    await j.click('Send back');
    expect(actions()).toEqual(['Cancel', 'Send back']);
    expect(j.el.querySelector('label[for="reason"]')?.textContent).toBe('Why it goes back');
    await j.type('  No VAT   ');
    expect(j.el.querySelector('.reason-hint')?.textContent).toBe('4 more characters');
    expect(j.button('Send back')?.disabled).toBe(true);
    await j.type('VAT is 71,70');
    expect(j.el.querySelector('.reason-hint')).toBeNull();
    expect(j.button('Send back')?.disabled).toBe(false);
    await j.click('Cancel');
    expect([j.el.querySelector('textarea'), actions()]).toEqual([null, ['Send back', 'Validate']]);
  });

  test('F3.18 a draft sent back shows its reason', async () => {
    const j = await open(month([{ key: 'D-1', day: 24, kind: 'draft', status: 'rejected', reason: 'Wrong account used' }]), aya);
    expect(j.el.querySelector('.sent-back')?.textContent).toBe('Sent backWrong account used');
    expect(j.el.querySelector('.sel-meta .sent')?.textContent).toBe('sent back');
  });

  test('F3.12 Reverse shows the mirror lines before anything is written; a waiting reversal takes its place', async () => {
    const j = await open(month([{ key: 'OD-0001', day: 5, debit: '120.00' }]), aya);
    await j.click('Reverse');
    const mirror = [...j.el.querySelectorAll('.mirror .line')].map((l) => l.textContent);
    expect(mirror).toEqual(['5141 Banques120,00', '6131 Locations120,00']);
    expect(j.el.querySelector('.mirror-head')?.textContent).toBe('Reversal of OD-000129/06/2025');
    expect(j.el.querySelector('.mirror .line .line-amt')?.textContent).toBe('120,00');
    await j.click('Cancel');
    expect(j.el.querySelector('.mirror')).toBeNull();
    const w = await open(month([{ key: 'OD-0001', day: 27, id: 44 },
      { key: 'R-1', day: 29, kind: 'draft', status: 'submitted', reverses: 'OD-0001', reversesId: 44 }]), aya);
    await w.click('OD-0001');
    expect([w.button('Reverse'), w.el.querySelector('aside .reversed-by')?.textContent]).toEqual([undefined, 'reversal waiting']);
  });

  test('F3.12, F3.18 the finance manager neither reverses nor sends back an entry; the accountant neither validates nor sends back', async () => {
    const fm = await open(month([{ key: 'OD-0001', day: 5 }]));
    expect([fm.button('Reverse'), fm.button('Send back')]).toEqual([undefined, undefined]);
    const acc = await open(month([{ key: 'D-1', day: 24, kind: 'draft', status: 'submitted' }]), aya);
    expect(acc.el.querySelectorAll('aside .sel-actions button')).toHaveLength(0);
  });

  test('C8.22, F3.12 refs repeat each fiscal year: a reversal waits for the entry of its id, not for another of the same ref', async () => {
    // entry 44 of 2025 (out of this month) is being reversed; entry 45 of this year has the same ref
    const j = await open(month([{ key: 'e45', number: 'OD-0001', day: 27, id: 45 },
      { key: 'R-1', day: 29, kind: 'draft', status: 'submitted', reverses: 'OD-0001', reversesId: 44 }]), aya);
    await j.click('OD-0001');
    expect([j.el.querySelector('aside .reversed-by'), j.button('Reverse')?.textContent]).toEqual([null, 'Reverse']);
  });

  test('F3.12 an open mirror closes once the books show the entry\'s reversal waiting (another session, a lost answer)', async () => {
    const j = await open(month([{ key: 'OD-0001', day: 27, id: 44 }]), aya);
    await j.click('Reverse');
    expect(j.el.querySelector('.mirror')).not.toBeNull();
    books.month = month([{ key: 'OD-0001', day: 27, id: 44 },
      { key: 'R-1', day: 29, kind: 'draft', status: 'draft', reverses: 'OD-0001', reversesId: 44 }]);
    await j.render();
    await j.click('OD-0001');
    const actions = [...j.el.querySelectorAll('aside .sel-actions > *')].map((b) => b.textContent);
    expect([j.el.querySelector('.mirror'), actions]).toEqual([null, ['reversal waiting']]);
  });

  test('F3.21 an amount as typed reaches the database as text, or not at all', () => {
    expect([amountArg('1 200,50'), amountArg('480'), amountArg('0.5'), amountArg('\u202f2\u202f880,00')]).toEqual(['1200.50', '480', '0.5', '2880.00']);
    expect([amountArg(''), amountArg('  '), amountArg('12,345'), amountArg('1e3'), amountArg('-5')]).toEqual([null, null, undefined, undefined, undefined]);
  });

  test('G3.1 a date is typed as dd/mm/yyyy, and is one only if a calendar has it', () => {
    expect([dateArg('12/06/2025'), dateArg(' 29/02/2024 '), dateArg('')]).toEqual(['2025-06-12', '2024-02-29', null]);
    expect(['31/06/2025', '29/02/2025', '06/31/2025', '12/06/25', '12/06', '2025-06-12', '01/01/0000'].map(dateArg)).toEqual(Array(7).fill(undefined));
  });

  test('F3.22 on untouched filters a next page stays, though the screen renders again', async () => {
    books.lines = { next: '2025-06-01.1.2', lines: [] };
    const j = await open(month([{ key: 'OD-0001', day: 27 }]), aya);
    await j.click('List');
    await j.click('Next 50');
    const after = () => (books.asked.journal_lines as { after: string | null }).after;
    expect(after()).toBe('2025-06-01.1.2');
    await j.render();
    await act(async () => { await new Promise((r) => setTimeout(r, 350)); });
    await j.render();
    expect(after()).toBe('2025-06-01.1.2');
  });

  test('F1.12, F3.22 an amount shows as it was read; a date or an amount that is not one is marked, and nothing is asked', async () => {
    books.lines = { next: null, lines: [] };
    const j = await open(month([{ key: 'OD-0001', day: 27 }]), aya);
    await j.click('List');
    const field = (label: string) => {
      const id = [...j.el.querySelectorAll('label')].find((l) => l.textContent === label)?.htmlFor;
      return j.el.querySelector<HTMLInputElement>(`[id="${id ?? ''}"]`);
    };
    const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
    const type = async (label: string, v: string) => {
      await act(async () => { set?.call(field(label), v); field(label)?.dispatchEvent(new Event('input', { bubbles: true })); });
      await act(async () => { await new Promise((r) => setTimeout(r, 350)); });
      const hint = field(label)?.getAttribute('aria-describedby');
      return [field(label)?.getAttribute('aria-invalid'), hint ? j.el.querySelector(`[id="${hint}"]`)?.textContent : null];
    };
    const asked = () => books.asked.journal_lines as { amount_to: string | null; date_from: string | null } | null;
    expect([field('From')?.value, field('To')?.value]).toEqual(['01/06/2025', '30/06/2025']);
    expect(await type('to', '1200,5')).toEqual(['false', '1 200,50']);
    expect(asked()?.amount_to).toBe('1200.5');
    expect(await type('to', '2,700')).toEqual(['true', 'As 2 700,00']);
    expect([asked(), j.el.querySelector('.lempty')?.textContent]).toEqual([null, 'One of the filters is not a date or an amount.']);
    expect(await type('to', '')).toEqual(['false', null]);
    expect(asked()?.amount_to).toBeNull();
    expect(await type('From', '31/06/2025')).toEqual(['true', 'As 29/06/2025']);
    expect(asked()).toBeNull();
    await type('From', '12/06/2025');
    expect(asked()?.date_from).toBe('2025-06-12');
  });

  test('F3.22 List shows the lines; the filters reach the database once typing pauses; a line opens its entry', async () => {
    const m = month([{ key: 'OD-0001', day: 27, id: 44 }]);
    books.lines = { next: null, lines: [{ key: 'l1', entry_id: 44, entry_key: 'e44', ref: 'OD-0001', journal: 'OD', date: '2025-06-27',
      label: 'Rent', piece_ref: 'P-1', account_no: '6131', account: 'Locations', party: null, line_label: null, debit: '100.00',
      credit: '0', reversed: false }] };
    const j = await open(m, aya);
    await j.click('List');
    expect([...j.el.querySelectorAll('section[aria-label="Lines"] button.lrow')].map((b) => b.textContent)).toEqual(['27/06/2025OD-00016131 LocationsRent100,00']);
    expect(books.asked.journal_lines).toEqual({ journal: null, date_from: '2025-06-01', date_to: '2025-06-30', account: null, party: null,
      status: null, amount_from: null, amount_to: null, search: null, after: null });
    const account = j.el.querySelector<HTMLInputElement>('input[placeholder="61 or 6111"]');
    const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
    await act(async () => { set?.call(account, '61'); account?.dispatchEvent(new Event('input', { bubbles: true })); });
    expect((books.asked.journal_lines as { account: string | null }).account).toBeNull();
    await act(async () => { await new Promise((r) => setTimeout(r, 350)); });
    expect((books.asked.journal_lines as { account: string | null }).account).toBe('61');
    books.entry = { ...m.rows[0], key: 'e44' };
    await j.click('27/06/2025');
    expect(books.asked.journal_entry).toEqual({ entry_id: 44 });
    expect(j.el.querySelector('aside .sel-meta span')?.textContent).toBe('OD-0001');
    expect(j.button('Reverse')?.textContent).toBe('Reverse');
  });
});
