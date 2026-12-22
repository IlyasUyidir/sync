// F2.9, F2.28 to F2.30: what is typed for a paper, what the suggestion fills, and the call it makes.
import { afterEach, beforeEach, describe, expect, test } from 'vitest';
import { setToken } from '../../core/api/client';
import type { Amount, IsoDate } from '../../core/format';
import type { Form, Template } from '../../core/journal/draft';
import { applyLike, blankPaper, changePaper, clearPaper, isLike, isStarted, kindName, kindsOf, makeCall, putPaper, toKind, totalMatches, type Typed } from './desk';

const credit: Template = { code: 'PUR_EXP', label: 'Purchase, expense', journal: 'ACH', kind: 'purchases', items: true, party: 'supplier', tva: true,
  accounts: [{ param: 'expense', prefix: '6' }], debit: ['6…', '34552'], credit: ['4411'] };
const cash: Template = { ...credit, code: 'PUR_CASH', label: 'Purchase paid in cash', journal: 'CAI', kind: 'cash', credit: ['5161'] };
const asset: Template = { ...credit, code: 'PUR_ASSET', label: 'Purchase, fixed asset', accounts: [{ param: 'asset', prefix: '2' }], debit: ['2…', '34551'], credit: ['4481'] };
const fee: Template = { ...credit, code: 'BANK_FEE', label: 'Bank fee', journal: 'BQ', kind: 'bank', party: null, accounts: [] };
const gift: Template = { ...credit, code: 'GIFT', label: 'Gift', items: false, tva: false };
const form: Form = {
  today: '2025-06-29' as IsoDate, journals: [], accounts: [{ number: '6122', label: 'Fournitures' }, { number: '6125', label: 'Électricité' }, { number: '2355', label: 'Matériel' }],
  parties: [{ id: 'p1', name: 'Al Baraka Market', kind: 'supplier', ice: '008194530000810' }], tax_codes: [{ code: 'T20', label: '20 %' }, { code: 'T14', label: '14 %' }],
  templates: [credit, asset, cash, fee, gift],
};
const kinds = kindsOf(form, ['PUR_EXP', 'PUR_CASH', 'PUR_ASSET', 'BANK_FEE', 'GIFT', 'GONE']);
const account = (t: Typed) => Object.values(t.step.items[0]?.accounts ?? {})[0]?.id ?? null;
const full = (kind = credit): Typed => {
  const t = blankPaper(kind, form);
  return { ...t, step: { ...t.step, date: '23/06/2025', piece: ' F-1 ', party: { id: 'p1', text: 'Al Baraka Market' },
    items: t.step.items.map((i) => ({ ...i, amount: '2 250,00', accounts: kind.accounts[0] ? { [kind.accounts[0].param]: { id: kind === asset ? '2355' : '6122', text: 'x' } } : {} })) } };
};

beforeEach(() => { setToken('a.b.c'); });
afterEach(() => { setToken(null); });

describe('what is typed for a paper', () => {
  test('F2.9 a matching hand-picked account stays put across two suggestions', () => {
    const same = applyLike(full(), { template_code: 'PUR_EXP', account_no: '6122', based_on: 2 }, kinds, form);
    const next = applyLike(same, { template_code: 'PUR_EXP', account_no: '6125', based_on: 3 }, kinds, form);
    expect(account(next)).toBe('6122');
    // one the suggestion filled gives way
    const own = applyLike(blankPaper(credit, form), { template_code: 'PUR_EXP', account_no: '6122', based_on: 2 }, kinds, form);
    expect(account(applyLike(own, { template_code: 'PUR_EXP', account_no: '6125', based_on: 3 }, kinds, form))).toBe('6125');
  });

  test('F2.28 a hidden party neither goes to the bank fee nor holds it up', () => {
    const t = full();
    for (const party of [t.step.party, { id: null, text: 'No match' }]) {
      const bank = toKind({ ...t, step: { ...t.step, party } }, fee, form);
      expect(makeCall(fee, bank, form, 'doc')?.params).toMatchObject({ party_id: null });
    }
  });

  test('F2.28 the kind already picked changes nothing typed', () => {
    const t = full();
    const half = { ...t, step: { ...t.step, items: t.step.items.map((i) => ({ ...i, accounts: { expense: { id: null, text: '612' } } })) } };
    expect(toKind(half, credit, form)).toBe(half);
  });

  test('F2.28 the TVA code alone marks a paper started', () => {
    const t = blankPaper(credit, form);
    expect(isStarted({ ...t, step: { ...t.step, items: t.step.items.map((i) => ({ ...i, tax: { text: 'T14', id: 'T14' } })) } })).toBe(true);
  });

  test('F2.25 the kinds in the database’s order, named as the screen names them; one it does not describe is left out', () => {
    expect(kinds.map(kindName)).toEqual(['On credit', 'In cash', 'Equipment', 'Bank fee', 'Gift']);
  });

  test('F2.9 the suggestion fills the kind and the account, but not what was picked or typed by hand', () => {
    const t = applyLike(blankPaper(credit, form), { template_code: 'PUR_CASH', account_no: '6122', based_on: 2 }, kinds, form);
    expect([t.step.code, t.step.journal, account(t), t.like?.n, isLike(t)]).toEqual(['PUR_CASH', 'CAI', '6122', 2, true]);
    // another supplier: its own account in place of the one filled; without a suggestion, none
    expect(account(applyLike(t, { template_code: 'PUR_CASH', account_no: '6125', based_on: 3 }, kinds, form))).toBe('6125');
    const none = applyLike(t, { template_code: null, account_no: null, based_on: 0 }, kinds, form);
    expect([account(none), none.like, isLike(none)]).toEqual([null, null, false]);
    // the kind it filled goes with it, to the one before; not a kind picked by hand since
    expect([none.step.code, none.step.journal]).toEqual(['PUR_EXP', 'ACH']);
    const other = applyLike(t, { template_code: 'PUR_ASSET', account_no: null, based_on: 1 }, kinds, form);
    expect([other.step.code, applyLike(other, { template_code: null, account_no: null, based_on: 0 }, kinds, form).step.code]).toEqual(['PUR_ASSET', 'PUR_EXP']);
    expect(applyLike({ ...t, chosen: true }, { template_code: null, account_no: null, based_on: 0 }, kinds, form).step.code).toBe('PUR_CASH');
    // typed by hand
    const mine = applyLike(full(), { template_code: 'PUR_EXP', account_no: '6125', based_on: 3 }, kinds, form);
    expect([account(mine), isLike(mine)]).toEqual(['6122', false]);
    const picked = applyLike({ ...blankPaper(asset, form), chosen: true }, { template_code: 'PUR_EXP', account_no: '6122', based_on: 3 }, kinds, form);
    expect([picked.step.code, account(picked), picked.like]).toEqual(['PUR_ASSET', null, null]);
    // a kind no item makes, an account the form does not have
    expect(applyLike(full(), { template_code: 'CUST_ADVANCE', account_no: null, based_on: 3 }, kinds, form).like).toBeNull();
    const gone = applyLike(blankPaper(credit, form), { template_code: 'PUR_EXP', account_no: '6999', based_on: 1 }, kinds, form);
    expect([account(gone), isLike(gone)]).toEqual([null, true]);
  });

  test('F2.28 another kind keeps the amounts, the code and an account it takes', () => {
    const base = full();
    const t: Typed = { ...base, total: '2700', step: { ...base.step, items: base.step.items.flatMap((i) => [{ ...i, tax: { id: 'T14', text: 'T14' } }, { ...i, key: 99 }]) } };
    const c = toKind(t, cash, form);
    expect([c.step.journal, c.step.piece, c.total, account(c), c.step.items.map((i) => [i.amount, i.tax.id])]).toEqual(['CAI', ' F-1 ', '2700', '6122', [['2 250,00', 'T14'], ['2 250,00', 'T20']]]);
    expect(account(toKind(t, asset, form))).toBeNull();
    expect(toKind(t, fee, form).step.items.map((i) => i.accounts)).toEqual([{}, {}]);
    expect(toKind(t, gift, form).step.items).toHaveLength(1);
  });

  test('F2.28 kept for each paper, started once a word is typed, and gone with the session', () => {
    const seen: (string | undefined)[] = [];
    putPaper('a', blankPaper(credit, form));
    changePaper('a', (t) => { seen.push(t.step.code); return { ...t, total: '1' }; });
    changePaper('b', (t) => { seen.push('b'); return t; });
    changePaper('b', (t) => { seen.push(t.step.code); return t; }, blankPaper(cash, form));
    expect(seen).toEqual(['PUR_EXP', 'PUR_CASH']);
    clearPaper('b');
    changePaper('b', (t) => { seen.push('again'); return t; });
    setToken(null);
    setToken('d.e.f');
    changePaper('a', (t) => { seen.push('kept'); return t; });
    expect(seen).toHaveLength(2);
    expect([isStarted(undefined), isStarted(blankPaper(credit, form)), isStarted({ ...blankPaper(credit, form), total: '1' }), isStarted(full()),
      isStarted({ ...blankPaper(credit, form), adding: { name: '', ice: '', days: '60', city: 'Agadir' } })]).toEqual([false, false, true, true, true]);
  });
});

describe('the draft it makes', () => {
  test('F2.11, F2.20, F2.21 an invoice on credit, a plain draft otherwise; nothing while a field is missing', () => {
    const invoice = makeCall(credit, full(), form, 'doc');
    expect(invoice?.name).toBe('make_invoice');
    expect(invoice?.args).toEqual({ document_id: 'doc', invoice: { party_id: 'p1', invoice_date: '2025-06-23', supplier_number: 'F-1',
      items: [{ description: 'Fournitures', quantity: 1, unit_price: '2250.00', tva_code: 'T20', account_no: '6122' }] } });
    // F2.10: the lines are asked for the same amounts
    expect(invoice?.params).toMatchObject({ party_id: 'p1', date: '2025-06-23', items: [{ ht: '2250.00', tva_code: 'T20', accounts: { expense: '6122' } }] });
    const t = full(cash);
    const draft = makeCall(cash, { ...t, step: { ...t.step, label: ' Fuel ' } }, form, 'doc');
    expect(draft).toMatchObject({ name: 'make_draft', date: '2025-06-23', args: { document_id: 'doc', template_code: 'PUR_CASH', params: { journal: 'CAI', label: 'Fuel', piece_ref: 'F-1' } } });
    // C6.39: a kind without a party sends none, chosen or half typed
    const paid = toKind(full(), fee, form);
    expect(makeCall(fee, paid, form, 'doc')?.params).toMatchObject({ party_id: null });
    expect(makeCall(fee, { ...paid, step: { ...paid.step, party: { id: null, text: 'Banque' } } }, form, 'doc')).not.toBeNull();
    const f = full();
    expect(makeCall(credit, { ...f, step: { ...f.step, label: '  ' } }, form, 'doc')?.args).toEqual(invoice?.args);
    expect(makeCall(credit, { ...f, step: { ...f.step, label: ' Paper ' } }, form, 'doc')?.args).toMatchObject({ invoice: { items: [{ description: 'Paper' }] } });
    expect(makeCall(credit, { ...f, step: { ...f.step, party: { id: null, text: '' } } }, form, 'doc')).toBeNull();
    expect(makeCall(credit, { ...f, step: { ...f.step, date: '' } }, form, 'doc')).toBeNull();
    expect(makeCall(credit, { ...f, step: { ...f.step, items: f.step.items.map((i) => ({ ...i, amount: '2,250' })) } }, form, 'doc')).toBeNull();
  });

  test('F2.29 the paper’s total and the draft’s are compared as written', () => {
    const a = '2700.00' as unknown as Amount;
    expect([totalMatches('2 700', a), totalMatches('2700,0', a), totalMatches('2700,01', a), totalMatches('', a), totalMatches('2,700', a), totalMatches('2700', null)])
      .toEqual([true, true, false, null, null, null]);
  });
});
