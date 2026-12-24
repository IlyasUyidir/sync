// @vitest-environment node
import { renderToStaticMarkup } from 'react-dom/server';
import { MemoryRouter } from 'react-router';
import { describe, expect, test } from 'vitest';
import type { Role } from '../../core/session/session';
import { Climb } from './Climb';
import { climb, HEIGHT, rungs } from './geometry';
import { now, people, stages, taken } from './steps';
import type { Draft, Item, Page, Signers } from './types';
import { cells } from './Year';

let id = 0;
const item = (section: string, date: string, tax: string, over: Record<string, unknown> = {}) => ({
  section, code: 'T20', date, base: '1000.00', tax, refused: '0.00', late: false, status: 'counted', entry_id: ++id, ref: `X-${id}`, entry_date: date, label: 'A sale', party: `Party ${id}`,
  payment_entry_id: null, payment_ref: null, payment_date: null, ...over }) as unknown as Item;
// May of the June demo
const ITEMS = [item('collected', '2025-05-15', '1400.00'), item('deductible_goods', '2025-05-21', '780.00'), item('collected', '2025-05-27', '2400.00'), item('deductible_goods', '2025-05-29', '77.40'),
  item('collected', '2025-05-30', '2840.00'), item('collected', '2025-05-30', '1200.00')];
const page = (over: Record<string, unknown> = {}) => ({
  as_of: '2025-06-29', regime: 'encaissements', periodicity: 'monthly', periods: [{ period_from: '2025-05-01', period_to: '2025-05-31', status: 'to_prepare', deadline: '2025-06-30', late: false, due: null, new_credit: null }],
  period_from: '2025-05-01', period_to: '2025-05-31', id: null, status: 'to_prepare', validated: false, deadline: '2025-06-30', days_left: 1, late: false, waits_for: null, collected: '7840.00', deductible_goods: '857.40',
  deductible_assets: '0.00', credit_in: '0.00', due: '6982.60', new_credit: '0.00', refused: '0.00', sections: [], items: ITEMS, items_more: 0, unmatched: [], settlement: null, payment: null, nonded: null,
  filed_on: null, receipt: null, paid: null, paid_on: null, journals: [], ...over }) as unknown as Page;
const draft = (over: Record<string, unknown> = {}) => ({ id: 'd', version: 1, status: 'draft', date: '2025-05-31', mine: true, maker: 'Aya Baha', reason: null, entry_id: null, ref: null, ...over }) as unknown as Draft;
const SIGNERS: Signers = { accountant: 'Aya Baha', finance_manager: 'Ilyas Bouazza', prepared: null, stamped: null, filed: null };
const label = (p: Page, role: Role, signers: Signers | null = SIGNERS) => { const n = now(p, role, people(signers)).next; return n === null ? null : 'wait' in n ? `(${n.wait})` : n.label; };

describe('TVA', () => {
  test('F6.67 the payments climb to what is owed, in the order of their days', () => {
    const { steps, level, zero } = climb(page(), false);
    expect(steps.map((s) => s.amount)).toEqual(['+1 400,00', '−780,00', '+2 400,00', '−77,40', '+1 200,00', '+2 840,00']);
    expect([zero, level]).toEqual([0, HEIGHT]);
    expect(steps[5]?.high).toBeCloseTo(HEIGHT);
    // each step starts where the one before it ended
    expect(steps[1]?.high).toBeCloseTo(steps[0]?.high ?? 0);
    expect(steps[2]?.low).toBeCloseTo(steps[1]?.low ?? 0);
    expect(steps[1]?.up).toBe(false);
    expect(rungs(level)).toEqual([70, 141, 211, 282]);
  });

  test('F6.18, F6.23 what cannot be deducted and the credit carried in are steps too', () => {
    const { steps, level } = climb(page({ items: [item('collected', '2025-05-02', '1000.00'), item('deductible_goods', '2025-05-03', '400.00', { refused: '400.00' })], refused: '400.00', credit_in: '300.00', due: '700.00' }), false);
    expect(steps.map((s) => `${s.amount} ${s.name.replace(/Party \d+/, 'Party')}`)).toEqual(['+1 000,00 Party', '−400,00 Party', '+400,00 Not deductible', '−300,00 Credit carried in']);
    expect(steps[3]?.low).toBeCloseTo(level);
  });

  test('a credit is climbed the other way up, over the zero line', () => {
    const { steps, level, zero } = climb(page({ items: [item('collected', '2025-05-02', '600.00'), item('deductible_goods', '2025-05-03', '4000.00')], due: '0.00', new_credit: '3400.00' }), false);
    expect(steps.map((s) => s.up)).toEqual([false, true]);
    expect(level).toBe(HEIGHT);
    expect(zero).toBeGreaterThan(0);
  });

  test('F6.65 what is over the first 1 000 items is one step, so the climb still ends at what is owed; nothing at all is flat', () => {
    const { steps, level } = climb(page({ items_more: 12, due: '9000.00' }), false);
    expect(steps.at(-1)).toMatchObject({ name: '12 more', amount: '' });
    expect(steps.at(-1)?.high).toBeCloseTo(level);
    expect(climb(page({ items: [], due: '0.00' }), false)).toMatchObject({ steps: [], level: 0, zero: 0 });
  });

  test('an item left out is no step', () => {
    expect(climb(page({ items: [...ITEMS, item('deductible_goods', '2025-05-18', '400.00', { status: 'no_evidence' })] }), false).steps).toHaveLength(6);
  });

  test('F6.66 one button, for the one who can now: from preparing to paid', () => {
    const roles: Role[] = ['accountant', 'finance_manager', 'auditor'];
    const all = (p: Page) => roles.map((r) => label(p, r));
    const made = { id: 'r', status: 'preparing' };
    const stamped = { id: 'r', validated: true, status: 'validated', settlement: draft({ status: 'posted', entry_id: 90 }) };
    const filed = { ...stamped, status: 'filed', filed_on: '2025-06-29' };
    expect(all(page())).toEqual(['Prepare May', '(Waits for Aya)', '(Waits for Aya)']);
    expect(all(page({ ...made, settlement: draft() }))).toEqual(['Submit it', '(Waits for Aya)', '(Waits for Aya)']);
    expect(all(page({ ...made, status: 'submitted', settlement: draft({ status: 'submitted' }) }))).toEqual(['(Waits for Ilyas)', 'Validate', '(Waits for Ilyas)']);
    expect(all(page(stamped))).toEqual(['Record the filing', '(Waits for Aya)', '(Waits for Aya)']);
    expect(all(page(filed))).toEqual(['Pay 6 982,60', '(Waits for Aya)', '(Waits for Aya)']);
    expect(all(page({ ...filed, payment: draft() }))).toEqual(['Submit the payment', '(Waits for Aya)', '(Waits for Aya)']);
    expect(all(page({ ...filed, payment: draft({ status: 'submitted' }) }))).toEqual(['(Waits for Ilyas)', 'Validate the payment', '(Waits for Ilyas)']);
    expect(all(page({ ...filed, status: 'paid', payment: draft({ status: 'posted', entry_id: 91 }), paid: '6982.60', paid_on: '2025-06-29' }))).toEqual([null, null, null]);
  });

  test('F6.34 its maker takes it back or refreshes it, another accountant does neither; sent back, it says why', () => {
    const who = people(SIGNERS);
    const sent = page({ id: 'r', status: 'submitted', settlement: draft({ status: 'submitted' }) });
    expect(now(sent, 'accountant', who).also?.act).toBe('withdraw');
    expect(now(sent, 'finance_manager', who).also).toBeNull();
    const back = page({ id: 'r', status: 'preparing', settlement: draft({ status: 'rejected', reason: 'Wrong month' }) });
    expect(now(back, 'accountant', who)).toMatchObject({ next: { act: 'submit' }, also: { act: 'refresh' }, back: 'Sent back: Wrong month' });
    expect(now(page({ id: 'r', settlement: draft({ mine: false }) }), 'accountant', who)).toMatchObject({ next: { wait: 'Waits for Aya' }, also: null });
  });

  test('F6.28 nothing to prepare before the month is over, or before the one that waits', () => {
    expect(label(page({ status: 'running' }), 'accountant')).toBe('(May is not over)');
    expect(label(page({ waits_for: '2025-04-01' }), 'accountant')).toBe('(April comes first)');
    expect(stages(page({ status: 'running' }), SIGNERS).some((s) => s.now)).toBe(false);
  });

  test('a role held by several is named by its name, not by one of them', () => {
    const nobody = { ...SIGNERS, accountant: null, finance_manager: null };
    expect(label(page(), 'auditor', nobody)).toBe('(Waits for the accountant)');
    expect(stages(page(), nobody).map((s) => s.under)).toEqual(['Accountant', 'Finance manager', 'Accountant', 'by 30/06/2025']);
  });

  test('the State\'s steps say who took them and when; with nothing to pay, filing ends the return', () => {
    const p = page({ id: 'r', validated: true, status: 'filed', filed_on: '2025-06-29', due: '0.00', new_credit: '10.00', settlement: draft({ status: 'posted', entry_id: 90 }) });
    const signed = { by: 'Aya Baha', on: '2025-06-28' } as unknown as Signers['prepared'];
    expect(stages(p, { ...SIGNERS, prepared: signed, stamped: { ...signed, by: 'Ilyas Bouazza' } as Signers['stamped'], filed: signed }).map((s) => `${s.name}: ${s.under}`))
      .toEqual(['Prepare: Aya, 28/06', 'Stamp: Ilyas, 28/06', 'File: Aya, 29/06', 'Carry over: to the next return']);
    expect(taken(p)).toEqual([true, true, true, true]);
    expect(taken(page({ id: 'r', validated: true, due: '0.00' }))).toEqual([true, true, false, false]);
  });

  test('the year is twelve months, or four quarters', () => {
    expect(cells(page())).toHaveLength(12);
    const quarters = page({ periodicity: 'quarterly', periods: [{ period_from: '2025-04-01', period_to: '2025-06-30', status: 'to_prepare' }] });
    expect(cells(quarters).map((c) => `${c.from.slice(5, 7)}-${c.to.slice(5, 7)}`)).toEqual(['01-03', '04-06', '07-09', '10-12']);
  });

  test('up to eight steps carry their words; more are read one at a time, all of them in a list', () => {
    const none = () => undefined;
    const draw = (p: Page) => renderToStaticMarkup(<MemoryRouter><Climb page={p} name="May" tab="all" stages={stages(p, SIGNERS)} now={now(p, 'accountant', people(SIGNERS))} busy={false} synced={false} gap=""
      onStep={none} onAll={none} onStage={none} onNext={none} onAlso={none} /></MemoryRouter>);
    expect(draw(page()).match(/class="tv-h/g)).toHaveLength(6);
    expect(draw(page())).not.toContain('See all');
    const busy = draw(page({ items: [...ITEMS, ...[1, 2, 3].map(() => item('collected', '2025-05-31', '100.00'))], due: '7282.60' }));
    expect(busy).toContain('See all 9');
    expect(busy).not.toContain('class="tv-h');
    // a colour or a place never travels as a style attribute (P8.10)
    expect(busy).not.toContain('style=');
  });
});
