// P9.6, C8.2, P8.7, F1.5, F1.13: Home's stamp against a fake server, answers held and released by the test.
import { act } from 'react';
import { createRoot } from 'react-dom/client';
import { createMemoryRouter, RouterProvider } from 'react-router';
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest';
import { setToken } from '../../core/api/client';
import { invalidate, onBooksChanged, reread } from '../../core/api/useRpc';
import type { IsoDate } from '../../core/format';
import { Failed } from '../../core/Pages';
import type { Session } from '../../core/session/session';
import { HomeScreen } from './HomeScreen';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const ilyas: Session = { userId: 'u1', fullName: 'Ilyas Bouazza', role: 'finance_manager', today: '2025-06-29' as IsoDate, demo: true };
const ECR_10 = { code: 'P0001', message: 'Wrong state for this action (e.g. already validated)', hint: 'SYNC-ECR-10', details: null };

type Answer = { status: number; body: string } | 'unreachable';
/** An amount as the database writes it: a JSON number with its decimals. */
const A = (s: string) => `__A${s}`;
const json = (v: unknown): Answer => ({ status: 200, body: JSON.stringify(v).replace(/"__A(-?\d+\.\d\d)"/g, '$1') });
const refused = (e: object): Answer => ({ status: 400, body: JSON.stringify(e) });

function held() {
  let give: (a: Answer) => void = () => undefined;
  const answer = new Promise<Answer>((resolve) => { give = resolve; });
  return { answer, give };
}

const row = (id: string, version: number, amount: string) => ({
  draft_id: id, version, status: 'submitted', piece_ref: id.toUpperCase(), label: `Label ${id}`, amount: A(amount),
  document: true, invoice_id: null, maker_name: 'Aya Baha',
});
function board(rows: ReturnType<typeof row>[], total: string) {
  return json({
    as_of: '2025-06-29',
    drafts: { count: rows.length, total: A(total), makers: rows.length ? ['Aya Baha'] : [], in_period: 0, rows },
    bank: { statement: A('1.00'), ledger: A('1.00'), gap: A('0.00'), open: 0, rows: [] },
    inbox: { count: 0, rows: [] },
    late: { count: 0, total: A('0.00'), customers: 0, max_days: null, rows: [] },
    close: null, tva: null, latest: [],
  });
}
const kpis = (cash: string) => json({ cash: A(cash) });
const weeks = (end: string) => json([{ last_day: '2025-07-26', ending_cash: A(end) }]);

/** Answers queued per function; every call recorded with its arguments. */
function server() {
  const queues: Record<string, (Answer | Promise<Answer>)[]> = {};
  const calls: { fn: string; args: Record<string, unknown> }[] = [];
  vi.stubGlobal('fetch', async (url: string, init: RequestInit) => {
    const fn = url.split('/').at(-1) ?? '';
    calls.push({ fn, args: JSON.parse(String(init.body)) as Record<string, unknown> });
    const a = await (queues[fn]?.shift() ?? refused({ code: 'PGRST202', message: `no answer for ${fn}`, hint: null }));
    if (a === 'unreachable') throw new TypeError('Failed to fetch');
    return new Response(a.body, { status: a.status });
  });
  return {
    calls,
    approvals: () => calls.filter((c) => c.fn === 'draft_approve').map((c) => `${String(c.args.id)}/${String(c.args.version)}`),
    on: (fn: string, ...answers: (Answer | Promise<Answer>)[]) => { (queues[fn] ??= []).push(...answers); },
    /** the three reads of Home, once */
    home: (b: Answer | Promise<Answer>, k: Answer | Promise<Answer>, w: Answer | Promise<Answer>) => {
      (queues.board ??= []).push(b);
      (queues.kpis ??= []).push(k);
      (queues.cash_projection ??= []).push(w);
    },
  };
}

const flush = () => act(async () => { for (let i = 0; i < 10; i++) await new Promise((r) => setTimeout(r, 0)); });

async function open() {
  const router = createMemoryRouter([
    { path: '/home', element: <HomeScreen session={ilyas} />, errorElement: <Failed /> },
    { path: '/journal', element: <p>Journal</p> },
  ], { initialEntries: ['/home'] });
  const el = document.createElement('div');
  document.body.append(el);
  const root = createRoot(el);
  await act(async () => { root.render(<RouterProvider router={router} />); });
  await flush();
  const card = () => el.querySelector('.tcard');
  return {
    el, router,
    card,
    metric: () => card()?.querySelector('.tcard-metric')?.textContent,
    validate: () => el.querySelector<HTMLButtonElement>('section[aria-label="Drafts"] button.act'),
    alert: () => el.querySelector('[role="alert"]')?.textContent ?? null,
    moved: () => [card()?.classList.contains('flip'), el.querySelector('.tcard-node')?.classList.contains('snapq')],
    click: async () => { await act(async () => { el.querySelector<HTMLButtonElement>('section[aria-label="Drafts"] button.act')?.click(); }); await flush(); },
    go: async (to: string) => { await act(async () => { await router.navigate(to); }); await flush(); },
    close: () => { act(() => { root.unmount(); }); el.remove(); },
  };
}

/** For a test whose board read fails on purpose: React logs the error the route catches; the log is expected. */
const quiet = () => { vi.spyOn(console, 'error').mockImplementation(() => undefined); };

let close: (() => void) | undefined;
beforeEach(() => { setToken(null); setToken('token'); invalidate(); });
afterEach(() => { close?.(); close = undefined; vi.unstubAllGlobals(); vi.restoreAllMocks(); });

describe('Home stamp', () => {
  test('P9.6 a success of one batch never plays on the refusal of the next', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00')], '6360.00'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    // Validate 1: accepted, but B and C arrived meanwhile: the card stays open, nothing moves
    s.on('draft_approve', json(41));
    s.home(board([row('b', 2, '430.20'), row('c', 1, '100.00')], '530.20'), kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(h.metric()).toBe('2');
    expect(h.moved()).toEqual([false, false]);
    // Validate 2: B accepted, C refused; the queue is empty after, but the batch was refused
    s.on('draft_approve', json(41), refused(ECR_10));
    s.home(board([], '0.00'), kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(s.approvals()).toEqual(['a/3', 'b/2', 'c/1']);
    expect(h.metric()).toBe('Done');
    expect(h.alert()).toBe('Wrong state for this action (e.g. already validated)SYNC-ECR-10');
    expect(h.moved()).toEqual([false, false]);
  });

  test('P8.7 Validate stays busy until the new board shows: a second click cannot act on the board read before', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00'), row('b', 2, '430.20')], '6790.20'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    const next = held();
    s.on('draft_approve', json(41), json(41));
    s.home(next.answer, kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(s.approvals()).toEqual(['a/3', 'b/2']);
    expect(h.validate()?.disabled).toBe(true);
    await h.click();
    expect(s.approvals()).toEqual(['a/3', 'b/2']);
    await act(async () => { next.give(board([], '0.00') as { status: number; body: string }); });
    await flush();
    expect(h.metric()).toBe('Done');
    expect(h.moved()).toEqual([true, true]);
    expect(h.alert()).toBeNull();
    // shown once: coming back to Home does not play it again
    await h.go('/journal');
    await h.go('/home');
    expect(h.moved()).toEqual([false, false]);
  });

  test('C8.6 F9.3 a refusal on the first draft (nothing accepted) still reads the board again, without approving more', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00'), row('b', 2, '430.20')], '6790.20'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('draft_approve', refused(ECR_10));
    s.home(board([row('b', 2, '430.20')], '430.20'), kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(s.approvals()).toEqual(['a/3']);
    expect(h.metric()).toBe('1');
    expect(h.el.querySelector('section[aria-label="Drafts"]')?.textContent).toContain('430,20 ≠ 0,00');
    expect(h.alert()).toBe('Wrong state for this action (e.g. already validated)SYNC-ECR-10');
  });

  test('P8.3 the cash tile never shows today\'s cash of the new read beside the week\'s end of the old', async () => {
    const s = server();
    s.home(board([row('a', 3, '430.20')], '430.20'), kpis('115352.60'), weeks('130112.60'));
    const h = await open();
    close = h.close;
    const projection = held();
    s.on('draft_approve', json(41));
    s.home(board([], '0.00'), kpis('114922.40'), projection.answer);
    await h.click();
    const foot = () => h.el.querySelectorAll('.sofar .tile')[2]?.querySelector('.tile-foot')?.textContent;
    expect(foot()).toBe('115 352,60→ 130 112,60');
    await act(async () => { projection.give(weeks('129682.40') as { status: number; body: string }); });
    await flush();
    expect(foot()).toBe('114 922,40→ 129 682,40');
  });

  test('F1.13 a refusal that comes after Home closed is shown when Home opens again', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00'), row('b', 2, '430.20')], '6790.20'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    const first = held();
    s.on('draft_approve', first.answer, refused(ECR_10));
    s.home(board([], '0.00'), kpis('100.00'), weeks('100.00'));
    await h.click();
    await h.go('/journal');
    await act(async () => { first.give(json(41) as { status: number; body: string }); });
    await flush();
    expect(s.approvals()).toEqual(['a/3', 'b/2']);
    await h.go('/home');
    expect(h.alert()).toBe('Wrong state for this action (e.g. already validated)SYNC-ECR-10');
    expect(h.moved()).toEqual([false, false]);
    // said once: it is gone the next time Home opens
    await h.go('/journal');
    await h.go('/home');
    expect(h.alert()).toBeNull();
  });

  test('F1.13 a refusal stays in view when the board cannot be read again', async () => {
    quiet();
    const s = server();
    s.home(board([row('a', 3, '6360.00'), row('b', 2, '430.20')], '6790.20'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('draft_approve', json(41), refused(ECR_10));
    s.home('unreachable', kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(h.el.textContent).toContain('Something went wrong. Reload the page.');
    expect(h.alert()).toBe('Wrong state for this action (e.g. already validated)SYNC-ECR-10');
  });

  test('F9.1 the books\' day moves to July during Validate: Home says July once the new board shows', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00')], '6360.00'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    expect(h.el.querySelector('h1')?.textContent).toBe('June');
    s.on('draft_approve', json(41));
    const july = board([row('b', 1, '430.20')], '430.20') as { status: number; body: string };
    s.home({ ...july, body: july.body.replace('"as_of":"2025-06-29"', '"as_of":"2025-07-01"') }, kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(h.el.querySelector('h1')?.textContent).toBe('July');
    expect(h.el.querySelector('.period')?.textContent).toBe('July 2025');
    expect(h.el.querySelector('section.sofar')?.getAttribute('aria-label')).toBe('July so far');
  });

  test('F1.5 a session that ends during Validate: the answer that comes after sends no further approval', async () => {
    quiet();
    const s = server();
    s.home(board([row('a', 3, '6360.00'), row('b', 2, '430.20')], '6790.20'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    const first = held();
    s.on('draft_approve', first.answer, json(41));
    await h.click();
    await act(async () => { setToken(null); invalidate(); setToken('token of the next session'); });
    const before = s.calls.length;
    await act(async () => { first.give(json(41) as { status: number; body: string }); });
    await flush();
    expect(s.approvals()).toEqual(['a/3']);
    expect(s.calls.slice(before).map((c) => c.fn).filter((f) => f !== 'board' && f !== 'kpis' && f !== 'cash_projection')).toEqual([]);
  });

  // P8.7: an approval whose answer was lost may have been done; the batch stops and the books are read again, and the
  // screen never offers the batch it showed before. Nothing is sent again.
  test.each([
    ['no answer', 'unreachable' as Answer],
    ['a gateway error with no database code', { status: 504, body: '' }],
    ['an answer that is not the database\'s', { status: 200, body: '<html>proxy</html>' }],
    ['an accepted status with no body', { status: 200, body: '' }],
    ['an accepted status with null', { status: 200, body: 'null' }],
    ['an accepted status with no id', { status: 200, body: '{"ok":true}' }],
  ])('P8.7 %s on the first approval: the batch stops, the board is read again, nothing is sent twice', async (_, lost) => {
    const s = server();
    s.home(board([row('a', 3, '6360.00'), row('b', 2, '430.20')], '6790.20'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('draft_approve', lost);
    // the database did approve a: the new board holds b alone
    s.home(board([row('b', 2, '430.20')], '430.20'), kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(s.approvals()).toEqual(['a/3']);
    expect(h.metric()).toBe('1');
    expect(h.validate()?.textContent).toBe('Validate 1');
    expect(h.validate()?.disabled).toBe(false);
    expect(h.alert()).toBe('No answer from the server: check the books before trying again');
    expect(h.moved()).toEqual([false, false]);
  });

  test('P8.7 the other tabs hear of each accepted write at once, not only after the last call of the batch', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00'), row('b', 2, '430.20')], '6790.20'), kpis('100.00'), weeks('100.00'));
    const told = vi.fn();
    onBooksChanged(told);
    const h = await open();
    close = () => { onBooksChanged(() => undefined); h.close(); };
    const second = held();
    s.on('draft_approve', json(41), second.answer);
    s.home(board([], '0.00'), kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(s.approvals()).toEqual(['a/3', 'b/2']);
    expect(told).toHaveBeenCalledTimes(1); // a is told while b waits
    await act(async () => { second.give(json(42) as { status: number; body: string }); });
    await flush();
    expect(told).toHaveBeenCalledTimes(2); // b, and no extra message for the final read
  });

  test('P8.7 a lost answer is told to the other tabs too: the write may have been done', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00')], '6360.00'), kpis('100.00'), weeks('100.00'));
    const told = vi.fn();
    onBooksChanged(told);
    const h = await open();
    close = () => { onBooksChanged(() => undefined); h.close(); };
    s.on('draft_approve', 'unreachable');
    s.home(board([], '0.00'), kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(told).toHaveBeenCalledTimes(1);
  });

  test('P8.7 C8.2 while the books are read again after another tab\'s change, nothing can be validated', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00')], '6360.00'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    const fresh = held();
    s.home(fresh.answer, kpis('100.00'), weeks('100.00'));
    let done: Promise<void> = Promise.resolve();
    act(() => { done = reread(); }); // another tab validated a: this tab reads again
    expect(h.validate()?.disabled).toBe(true);
    await h.click();
    expect(s.approvals()).toEqual([]);
    await act(async () => { fresh.give(board([], '0.00') as { status: number; body: string }); await done; });
    await flush();
    expect(s.approvals()).toEqual([]);
    expect(h.validate()).toBeNull();
  });

  test('F9.21 events at the same time with the same label are told apart by their ids: no row shown twice', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const ev = (entry: number) => ({ kind: 'validated', at: '2025-06-29T10:00:00Z', user_id: 'u2', user_name: 'Aya Baha',
      piece_ref: null, label: 'Sale', entry_id: entry, draft_id: `d${entry}` });
    const withLatest = (a: Answer, latest: unknown[]) =>
      ({ ...(a as { status: number; body: string }), body: (a as { body: string }).body.replace('"latest":[]', `"latest":${JSON.stringify(latest)}`) });
    const s = server();
    s.home(withLatest(board([row('a', 3, '6360.00')], '6360.00'), [ev(101), ev(100)]), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('draft_approve', json(41));
    s.home(withLatest(board([], '0.00'), [ev(102), ev(101), ev(100)]), kpis('100.00'), weeks('100.00'));
    await h.click();
    expect(h.el.querySelectorAll('.latest-item')).toHaveLength(3);
    expect(error.mock.calls.some((c) => String(c[0]).includes('same key'))).toBe(false);
    error.mockRestore();
  });

  // F9.23, F4.71: Remind, as Validate: one call per late customer not reminded today, the moment once all are
  const EMPTY_LATE = '"late":{"count":0,"total":0.00,"customers":0,"max_days":null,"rows":[]}';
  const late = (rows: [id: string, name: string, reminded: boolean][]) => {
    const customers = new Set(rows.map((r) => r[0])).size;
    const reminded = new Set(rows.filter((r) => r[2]).map((r) => r[0])).size;
    const v = { count: rows.length, total: A('900.00'), customers, reminded, max_days: 12, rows: rows.map(([id, name, r], i) => ({
      invoice_id: `i${i}`, number: `FAC-${i}`, party_id: id, party_name: name, days_late: 12 - i, amount: A('300.00'), reminded: r })) };
    return `"late":${JSON.stringify(v).replace(/"__A(-?\d+\.\d\d)"/g, '$1')}`;
  };
  const withLate = (rows: [string, string, boolean][]) => {
    const b = board([], '0.00') as { status: number; body: string };
    expect(b.body).toContain(EMPTY_LATE);
    return { ...b, body: b.body.replace(EMPTY_LATE, late(rows)) };
  };
  const remindButton = (el: HTMLElement) => el.querySelector<HTMLButtonElement>('section[aria-label="Late customers"] button.act');
  const lateCard = (el: HTMLElement) => el.querySelectorAll('.tcard')[3];

  test('F9.23 F4.71 Remind: one inv.remind per late customer not reminded today, in the board\'s order; the card flips once all are', async () => {
    const s = server();
    s.home(withLate([['p2', 'Souk', false], ['p2', 'Souk', false], ['p3', 'Medina', false], ['p1', 'Atlas', true]]), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    expect(remindButton(h.el)?.textContent).toBe('Remind 2');
    s.on('remind', json(1), json(2));
    s.home(withLate([['p2', 'Souk', true], ['p2', 'Souk', true], ['p3', 'Medina', true], ['p1', 'Atlas', true]]), kpis('100.00'), weeks('100.00'));
    await act(async () => { remindButton(h.el)?.click(); });
    await flush();
    expect(s.calls.filter((c) => c.fn === 'remind').map((c) => c.args.party_id)).toEqual(['p2', 'p3']);
    expect(lateCard(h.el)?.querySelector('.tcard-metric')?.textContent).toBe('Done');
    expect(lateCard(h.el)?.classList.contains('flip')).toBe(true);
    expect(h.alert()).toBeNull();
  });

  test('C8.6 F4.71 a customer reminded meanwhile elsewhere: the refusal stays in view and the board is read again', async () => {
    const s = server();
    s.home(withLate([['p2', 'Souk', false], ['p3', 'Medina', false]]), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('remind', refused({ code: 'PT409', message: 'This customer was already reminded today', hint: 'SYNC-INV-24', details: null }));
    s.home(withLate([['p2', 'Souk', true], ['p3', 'Medina', false]]), kpis('100.00'), weeks('100.00'));
    await act(async () => { remindButton(h.el)?.click(); });
    await flush();
    expect(s.calls.filter((c) => c.fn === 'remind').map((c) => c.args.party_id)).toEqual(['p2']);
    expect(remindButton(h.el)?.textContent).toBe('Remind 1');
    expect(h.alert()).toBe('This customer was already reminded todaySYNC-INV-24');
    expect(lateCard(h.el)?.classList.contains('flip')).toBe(false);
  });

  test('P8.7 F4.71 a reminder accepted with no id: the batch stops, the board is read again, the next customer is not reminded', async () => {
    const s = server();
    s.home(withLate([['p2', 'Souk', false], ['p3', 'Medina', false]]), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('remind', { status: 200, body: '' }, json(2));
    s.home(withLate([['p2', 'Souk', true], ['p3', 'Medina', false]]), kpis('100.00'), weeks('100.00'));
    await act(async () => { remindButton(h.el)?.click(); });
    await flush();
    expect(s.calls.filter((c) => c.fn === 'remind').map((c) => c.args.party_id)).toEqual(['p2']);
    expect(remindButton(h.el)?.textContent).toBe('Remind 1');
    expect(h.alert()).toBe('No answer from the server: check the books before trying again');
    expect(lateCard(h.el)?.classList.contains('flip')).toBe(false);
  });

  test('C8.6 F4.71 the first customer paid meanwhile: the refusal stays in view, the board is read again, nothing more is sent', async () => {
    const s = server();
    s.home(withLate([['p2', 'Souk', false], ['p3', 'Medina', false]]), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('remind', refused({ code: 'PT422', message: 'This customer has no overdue sale', hint: 'SYNC-INV-23', details: null }));
    // Souk paid elsewhere: the new board holds Medina alone
    s.home(withLate([['p3', 'Medina', false]]), kpis('100.00'), weeks('100.00'));
    await act(async () => { remindButton(h.el)?.click(); });
    await flush();
    expect(s.calls.filter((c) => c.fn === 'remind').map((c) => c.args.party_id)).toEqual(['p2']);
    expect(s.calls.filter((c) => c.fn === 'board')).toHaveLength(2);
    expect(remindButton(h.el)?.textContent).toBe('Remind 1');
    expect(h.alert()).toBe('This customer has no overdue saleSYNC-INV-23');
  });

  test('P9.6 the all-done panel reached through a refusal shows at its last frame; Play again plays it', async () => {
    const s = server();
    s.home(withLate([['p2', 'Souk', false]]), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    s.on('remind', refused({ code: 'PT409', message: 'This customer was already reminded today', hint: 'SYNC-INV-24', details: null }));
    s.home(withLate([['p2', 'Souk', true]]), kpis('100.00'), weeks('100.00'));
    await act(async () => { remindButton(h.el)?.click(); });
    await flush();
    expect(h.alert()).toBe('This customer was already reminded todaySYNC-INV-24');
    const land = () => h.el.querySelector<HTMLElement>('section.land');
    expect(land()?.className).toBe('land still');
    await act(async () => { h.el.querySelector<HTMLButtonElement>('.land-again')?.click(); });
    expect(land()?.className).toBe('land');
  });

  test('F9.14 P9.6 once nothing is out of sync, the mockup\'s panel lands: Go to Close, and Play again plays it again, sending nothing', async () => {
    const s = server();
    s.home(board([row('a', 3, '6360.00')], '6360.00'), kpis('100.00'), weeks('100.00'));
    const h = await open();
    close = h.close;
    expect(h.el.querySelector('section.land')).toBeNull();
    s.on('draft_approve', json(41));
    s.home(board([], '0.00'), kpis('100.00'), weeks('100.00'));
    await h.click();
    const land = () => h.el.querySelector<HTMLElement>('section.land');
    expect(land()?.getAttribute('aria-label')).toBe('Nothing out of sync');
    expect(land()?.querySelector('a.act')?.getAttribute('href')).toBe('/close');
    expect(h.el.querySelector('section.task')).toBeNull();
    const before = land();
    const calls = s.calls.length;
    await act(async () => { land()?.querySelector<HTMLButtonElement>('.land-again')?.click(); });
    await flush();
    expect(land()).not.toBe(before);
    expect(s.calls.length).toBe(calls);
  });
});
