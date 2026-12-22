// F3.7, F3.23, F3.24: the draft as it is typed and as the database takes it, its fields, and the Journal around it.
import { act } from 'react';
import { createRoot } from 'react-dom/client';
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest';
import { setToken } from '../api/client';
import type { Amount, IsoDate } from '../format';
import type { Session } from '../session/session';
import { matching, named } from './Combo';
import { putWork } from './desk';
import { draftOf, isDirty, newWork, openedWork, paramsOf, templateStep, withBlank, type Form, type Opened, type Template } from './draft';
import { JournalScreen } from './JournalScreen';
import type { Month, Row } from './rows';

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const purchase: Template = { code: 'PUR_EXP', label: 'Purchase, expense', journal: 'ACH', kind: 'purchases', items: true, party: 'supplier', tva: true,
  accounts: [{ param: 'expense', prefix: '6' }], debit: ['6…', '34552'], credit: ['4411'] };
const advance: Template = { code: 'CUST_ADVANCE', label: 'Customer advance', journal: 'BQ', kind: 'bank', items: false, party: 'customer', tva: true,
  accounts: [], debit: ['5141'], credit: ['4421'] };
const pay: Template = { ...advance, code: 'CUST_PAY', label: 'Customer payment by bank', tva: false, credit: ['3421'] };
const form: Form = {
  today: '2025-06-29' as IsoDate, journals: [{ code: 'ACH', label: 'Purchases', kind: 'purchases' }, { code: 'BQ', label: 'Bank', kind: 'bank' }],
  accounts: [{ number: '3122', label: 'Matières et fournitures' }, { number: '4411', label: 'Fournisseurs' }, { number: '6131', label: 'Locations' }],
  parties: [{ id: 'p1', name: 'Énergie du Souss', kind: 'supplier' }, { id: 'p2', name: 'Acme SARL', kind: 'customer' }],
  tax_codes: [{ code: 'T10', label: '10 %' }, { code: 'T20', label: '20 %' }], templates: [purchase, advance, pay],
};
const A = (s: string) => s as unknown as Amount;
const opened = (more: Partial<Opened> = {}): Opened => ({
  id: '11111111-1111-4111-8111-111111111111', version: 4, status: 'draft', mine: true, journal: 'ACH', date: '2025-06-26' as IsoDate, label: '  Rent ', piece_ref: null, document_id: null,
  document: null, reason: null, debit: A('1420.00'), credit: A('0.00'), balanced: false, difference: A('1420.00'), problems: [],
  lines: [{ account_no: '6131', account: 'Locations', party_id: null, party: null, label: ' June ', tax_code: 'T20', debit: A('1420.00'), credit: A('0.00') },
    { account_no: '4411', account: 'Fournisseurs', party_id: 'p1', party: 'Énergie du Souss', label: null, tax_code: null, debit: A('0.00'), credit: A('1704.50') }], ...more });

describe('a draft, typed and sent', () => {
  test('C7.28 opened and untouched, it is not changed; what goes back is what came, spaces included', () => {
    const w = openedWork(opened());
    expect(isDirty(w)).toBe(false);
    expect(JSON.parse(draftOf(w.sheet) ?? '')).toEqual({
      journal: 'ACH', date: '2025-06-26', label: '  Rent ', piece_ref: null, document_id: null, lines: [
        { account_no: '6131', party_id: null, label: ' June ', tax_code: 'T20', debit: '1420.00', credit: null },
        { account_no: '4411', party_id: 'p1', label: null, tax_code: null, debit: null, credit: '1704.50' }] });
  });

  test('C7.26 the empty lines at the end are not sent, one between two others is; what cannot be read goes as typed', () => {
    const w = newWork(form);
    expect([isDirty(w), w.sheet.date, w.sheet.lines.length, JSON.parse(draftOf(w.sheet) ?? '').lines]).toEqual([false, '29/06/2025', 1, []]);
    const [blank] = w.sheet.lines;
    if (!blank) throw new Error('no line');
    const lines = withBlank([{ ...blank, key: 1, debit: '2,700' }, { ...blank, key: 2 },
      { ...blank, key: 3, account: { text: '61 rent', id: null }, party: { text: 'Nobody', id: null }, credit: '1 420,5' }]);
    expect(lines).toHaveLength(4);
    expect(withBlank(lines)).toBe(lines);
    const sent = JSON.parse(draftOf({ ...w.sheet, lines }) ?? '') as { lines: Record<string, unknown>[] };
    expect(sent.lines.map((l) => [l.account_no, l.party_id, l.debit, l.credit])).toEqual([[null, null, '2,700', null], [null, null, null, null], ['61 rent', 'Nobody', null, '1420.5']]);
    expect(draftOf({ ...w.sheet, date: '30/02/2025' })).toBeNull();
    expect(draftOf({ ...w.sheet, date: '' })).toBeNull();
  });

  test('C6.33 a template is asked for its lines once every field it needs can be read', () => {
    const from = { date: '26/06/2025', label: ' Printing ', piece: '' };
    const s = templateStep(purchase, form, from);
    const [item] = s.items;
    if (!item) throw new Error('no item');
    expect(item.tax.id).toBe('T20');
    expect(paramsOf(purchase, s, null)).toBeNull();
    const full = { ...item, amount: '1 420,00', accounts: { expense: { text: '6131 Locations', id: '6131' } } };
    const items = [full];
    expect(JSON.parse(paramsOf(purchase, { ...s, items }, 'doc') ?? '')).toEqual({ journal: 'ACH', date: '2025-06-26', label: 'Printing', piece_ref: null, document_id: 'doc', party_id: null,
      items: [{ ht: '1420.00', tva_code: 'T20', accounts: { expense: '6131' } }] });
    for (const wrong of [{ items: [{ ...full, amount: '2,700' }] }, { items: [{ ...full, accounts: { expense: { text: '61', id: null } } }] },
      { items: [{ ...full, tax: { text: '', id: null } }] }, { items, date: '26/6/25' }, { items, party: { text: 'Nob', id: null } }]) {
      expect(paramsOf(purchase, { ...s, ...wrong }, null)).toBeNull();
    }
    const a = templateStep(advance, form, from);
    expect(JSON.parse(paramsOf(advance, { ...a, items: a.items.map((i) => ({ ...i, amount: '120' })) }, null) ?? '')).toMatchObject({ amount: '120', tva_code: 'T20' });
    const p = templateStep(pay, form, from);
    expect(JSON.parse(paramsOf(pay, { ...p, items: p.items.map((i) => ({ ...i, amount: '120' })) }, null) ?? '')).toMatchObject({ amount: '120', tva_code: null });
  });

  test('F3.7 a list field finds by number, then by the start of the name, then anywhere, whatever the accents; a name shared by two names none', () => {
    const accounts = form.accounts.map((a) => ({ id: a.number, text: `${a.number} ${a.label}` }));
    expect(matching(accounts, 'fourn').map((o) => o.id)).toEqual(['4411', '3122']);
    expect(matching(accounts, '61').map((o) => o.id)).toEqual(['6131']);
    expect(matching([{ id: 'p1', text: 'Énergie du Souss' }], 'energ')).toHaveLength(1);
    expect([named(accounts, ' 6131 ')?.id, named(accounts, '6131 locations')?.id, named(accounts, '613')]).toEqual(['6131', '6131', undefined]);
    expect(named([{ id: 'a', text: 'Nour' }, { id: 'b', text: 'nour' }], 'Nour')).toBeUndefined();
  });
});

// ---- the screen, the books' reads and the calls replaced by the test
const books: { month: Month | undefined; reading: boolean } = { month: undefined, reading: false };
const calls: { name: string; args: unknown; answer: (v: unknown) => void; fail: (e: unknown) => void }[] = [];
vi.mock('../api/useRpc', () => ({
  useRpc: (_s: string, name: string, args?: unknown) => (args === null ? undefined : name === 'journal_month' ? books.month : name === 'draft_form' ? form : undefined),
  useReading: () => books.reading, isReading: () => books.reading, peek: () => books.month, announce: () => undefined, reread: () => Promise.resolve(), settled: () => Promise.resolve(),
}));
vi.mock('../api/client', async (original) => ({
  ...await original<object>(),
  rpc: (_s: string, name: string, args: unknown) => new Promise((answer, fail) => { calls.push({ name, args, answer, fail }); }),
}));

const aya: Session = { userId: 'u2', fullName: 'Aya Baha', role: 'accountant', today: '2025-06-29' as IsoDate, demo: true };
const ilyas: Session = { ...aya, userId: 'u1', fullName: 'Ilyas Bouazza', role: 'finance_manager' };
const row = (key: string, date: string, more: Partial<Row> = {}): Row => ({
  key, kind: 'draft', journal: 'ACH', date: date as IsoDate, number: null, piece_ref: key, label: key, party: null, status: 'draft', receipt: false, document: null, debit: A('100.00'), credit: A('100.00'),
  balanced: true, amount: A('100.00'), difference: A('0.00'), maker: 'Aya Baha', checker: null, validated_at: null, checkers: ['Ilyas Bouazza'], reversed_by: null, reverses: null, reverses_id: null, maker_id: 'u2',
  draft_id: opened().id, version: 4, entry_id: null, reason: null, invoice_id: null, lines: [], ...more });
const june = (rows: Row[], others: Row[] = []): Month => ({ as_of: '2025-06-29' as IsoDate, from: '2025-06-01' as IsoDate, to: '2025-06-30' as IsoDate, journals: [{ code: 'ACH', label: 'Purchases', count: rows.length }],
  count: rows.length, drafts: rows.length, debit: A('0.00'), credit: A('0.00'), balanced: true, rows, others });

let unmount: () => Promise<void> = async () => undefined;
beforeEach(() => { vi.useFakeTimers(); calls.length = 0; });
afterEach(async () => { await unmount(); await act(async () => { putWork(() => null); }); vi.useRealTimers(); });

async function open(m: Month, session: Session = aya) {
  books.month = m;
  const el = document.createElement('div');
  document.body.append(el);
  const root = createRoot(el);
  await act(async () => { root.render(<JournalScreen session={session} />); });
  unmount = async () => { await act(async () => { root.unmount(); }); el.remove(); unmount = async () => undefined; };
  const button = (name: string) => [...el.querySelectorAll('button')].find((b) => b.textContent === name || b.getAttribute('aria-label') === name || b.title.startsWith(name));
  const click = (name: string) => act(async () => { const b = button(name); if (!b) throw new Error(`no button ${name}`); b.click(); });
  const field = (label: string) => el.querySelector<HTMLInputElement>(`[aria-label="${label}"]`) ?? [...el.querySelectorAll('label')].filter((l) => l.textContent === label).map((l) => el.querySelector<HTMLInputElement>(`[id="${l.htmlFor}"]`))[0];
  const type = (label: string, text: string) => act(async () => {
    const f = field(label);
    if (!f) throw new Error(`no field ${label}`);
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set?.call(f, text);
    f.dispatchEvent(new Event('input', { bubbles: true }));
  });
  const wait = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms); });
  const answer = (name: string, v: unknown) => act(async () => { const c = calls.findLast((x) => x.name === name); if (!c) throw new Error(`no call ${name}`); c.answer(v); });
  return { el, button, click, field, type, wait, answer, text: (s: string) => el.querySelector(s)?.textContent };
}
const checked = (problems: object[] = []) => ({ debit: A('0.00'), credit: A('0.00'), balanced: true, difference: A('0.00'), problems });
const names = () => calls.map((c) => c.name);

describe('the desk', () => {
  test('F1.5 a submit answered after sign-out never clears the next session’s work', async () => {
    setToken('a.b.c');
    const j = await open(june([]));
    await j.click('New draft');
    await j.type('Label', 'June rent');
    await j.click('Submit');
    await j.answer('draft_save', { id: opened().id, version: 2 });
    const pending = calls.at(-1);
    await unmount();
    setToken(null);
    setToken('d.e.f');
    const next = await open(june([]));
    await next.click('New draft');
    await next.type('Label', 'July rent');
    await act(async () => { pending?.answer([]); });
    expect(next.field('Label')?.value).toBe('July rent');
    setToken(null);
  });

  test('F3.7 unrecognised account text is never saved as its first word', async () => {
    const j = await open(june([]));
    await j.click('New draft');
    await j.type('Account, line 1', '6131 Wrong account');
    await j.type('Debit, line 1', '10');
    await j.wait(400);
    expect(calls.at(-1)?.args).toMatchObject({ draft: { lines: [{ account_no: '6131 Wrong account' }] } });
  });

  test('F3.7 a late open leaves a draft begun on a return to the Journal alone', async () => {
    const m = june([row('A', '2025-06-26')]);
    const j = await open(m);
    await j.click('Edit');
    await unmount();
    const next = await open(m);
    await next.click('New draft');
    await next.type('Label', 'Keep this');
    await next.answer('draft_open', opened());
    expect(next.field('Label')?.value).toBe('Keep this');
  });

  test('F3.7 a changed TVA code alone is unsaved, including when leaving for a blank draft', async () => {
    const j = await open(june([]));
    await j.click('New draft');
    await j.click('From a template');
    await j.type('TVA code', 'T10');
    await j.click('Blank draft');
    expect(j.text('.ed-ask p')).toBe('What you typed is not saved.');
    await j.click('Keep editing');
    expect(j.field('TVA code')?.value).toBe('T10');
    await j.click('Cancel');
    expect(j.text('.ed-ask p')).toBe('What you typed is not saved.');
  });

  test('F3.7 its maker edits a saved draft and withdraws a submitted one; no one else sees either, and only the accountant makes one', async () => {
    const mine = await open(june([row('A', '2025-06-26')]));
    expect([mine.button('Edit') !== undefined, mine.button('Withdraw'), mine.button('New draft') !== undefined]).toEqual([true, undefined, true]);
    await unmount();
    const sent = await open(june([row('A', '2025-06-26', { status: 'submitted' })]));
    expect([sent.button('Edit'), sent.button('Withdraw') !== undefined]).toEqual([undefined, true]);
    await unmount();
    const other = await open(june([row('A', '2025-06-26', { maker_id: 'u9' })]));
    expect(other.button('Edit')).toBeUndefined();
    await unmount();
    const fm = await open(june([row('A', '2025-06-26', { maker_id: 'u1' })]), ilyas);
    expect([fm.button('Edit'), fm.button('New draft')]).toEqual([undefined, undefined]);
  });

  test('C7.27 the check goes once typing pauses, with what is typed then; an answer to what was typed before is not shown as new', async () => {
    const j = await open(june([row('A', '2025-06-26')]));
    await j.click('New draft');
    await j.wait(0);
    expect(names()).toEqual(['draft_check']);
    await j.answer('draft_check', checked([{ line: null, severity: 'block', code: 'SYNC-ECR-02', message: 'An entry needs at least two lines' }]));
    expect(j.text('.sel-party')).toBe('1 thing to fix');
    await j.type('Label', 'R');
    await j.wait(200);
    await j.type('Label', 'Rent');
    await j.wait(340);
    expect(names()).toHaveLength(1);
    expect(j.el.querySelector('.ed-prob')?.className).toBe('ed-prob ed-old');
    await j.wait(20);
    expect(calls.at(-1)?.args).toMatchObject({ draft: { label: 'Rent' }, id: null, version: null });
    const late = calls.at(-1);
    await j.type('Label', 'Rent J');
    await j.wait(400);
    await act(async () => { late?.answer(checked()); });
    expect(j.text('.sel-party')).toBe('1 thing to fix');
    await j.answer('draft_check', checked([{ line: null, severity: 'warn', code: null, message: 'Possible duplicate' }]));
    expect([j.text('.sel-party'), j.el.querySelector('.ed-prob')?.className, j.el.querySelector('.ed-prob .warn')?.textContent]).toEqual(['Ready to submit', 'ed-prob', 'Possible duplicate']);
  });

  test('C7.8, G2.6 a side typed empties the other, an amount shows as it was read, a problem marks its line', async () => {
    const j = await open(june([row('A', '2025-06-26')]));
    await j.click('New draft');
    await j.type('Debit, line 1', '1420');
    await j.type('Credit, line 1', '70');
    expect([j.field('Debit, line 1')?.value, j.field('Credit, line 1')?.value]).toEqual(['', '70']);
    await act(async () => { j.field('Credit, line 1')?.focus(); j.field('Credit, line 1')?.blur(); });
    expect(j.field('Credit, line 1')?.value).toBe('70,00');
    expect(j.field('Debit, line 2')).not.toBeNull();
    await j.wait(400);
    await j.answer('draft_check', checked([{ line: 1, severity: 'block', code: 'SYNC-ECR-19', message: 'Line 1 needs an account' }]));
    expect([j.field('Account, line 1')?.getAttribute('aria-invalid'), j.field('Account, line 2')?.getAttribute('aria-invalid')]).toEqual(['true', 'false']);
    await j.type('Credit, line 1', '2,700');
    expect(j.field('Credit, line 1')?.getAttribute('aria-invalid')).toBe('true');
    await j.click('Remove line 1');
    expect(j.field('Credit, line 1')?.value).toBe('');
  });

  test('F3.7 what is typed is left only once its maker says so, and waits on the desk while another screen shows', async () => {
    const j = await open(june([row('A', '2025-06-26')]));
    await j.click('New draft');
    await j.click('June');
    expect(j.button('New draft')).toBeDefined();
    await j.click('New draft');
    await j.type('Label', 'Rent');
    await j.click('List');
    expect(j.text('.ed-ask p')).toBe('What you typed is not saved.');
    await j.click('Keep editing');
    expect([j.field('Label')?.value, j.el.querySelector('.ed-ask')]).toEqual(['Rent', null]);
    await unmount();
    const again = await open(june([row('A', '2025-06-26')]));
    expect(again.field('Label')?.value).toBe('Rent');
    await again.click('June');
    await again.click('Leave it');
    expect([again.field('Label'), again.button('New draft') !== undefined]).toEqual([undefined, true]);
  });

  test('F3.7 the browser asks before a page with something not saved closes, and not once it is left, or the session is another', async () => {
    const asks = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }));
    const j = await open(june([]));
    await j.click('New draft');
    expect(asks()).toBe(false);
    await j.click('From a template');
    await j.type('Label', 'Rent');
    expect(asks()).toBe(true);
    await j.click('Cancel');
    expect(j.text('.ed-ask p')).toBe('What you typed is not saved.');
    await unmount();
    expect(asks()).toBe(true);
    setToken(null);
    expect(asks()).toBe(false);
  });

  test('F3.7 a draft begun from the list shows in the month once it is submitted', async () => {
    const j = await open(june([row('A', '2025-06-26')]));
    await j.click('List');
    await j.click('New draft');
    await j.type('Label', 'Rent');
    await j.click('Submit');
    await j.answer('draft_save', { id: opened().id, version: 2 });
    expect(calls.at(-1)?.args).toEqual({ id: opened().id, version: 2, action: 'submit' });
    await j.answer('draft_finish', []);
    await j.wait(10);
    expect([j.field('Label'), j.button('Month')?.getAttribute('aria-pressed')]).toEqual([undefined, 'true']);
  });

  test('P8.7 a save answered while another screen shows is kept: the next one saves the same draft, not a second', async () => {
    const j = await open(june([]));
    await j.click('New draft');
    await j.type('Label', 'Rent');
    await j.click('Save');
    await unmount();
    await act(async () => { calls.findLast((c) => c.name === 'draft_save')?.answer({ id: opened().id, version: 2 }); await vi.advanceTimersByTimeAsync(10); });
    const again = await open(june([]));
    expect(again.button('Save')?.disabled).toBe(true);
    await again.type('Label', 'Rent of June');
    await again.click('Save');
    expect(calls.findLast((c) => c.name === 'draft_save')?.args).toMatchObject({ id: opened().id, version: 2 });
    await again.answer('draft_save', { id: opened().id, version: 3 });
    await again.wait(10);
  });

  test('C7.28 a draft submitted meanwhile in another tab does not open in the editor', async () => {
    const j = await open(june([row('A', '2025-06-26')]));
    await j.click('Edit');
    await j.answer('draft_open', opened({ status: 'submitted' }));
    expect([j.field('Account, line 1'), j.el.querySelector('.strip')]).toEqual([undefined, expect.anything()]);
    await j.click('Edit');
    await j.answer('draft_open', opened());
    expect([j.field('Account, line 1')?.value, j.field('Debit, line 1')?.value, j.button('Save')?.disabled, j.button('From a template')]).toEqual(['6131 Locations', '1 420,00', true, undefined]);
  });
});

describe('other months', () => {
  test('F3.23 they stand at the ends of the strip and open in place of the week; without any, the strip is the month\'s alone', async () => {
    const j = await open(june([row('A', '2025-06-26')], [row('M1', '2025-05-02'), row('M2', '2025-05-30'), row('S', '2025-09-01')]));
    const ends = [...j.el.querySelectorAll('.near')].map((b) => [b.querySelector('.near-m')?.textContent, (b as HTMLElement).title, b.querySelectorAll('.bar').length]);
    expect(ends).toEqual([['May', 'May 2025, 2 drafts', 2], ['Sep', 'September 2025, 1 draft', 1]]);
    await j.click('May 2025');
    expect([j.text('.week-title'), j.text('.week-sub'), j.el.querySelectorAll('.item').length, j.text('.sel-meta span')]).toEqual(['May', '2 drafts', 2, 'M2']);
    expect(j.el.querySelectorAll('.strip-day[aria-pressed="true"]')).toHaveLength(0);
    await j.click('September 2025');
    expect(j.text('.sel-meta')).toContain('waits for 1 September');
    // a day without a row: the month again
    await j.click('3 June');
    expect([j.text('.week-title'), j.text('.strip-day[aria-pressed="true"] .strip-d'), j.text('.sel-meta span')]).toEqual(['Week of 2 June', '3', 'A']);
    await unmount();
    const alone = await open(june([row('A', '2025-06-26')]));
    expect([alone.el.querySelector('.near'), alone.el.querySelector('.strip-wrap')]).toEqual([null, null]);
  });

  test('F3.23 of several months: Earlier and Later, three bars at most, each month under its name, with its year when it is not this one', async () => {
    const j = await open(june([], ['2024-12-31', '2025-01-02', '2025-01-03', '2025-05-02'].map((d) => row(d, d))));
    expect([j.text('.near-m'), j.el.querySelectorAll('.near .bar').length]).toEqual(['Earlier', 3]);
    await j.click('Earlier');
    expect([...j.el.querySelectorAll('.week-title')].map((t) => t.textContent)).toEqual(['December 2024', 'January', 'May']);
    expect([...j.el.querySelectorAll('.wday-wd')].map((t) => t.textContent)).toEqual(['Tue', 'Thu', 'Fri', 'Fri']);
  });
});
