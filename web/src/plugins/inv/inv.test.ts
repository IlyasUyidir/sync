// F4.72: the places of the timeline.
import { describe, expect, test } from 'vitest';
import type { Amount, IsoDate } from '../../core/format';
import { blankRow, invoiceOf, isChanged, newInvoice, numberArg, openedInvoice, type InvoiceForm, type Opened, type Typed, type TypedRow } from './desk';
import { creditAll, creditOf, isCreditChanged, newPayment, openedCredit, paymentOf, type CreditForm, type PaymentForm, type TypedPayment } from './settle';
import { barOf, lifeOf, monthsOf, place, share, weight } from './timeline';

const d = (s: string) => s as IsoDate;
const a = (s: string) => s as unknown as Amount;
const june = { from: d('2025-04-15'), to: d('2025-08-31'), as_of: d('2025-06-29') };

describe('the timeline', () => {
  test('F4.72 a day between the ends, in %; a day outside them stays at the end', () => {
    expect([place(d('2025-04-15'), june), place(d('2025-06-23'), june), place(d('2025-08-31'), june)]).toEqual([0, 50, 100]);
    expect([place(d('2024-12-31'), june), place(d('2026-01-01'), june)]).toEqual([0, 100]);
  });

  test('F4.72 the firsts of its months, over a year\'s end too', () => {
    expect(monthsOf(june).map((m) => m.name)).toEqual(['May', 'June', 'July', 'August']);
    expect(monthsOf({ from: d('2025-11-15'), to: d('2026-03-31') }).map((m) => m.name)).toEqual(['December', 'January', 'February', 'March']);
  });

  test('F4.72 a bar from its date to its due date, never thinner than 3 %, inside the timeline', () => {
    expect(barOf({ date: d('2025-04-15'), due: d('2025-06-23') }, june)).toMatchObject({ x: 0, w: 50, due: 50 });
    // due the day it is made: still seen; made after the last day: at the end, not beyond it
    expect(barOf({ date: d('2025-06-23'), due: d('2025-06-23') }, june)).toMatchObject({ x: 50, w: 3, due: 53 });
    expect(barOf({ date: d('2025-09-10'), due: d('2025-10-10') }, june)).toMatchObject({ x: 97, w: 3, due: 100 });
    // begun and due before the first day: a stub at the left, its delay up to today
    const old = barOf({ date: d('2025-01-10'), due: d('2025-02-10') }, june);
    expect([old.x, old.w, old.due + old.late]).toEqual([0, 3, place(june.as_of, june)]);
  });

  test('F4.72 the parts of amounts, for lengths only', () => {
    expect([share(a('2400.00'), a('4800.00')), share(a('0.00'), a('4800.00')), share(a('1.00'), a('3.00'))]).toEqual([50, 0, 33]);
    expect(weight(a('0.00'))).toBeGreaterThan(0);
  });
});

describe('one invoice\'s own bar', () => {
  const dots: IsoDate[] = [];
  const day = { date: d('2025-04-25'), due: d('2025-06-24'), as_of: d('2025-06-29'), late: null, dots };
  test('F4.79 to its due date; today while it is late, with room for how late; its last payment', () => {
    expect([lifeOf(day).due, lifeOf(day).end]).toEqual([100, 100]);
    const late = lifeOf({ ...day, late: 5 });
    expect([late.end, late.due < late.end, late.due > 80]).toEqual([88, true, true]);
    const after = lifeOf({ ...day, dots: [d('2025-07-24')] });
    expect([after.end, Math.round(after.due), after.at(d('2025-07-24'))]).toEqual([100, 67, 100]);
  });

  test('F4.79 due the day it is made, or paid before it (an advance): never off the bar', () => {
    const one = lifeOf({ ...day, due: day.date });
    expect([one.due, one.end]).toEqual([100, 100]);
    expect(lifeOf({ ...day, dots: [d('2025-01-01')] }).at(d('2025-01-01'))).toBe(0);
  });
});

describe('a sale as it is typed', () => {
  const company = { name: 'Us', address: null, city: null, ice: null, if_number: null, rc_number: null, tp_number: null, capital: null };
  const form: InvoiceForm = { today: d('2025-06-29'), company, customers: [], accounts: [{ number: '7111', label: 'Goods' }, { number: '7124', label: 'Services' }], account_no: '7111',
    tax_codes: [{ code: 'T10', label: '10 %' }, { code: 'T20', label: '20 %' }] };
  const row = (more: Partial<TypedRow>): TypedRow => ({ ...blankRow(form), ...more });
  const typed = (more: Partial<Typed>): Typed => ({ ...newInvoice(form), customer: { id: 'c1', text: 'Souk' }, ...more });

  test('F4.77 a new one: today, 7111, one empty line at T20', () => {
    const t = newInvoice(form);
    expect([t.date, t.due, t.account.id, t.rows.length, t.rows[0]?.tax.id]).toEqual(['29/06/2025', null, '7111', 1, 'T20']);
    expect(invoiceOf(t)).toBeNull();
  });

  test('F4.78 the lines that can be read go, as text; nothing can be made while one is left out', () => {
    const rows = [row({ what: ' Chairs ', quantity: '2,5', price: '1 450,5', discount: '10 %' }), row({ what: 'Delivery' }), row({})];
    const read = invoiceOf(typed({ rows }));
    expect(read?.invoice).toEqual({ kind: 'sale', party_id: 'c1', invoice_date: '2025-06-29', due_date: null, notes: null,
      items: [{ description: 'Chairs', quantity: '2.5', unit_price: '1450.5', discount_pct: '10', tva_code: 'T20', account_no: '7111' }] });
    expect([read?.keys, read?.whole]).toEqual([[rows[0]?.key], false]);
    expect(invoiceOf(typed({ rows: rows.slice(0, 1), due: '31/02/2025' }))?.whole).toBe(false);
    expect(invoiceOf(typed({ rows: rows.slice(0, 1), date: '31/02/2025' }))).toBeNull();
  });

  test('F4.77 one account per line once asked for', () => {
    const rows = [row({ what: 'a', price: '1', account: { id: '7124', text: '7124' } }), row({ what: 'b', price: '1' })];
    expect(invoiceOf(typed({ rows, split: true }))).toMatchObject({ whole: false, invoice: { items: [{ account_no: '7124' }] } });
    expect(invoiceOf(typed({ rows }))).toMatchObject({ whole: true, invoice: { items: [{ account_no: '7111' }, { account_no: '7111' }] } });
  });

  test('G2 a quantity up to 3 decimals, a percentage up to 2', () => {
    expect([numberArg('1 200,125', 3), numberArg('12,5 %', 2), numberArg('', 3), numberArg('1,2345', 3), numberArg('-1', 3), numberArg('x', 3)]).toEqual(['1200.125', '12.5', null, undefined, undefined, undefined]);
  });

  test('F4.80 a draft taken up again is unchanged until something is typed', () => {
    const o = { party: { id: 'c1', name: 'Souk' }, date: d('2025-06-24'), due: d('2025-08-23'), days: 60, terms: 60, notes: null, draft: { version: 3 },
      items: [{ description: 'Goods', quantity: '1', unit_price: a('5300.00'), discount_pct: '0', tva_code: 'T20', account_no: '7111', account: 'Goods', ht: a('5300.00') }] } as unknown as Opened;
    const t = openedInvoice(o, form);
    expect([t.version, t.due, t.split, t.rows[0]?.price, t.rows.length]).toEqual([3, null, false, '5 300,00', 2]);
    expect(isChanged(t, openedInvoice(o, form))).toBe(false);
    expect(isChanged({ ...t, notes: 'Thanks' }, openedInvoice(o, form))).toBe(true);
    expect(isChanged({ ...t, rows: t.rows.slice(0, 1).map((r) => ({ ...r, price: '5 500,00' })) }, openedInvoice(o, form))).toBe(true);
  });
});

describe('a payment as it is typed', () => {
  const form: PaymentForm = { today: d('2025-06-29'), letter: 'C', journals: [] };
  const typed = (more: Partial<TypedPayment>): TypedPayment => ({ ...newPayment(form), reference: ' VIR 1 ', ...more });

  test('F4.81 a new one: today, a transfer, its amount and its journal the database\'s to say; not whole without its proof', () => {
    expect(paymentOf(newPayment(form), 'i1')).toEqual({ whole: false, payment: { invoice_id: 'i1', amount: null, date: '2025-06-29', method: 'transfer', reference: null, journal: null, lines: [] } });
    expect(paymentOf(typed({}), 'i1')).toMatchObject({ whole: true, payment: { reference: 'VIR 1' } });
  });

  test('F4.27 cash has no proof, and what was typed of another is not sent', () => {
    expect(paymentOf(typed({ method: 'cash' }), 'i1')).toMatchObject({ whole: true, payment: { method: 'cash', reference: null } });
  });

  test('F4.83 the invoices typed on go as they are; what cannot be read holds it back', () => {
    const lines = { a: { pay: false, amount: null }, b: { pay: true, amount: '1 200,5' }, c: { pay: true, amount: '' } };
    expect(paymentOf(typed({ amount: '10 000', lines }), 'i1')).toMatchObject({ whole: true, payment: { amount: '10000', lines: [
      { invoice_id: 'a', pay: false, amount: null }, { invoice_id: 'b', pay: true, amount: '1200.5' }, { invoice_id: 'c', pay: true, amount: null }] } });
    expect(paymentOf(typed({ amount: '1,2,3' }), 'i1').whole).toBe(false);
    expect(paymentOf(typed({ date: '31/02/2025' }), 'i1').whole).toBe(false);
    expect(paymentOf(typed({ lines: { b: { pay: true, amount: 'x' } } }), 'i1').whole).toBe(false);
  });
});

describe('a credit note as it is typed', () => {
  const items = [{ unit_price: a('450.00') }, { unit_price: a('300.00') }, { unit_price: a('10.00') }];
  const form = (kind: 'sale' | 'purchase', more: Partial<CreditForm> = {}): CreditForm => ({ today: d('2025-06-29'), note: null, invoice: { kind, items } as unknown as Opened, lines: [
    { line_no: 1, left: a('4050.00'), quantity: '9', price: a('450.00') }, { line_no: 2, left: a('500.00'), quantity: '4', price: a('125.00') }, { line_no: 3, left: a('0.00'), quantity: null, price: null }], ...more });
  const with_ = (f: CreditForm, rows: [string, string | null][]) => creditOf({ ...openedCredit(f), rows: rows.map(([quantity, price]) => ({ quantity, price })) }, f);

  test('F4.84 nothing credited yet: nothing to ask; a line with a quantity goes at the invoice\'s price until another is typed', () => {
    const f = form('sale');
    expect(creditOf(openedCredit(f), f)).toBeNull();
    expect(with_(f, [['3', null], ['0', null], ['1,5', '100']])).toEqual({ whole: true, note: { invoice_date: '2025-06-29', notes: null, items: [{ line_no: 1, quantity: '3' }, { line_no: 3, quantity: '1.5', unit_price: '100' }] } });
  });

  test('F4.85 a price without its quantity, or one that cannot be read, holds it back', () => {
    const f = form('sale');
    expect(with_(f, [['3', null], ['', '100'], ['', null]])?.whole).toBe(false);
    expect(with_(f, [['3', null], ['x', null], ['', null]])?.whole).toBe(false);
  });

  test('F4.84 what is left of each line, a line with nothing left empty', () => {
    expect(creditAll(form('sale'))).toEqual([{ quantity: '9', price: null }, { quantity: '4', price: '125,00' }, { quantity: '', price: null }]);
  });

  test('F4.5 a supplier\'s waits for its number', () => {
    const f = form('purchase');
    expect(with_(f, [['3', null], ['', null], ['', null]])).toMatchObject({ whole: false, note: { supplier_number: null } });
    expect(creditOf({ ...openedCredit(f), number: ' AV-7 ', rows: [{ quantity: '3', price: null }] }, f)).toMatchObject({ whole: true, note: { supplier_number: 'AV-7' } });
  });

  test('F4.84 one taken up again is unchanged until something is typed', () => {
    const f = form('sale', { note: { id: 'n', date: d('2025-06-27'), notes: 'Broken', supplier_number: null, piece_ref: 'INV-000021', document_id: null, items: [{ line_no: 2, quantity: '2.5', unit_price: a('100.00') }],
      draft: { id: 'd', version: 4, status: 'rejected', mine: true, reason: 'No', by: null } } });
    const t = openedCredit(f);
    expect([t.version, t.date, t.rows]).toEqual([4, '27/06/2025', [{ quantity: '', price: null }, { quantity: '2,5', price: '100,00' }, { quantity: '', price: null }]]);
    expect(isCreditChanged(t, openedCredit(f))).toBe(false);
    expect(isCreditChanged({ ...t, notes: 'Late' }, openedCredit(f))).toBe(true);
  });
});
