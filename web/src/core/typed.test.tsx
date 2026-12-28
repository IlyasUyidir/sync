// What a reader types, and what a page says, when another one shows or the server does not answer.
import { act, type ReactNode } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest';
import type { Session } from './session/session';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const api = vi.hoisted(() => ({ answers: {} as Record<string, unknown>, epoch: 1 }));
vi.mock('./api/client', async (original) => ({
  ...await original<typeof import('./api/client')>(),
  currentEpoch: () => api.epoch,
  rpc: (_schema: string, name: string, args?: { after?: unknown }) => {
    const a = api.answers[args?.after === undefined ? name : `${name} after`];
    return a instanceof Error ? Promise.reject(a) : a === undefined ? new Promise(() => undefined) : Promise.resolve(a);
  },
}));

const { invalidate, reread } = await import('./api/useRpc');
const { useLog } = await import('./page/useLog');
const { Journals } = await import('./settings/Journals');
const { Parties } = await import('./settings/Parties');
const { EntryDesk } = await import('../plugins/bank/EntryDesk');
const { Trial } = await import('../plugins/rep/Trial');

let el: HTMLElement;
let root: ReturnType<typeof createRoot>;
const show = (n: ReactNode) => act(async () => { root.render(n); });
const find = <T extends HTMLElement>(q: string): T => { const x = el.querySelector<T>(q); if (!x) throw new Error(`no ${q}`); return x; };
const button = (text: string) => { const b = [...el.querySelectorAll('button')].find((x) => x.textContent.includes(text)); if (!b) throw new Error(`no button ${text}`); return b; };
const click = (b: HTMLElement) => act(async () => { b.click(); });
const type = (i: HTMLInputElement, value: string) => act(async () => {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set?.call(i, value);
  i.dispatchEvent(new Event('input', { bubbles: true }));
});
/** Whether the browser would ask before the page goes. */
const asks = () => { const e = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(e); return e.defaultPrevented; };

beforeEach(() => { api.answers = {}; api.epoch += 1; el = document.createElement('div'); document.body.append(el); root = createRoot(el); });
afterEach(async () => { await act(async () => { root.unmount(); }); await act(async () => { invalidate(); }); el.remove(); });

describe('F7.31 the trial balance', () => {
  const sums = (debit: string, credit: string) => [{ account_no: null, label: 'Total', opening: '0.00', debit, credit, closing: '0.00' }];
  const mark = async (debit: string, credit: string) => {
    api.answers.trial_balance = sums(debit, credit);
    await act(async () => { invalidate(); });
    await show(<Trial onOpen={() => undefined} year={1} from={'2025-01-01' as never} day={'2025-06-29' as never} drafts title="" />);
    return find('.rp-sum [role=img]').getAttribute('aria-label');
  };
  test('F7-40 says = only when its two sums are equal', async () => {
    expect(await mark('478661.00', '478661.00')).toBe('Debit equals credit');
  });
  test('F7-41 a draft that does not balance shows', async () => {
    expect(await mark('479161.00', '478661.00')).toBe('Debit differs from credit');
  });
});

test('F1-40 older lines that do not come say so, and can be asked again', async () => {
  const Log = () => { const { rows, more, refused } = useLog<{ id: number }>('tech_page', {}); return <><p>{rows.length}</p><i>{refused?.sentence}</i><button type="button" onClick={() => { more?.(); }}>Older</button></>; };
  api.answers = { tech_page: { rows: [{ id: 2 }], next: 'k' }, 'tech_page after': new TypeError('no network') };
  await show(<Log />);
  await click(button('Older'));
  expect([find('p').textContent, find('i').textContent]).toEqual(['1', 'No answer from the server: try again']);
  api.answers['tech_page after'] = { rows: [{ id: 1 }], next: null };
  await click(button('Older'));
  expect([find('p').textContent, find('i').textContent]).toEqual(['2', '']);
});

test('C4-20 a journal name left as it was read takes the one a colleague gave it since; one typed over stays', async () => {
  const settings = (label: string) => ({ journals: [{ code: 'BQ', label, kind: 'bank', account_no: '5141', active: true, system: false }] });
  api.answers = { settings: settings('Bank'), settings_use: { journals: [], months: [] }, setting_changes: [] };
  await show(<Journals />);
  const name = () => find<HTMLInputElement>('#journal input');
  expect(name().value).toBe('Bank');
  api.answers.settings = settings('Banque');
  await act(async () => { await reread(); });
  expect(name().value).toBe('Banque');
  await type(name(), 'My bank');
  api.answers.settings = settings('Bank');
  await act(async () => { await reread(); });
  expect(name().value).toBe('My bank');
});

const party = (id: string, name: string) => ({ id, name, kind: 'customer', ice: null, if_number: null, rc_number: null, address: null, city: null, contact_name: null, email: null, phone: null, sector_decree_ref: null, is_professional: true, payment_terms_days: 60, active: true });
test('C4-21 what is typed on a card is there after another card, over what a colleague saved, and goes with Cancel', async () => {
  const rows = [party('a', 'Acme'), party('b', 'Sahara')];
  api.answers = { party_list: { count: 2, rows }, party_sides: { they_owe: '0.00', you_owe: '0.00' }, setting_changes: [] };
  await show(<Parties session={{ role: 'accountant' } as Session} />);
  const line = (label: string) => {
    const of = [...el.querySelectorAll<HTMLLabelElement>('#party label')].find((x) => x.textContent === label);
    return of ? document.getElementById(of.htmlFor) as HTMLInputElement : find<HTMLInputElement>(`#party [aria-label=${label}]`);
  };
  await type(line('City'), 'Agadir');
  expect(asks()).toBe(true);
  await click(button('Sahara'));
  expect(line('City').value).toBe('');
  api.answers.party_list = { count: 2, rows: [{ ...party('a', 'Acme'), phone: '0528' }, rows[1]] };
  await act(async () => { await reread(); });
  await click(button('Acme'));
  expect([line('City').value, line('Phone').value]).toEqual(['Agadir', '0528']);
  await type(line('City'), '');
  expect(asks()).toBe(false);
  await click(button('New customer'));
  await type(line('Name'), 'Atlas');
  await click(button('Sahara'));
  await click(button('New customer'));
  expect(line('Name').value).toBe('Atlas');
  await click(button('Cancel'));
  expect(asks()).toBe(false);
});

test('F5-60 what is typed for a line of the statement is there after another page, and goes with Cancel', async () => {
  api.answers = { draft_form: { today: '2025-06-29', journals: [], accounts: [{ number: '6147', label: 'Bank fees' }], parties: [], tax_codes: [], templates: [] } };
  const r = { side: 'statement', id: 7, date: '2025-06-23', label: 'FRAIS CARTE', ref: null, amount: '-65.00', match: null } as never;
  const desk = <EntryDesk r={r} near={[]} bank="5141" busy={false} refused={null} onSend={() => undefined} onLeave={() => undefined} />;
  await show(desk);
  expect(asks()).toBe(false);
  await type(find('#bk-label'), 'Card fee, June');
  await show(null);
  expect(asks()).toBe(true);
  await show(desk);
  expect(find<HTMLInputElement>('#bk-label').value).toBe('Card fee, June');
  await click(button('Cancel'));
  await show(null);
  await show(desk);
  expect(find<HTMLInputElement>('#bk-label').value).toBe('Frais carte');
});
