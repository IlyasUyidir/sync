// F3.14, F3.17, C7.9, P8.7: the Journal on months the test writes, the books' read replaced by the test.
import { act } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, describe, expect, test, vi } from 'vitest';
import { parseJson } from '../api/client';
import type { IsoDate } from '../format';
import type { Session } from '../session/session';
import { amountArg, dateArg } from './JournalList';
import { JournalScreen, reasonLength } from './JournalScreen';
import type { Month } from './rows';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const books: { month: Month | undefined; reading: boolean; lines: unknown; entry: unknown; account: unknown; asked: Record<string, unknown> } =
  { month: undefined, reading: false, lines: undefined, entry: undefined, account: undefined, asked: {} };
vi.mock('../api/useRpc', () => ({
  useRpc: (_schema: string, name: string, args?: unknown) => {
    if (args !== undefined) books.asked[name] = args;
    if (args === null) return undefined;
    return name === 'journal_month' ? books.month : name === 'journal_lines' ? books.lines
      : name === 'account_month' ? books.account : books.entry;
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
      checkers: kind === 'draft' ? ['Ilyas Bouazza'] : null, reversed_by: null, reverses: r.reverses ?? null, reverses_id: r.reversesId ?? null, maker_id: null,
      draft_id: kind === 'draft' ? `id-${r.key}` : null, version: kind === 'draft' ? 1 : null, entry_id: kind === 'entry' ? r.id ?? i + 1 : null,
      reason: r.reason ?? null,
      lines: [{ account_no: '6131', account: 'Locations', label: null, tax_code: null, debit: `__A${debit}`, credit: '__A0.00' },
        { account_no: '5141', account: 'Banques', label: null, tax_code: null, debit: '__A0.00', credit: `__A${credit}` }],
    };
  });
  const m = { as_of: '2025-06-29', from: '2025-06-01', to: '2025-06-30', journals: [{ code: 'OD', label: 'General', count: rs.length }],
    count: rs.length, drafts: rs.filter((r) => r.kind === 'draft').length, debit: '__A0.00', credit: '__A0.00', balanced: true, rows: rs, others: [] };
  return parseJson(JSON.stringify(m).replace(/"__A(-?\d+\.\d\d)"/g, '$1')) as Month;
}

let cleanup: () => void = () => undefined;
afterEach(() => { cleanup(); Object.assign(books, { month: undefined, reading: false, lines: undefined, entry: undefined, account: undefined, asked: {} }); });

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

  const t6131 = (more: object = {}) => ({ account_no: '6131', account: 'Locations', from: '2025-06-01', to: '2025-06-30', opening: '300.00',
    opening_side: 'credit', debit: '180.00', credit: '80.00', closing: '200.00', closing_side: 'credit', count: 2, lines: [
      { key: 'l1', entry_id: 1, entry_key: 'A', ref: 'OD-0001', date: '2025-06-05', label: 'Rent', side: 'debit', amount: '180.00' },
      { key: 'l9', entry_id: 2, entry_key: 'B', ref: 'OD-0002', date: '2025-06-27', label: 'Back', side: 'credit', amount: '80.00' }], ...more });
  const sides = (el: Element) => [...el.querySelectorAll('.t-side')].map((s) => [...s.children].map((c) => c.textContent));

  const goBack = (el: Element) => act(async () => { el.querySelector<HTMLButtonElement>('.t-back')?.click(); });

  test('F3.6 the account of a line opens its T: the opening on its side, a movement opens its entry, Back shows the row again', async () => {
    const j = await open(month([{ key: 'A', number: 'OD-0001', day: 5 }, { key: 'B', number: 'OD-0002', day: 27 }]), aya);
    expect(j.panel()).toBe('OD-0002');
    books.account = t6131();
    await j.click('6131 Locations');
    expect(books.asked.account_month).toEqual({ account_no: '6131', on_date: '2025-06-27' });
    expect(sides(j.el)).toEqual([['05 OD-0001 180,00'], ['opening300,00', '27 OD-0002 80,00']]);
    expect(j.el.querySelector('.t-sum')?.textContent).toBe('June180,00June80,00');
    expect(j.el.querySelector('.t-close')?.textContent).toBe('Closing 200,00 credit');
    expect(j.el.querySelector('.t-more')).toBeNull();
    await goBack(j.el);
    expect([j.panel(), document.activeElement?.textContent]).toEqual(['OD-0002', '6131 Locations']);
    await j.click('6131 Locations');
    await j.click('05 OD-0001');
    expect([j.panel(), j.pressedDay(), j.el.querySelector('.t-body')]).toEqual(['OD-0001', '5', null]);
    // another row, then the first again: its panel, not the T left open on it
    await j.click('6131 Locations');
    expect(j.el.querySelector('.t-body')).not.toBeNull();
    await j.click('T27');
    await j.click('T5');
    expect([j.panel(), j.el.querySelector('.t-body')]).toEqual(['OD-0001', null]);
  });

  test('F3.6, P8.7 the T of a row the new books lost does not come back with it; nothing opens during a read', async () => {
    const both = [{ key: 'A', number: 'OD-0001', day: 5 }, { key: 'B', number: 'OD-0002', day: 27 }];
    const j = await open(month(both), aya);
    books.account = t6131();
    books.reading = true;
    await j.render();
    await j.click('6131 Locations');
    expect(j.el.querySelector('.t-body')).toBeNull();
    books.reading = false;
    await j.render();
    await j.click('6131 Locations');
    expect(j.el.querySelector('.t-body')).not.toBeNull();
    books.month = month(both.slice(0, 1));
    await j.render();
    expect(j.panel()).toBe('OD-0001');
    books.month = month(both);
    await j.render();
    expect([j.panel(), j.el.querySelector('.t-body')]).toEqual(['OD-0002', null]);
  });

  test('F3.6 the T closes once its row no longer holds the account, changed its date, or is the only one and gone', async () => {
    type M = Month['rows'][number];
    const draft = (change: (r: M) => void = () => undefined) => { const m = month([{ key: 'D', day: 5, kind: 'draft' }]); m.rows.forEach(change); return m; };
    for (const [why, next] of [
      ['another account', draft((r) => { r.lines = r.lines.map((l) => (l.account_no === '6131' ? { ...l, account_no: '6125' } : l)); })],
      ['another date', draft((r) => { r.date = '2025-06-06' as IsoDate; })],
      ['gone', { ...draft(), rows: [] }],
    ] as [string, Month][]) {
      const j = await open(draft(), aya);
      books.account = t6131();
      await j.click('6131 Locations');
      expect(j.el.querySelector('.t-body')).not.toBeNull();
      // a read under way: what shows stays as it was, together
      books.reading = true;
      await j.render();
      books.reading = false;
      books.month = next;
      await j.render();
      expect([why, j.el.querySelector('.t-body')]).toEqual([why, null]);
      books.month = draft();
      await j.render();
      expect([why, j.el.querySelector('.t-body'), j.el.querySelector('.sel-card') !== null]).toEqual([why, null, true]);
      cleanup();
    }
  });

  test('F3.6, F3.12 a T still awaited gives way to a newer choice: Reverse, Send back', async () => {
    for (const [ask, session, rows] of [
      ['Reverse', aya, [{ key: 'A', number: 'OD-0001', day: 5 }]],
      ['Send back', ilyas, [{ key: 'D', day: 5, kind: 'draft', status: 'submitted' }]]] as [string, Session, R[]][]) {
      const j = await open(month(rows), session);
      books.account = undefined;
      await j.click('6131 Locations');
      await j.click(ask);
      books.account = t6131();
      await j.render();
      expect([ask, j.el.querySelector('.t-body'), j.button('Cancel') !== undefined]).toEqual([ask, null, true]);
      cleanup();
    }
  });

  test('P9.9 Back returns to the line it left, of two on one account; a movement goes to the first', async () => {
    const m = month([{ key: 'A', number: 'OD-0001', day: 5 }]);
    const [d, c] = m.rows[0]?.lines ?? [];
    if (!d || !c || !m.rows[0]) throw new Error('no lines');
    m.rows[0].lines = [d, { ...d, debit: c.credit }, c];
    const j = await open(m, aya);
    books.account = t6131();
    const accounts = () => [...j.el.querySelectorAll<HTMLButtonElement>('button.line-name')];
    for (const i of [0, 1]) {
      await act(async () => { accounts()[i]?.click(); });
      expect(j.el.querySelector('.t-back')?.getAttribute('aria-label')).toBe('Back to OD-0001');
      await goBack(j.el);
      expect(accounts().findIndex((b) => b === document.activeElement)).toBe(i);
    }
    await act(async () => { accounts()[1]?.click(); });
    await j.click('05 OD-0001');
    expect(accounts().findIndex((b) => b === document.activeElement)).toBe(0);
  });

  test('F3.6 a month of more movements than the T holds says so, and opens the List on that account and month', async () => {
    books.lines = { next: null, lines: [] };
    const j = await open(month([{ key: 'A', number: 'OD-0001', day: 5 }]), aya);
    books.account = t6131({ count: 230 });
    await j.click('6131 Locations');
    expect(j.button('First 2')?.textContent).toBe('First 2 of 230: all in the List');
    await j.click('First 2');
    expect(books.asked.journal_lines).toMatchObject({ journal: null, date_from: '2025-06-01', date_to: '2025-06-30', account: '6131' });
    expect(j.button('List')?.getAttribute('aria-pressed')).toBe('true');
  });

  test('F3.6, F3.12 opening a T closes the reason or the mirror the panel asked for; the mirror\'s own lines open nothing', async () => {
    const j = await open(month([{ key: 'A', number: 'OD-0001', day: 5 }]), aya);
    await j.click('Reverse');
    expect(j.el.querySelectorAll('.mirror button')).toHaveLength(0);
    books.account = t6131();
    await j.click('6131 Locations');
    await goBack(j.el);
    expect(j.el.querySelector('.mirror')).toBeNull();
    cleanup();
    const s = await open(month([{ key: 'D', day: 5, kind: 'draft', status: 'submitted' }]));
    await s.click('Send back');
    await s.type('Wrong date');
    books.account = t6131();
    await s.click('6131 Locations');
    await goBack(s.el);
    expect(s.el.querySelector('textarea')).toBeNull();
    await s.click('Send back');
    expect(s.el.querySelector('textarea')?.value).toBe('');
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

  const line = (n: number) => ({ key: `l${n}`, entry_id: 44, entry_key: 'e44', ref: `OD-000${n}`, journal: 'OD', date: '2025-06-27', label: 'Rent',
    piece_ref: 'P-1', account_no: '6131', account: 'Locations', party: null, line_label: null, debit: '100.00', credit: '0', reversed: false });
  const typeIn = (el: Element, label: string, v: string) => act(async () => {
    const id = [...el.querySelectorAll('label')].find((l) => l.textContent === label)?.htmlFor ?? '';
    const input = el.querySelector<HTMLInputElement>(`[id="${id}"]`);
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set?.call(input, v);
    input?.dispatchEvent(new Event('input', { bubbles: true }));
  });
  const wait = () => act(async () => { await new Promise((r) => setTimeout(r, 350)); });
  const listed = (el: Element) => [el.querySelectorAll('button.lrow').length, el.querySelector('.lempty')?.textContent ?? null, el.querySelector('.lfoot') !== null];

  test('F3.22 from the first key the list shows no line of other filters than those typed, and says at once what cannot be read', async () => {
    books.lines = { next: 'k', lines: [line(1)] };
    const j = await open(month([{ key: 'OD-0001', day: 27 }]), aya);
    await j.click('List');
    expect(listed(j.el)).toEqual([1, null, true]);
    await typeIn(j.el, 'From', '31/06/2025');
    expect(listed(j.el)).toEqual([0, 'One of the filters is not a date or an amount.', false]);
    await typeIn(j.el, 'From', '01/06/2025');
    expect(listed(j.el)).toEqual([1, null, true]);
    await typeIn(j.el, 'to', '9000');
    expect(listed(j.el)).toEqual([0, null, false]);
    await wait();
    expect(listed(j.el)).toEqual([1, null, true]);
    // another journal tab is another filter too
    await j.click('General');
    expect(listed(j.el)).toEqual([0, null, false]);
  });

  test('F3.22 Month and back keeps the page while the filters are the same, and no longer', async () => {
    books.lines = { next: 'k2', lines: [line(1)] };
    const j = await open(month([{ key: 'OD-0001', day: 27 }]), aya);
    const after = () => (books.asked.journal_lines as { after: string | null }).after;
    await j.click('List');
    await j.click('Next 50');
    await j.click('Month');
    await j.click('List');
    expect(after()).toBe('k2');
    await j.click('First page');
    expect(after()).toBeNull();
    await j.click('Next 50');
    await j.click('Month');
    await j.click('General');
    await j.click('List');
    expect(after()).toBeNull();
  });

  test('P9.9 after Next 50 the focus is on the first line of the new page; typing a filter never loses it', async () => {
    books.lines = { next: 'k2', lines: [line(1)] };
    const j = await open(month([{ key: 'OD-0001', day: 27 }]), aya);
    await j.click('List');
    expect(document.activeElement).toBe(document.body);
    books.lines = undefined;
    await j.click('Next 50');
    books.lines = { next: null, lines: [line(2), line(3)] };
    await j.render();
    expect([document.activeElement?.className, document.activeElement?.textContent?.includes('OD-0002')]).toEqual(['lrow', true]);
    const party = j.el.querySelector<HTMLInputElement>('input[placeholder="Name"]');
    await act(async () => { party?.focus(); });
    await typeIn(j.el, 'Party', 'a');
    await typeIn(j.el, 'Party', '');
    expect([listed(j.el)[0], document.activeElement === party]).toEqual([2, true]);
  });

  test('P8.7 while the books are read again, Back, Month and List, and the pages do nothing', async () => {
    books.lines = { next: 'k2', lines: [line(1)] };
    const j = await open(month([{ key: 'A', number: 'OD-0001', day: 5 }]), aya);
    const pressed = (v: string) => j.button(v)?.getAttribute('aria-pressed');
    books.account = t6131();
    await j.click('6131 Locations');
    books.reading = true;
    await j.render();
    await goBack(j.el);
    await j.click('List');
    expect([j.el.querySelector('.t-body') !== null, pressed('List')]).toEqual([true, 'false']);
    books.reading = false;
    await j.render();
    await j.click('List');
    books.reading = true;
    await j.render();
    await j.click('Next 50');
    await j.click('Month');
    expect([(books.asked.journal_lines as { after: string | null }).after, pressed('List')]).toEqual([null, 'true']);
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
