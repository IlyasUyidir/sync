import { describe, expect, it } from 'vitest';
import { FORMS, parse, type Words } from './grammar';

const W: Words = {
  words: [['paid', 'supplier_payment'], ['payé', 'supplier_payment'], ['received', 'customer_payment'], ['reçu', 'customer_payment'], ['fee', 'bank_fee'], ['frais', 'bank_fee'], ['invoice', 'sale_invoice'], ['facture', 'sale_invoice']]
    .map(([word = '', action = '']) => ({ word, action: action as never })),
  codes: ['t20', 't10'],
};
const p = (t: string) => parse(t, W);
const command = (action: string, party_text: string | null, amount: string, more = {}) => ({ kind: 'command', action, party_text, amount, date: null, cash: false, code: null, ...more });

describe('F10.4 the grammar', () => {
  it('[F10-5] English and French give the same command', () => {
    expect(p('paid Atlas 2 700 28/06 cash')).toEqual(command('supplier_payment', 'Atlas', '2 700', { date: '28/06', cash: true }));
    expect({ ...p('payé Atlas 2 700 28/06 espèces') }).toEqual(p('paid Atlas 2 700 28/06 cash'));
    expect(p('  PAYE\u0301   Atlas  2700 ')).toEqual(command('supplier_payment', 'Atlas', '2700'));
  });
  it('[F10-8] an unknown first word is a search, a command word with a part missing is not', () => {
    expect(p('hello Atlas')).toEqual({ kind: 'search', text: 'hello Atlas' });
    expect(p('paye Atlas 100')).toEqual({ kind: 'search', text: 'paye Atlas 100' });
    expect([p('paid'), p('paid Atlas'), p('paid 2700'), p('fee'), p('fee Atlas 100'), p('invoice Acme T20')].map((x) => x.kind)).toEqual(['part', 'part', 'part', 'part', 'part', 'part']);
    expect(p('  ')).toEqual({ kind: 'empty' });
  });
  it('[F10-24] what is written so far is on the slip, and each example is whole', () => {
    expect(p('paid Atlas 28/06 cash')).toEqual({ kind: 'part', action: 'supplier_payment', party_text: 'Atlas', amount: null, date: '28/06', cash: true, code: null });
    expect(p('invoice 1 000 t20')).toEqual({ kind: 'part', action: 'sale_invoice', party_text: null, amount: '1 000', date: null, cash: false, code: 'T20' });
    expect(FORMS.map((f) => { const x = p(f.example); return x.kind === 'command' ? x.action : x.kind; })).toEqual(FORMS.map((f) => f.action));
  });
  it('[F10-18] the longest run that is an amount; what is left names the party', () => {
    expect(p('paid Atlas 2 300 700')).toEqual(command('supplier_payment', 'Atlas', '2 300 700'));
    expect(p('paid Atlas 2 2 700')).toEqual(command('supplier_payment', 'Atlas 2', '2 700'));
    expect(p('paid Garage 27 1200,50 today')).toEqual(command('supplier_payment', 'Garage 27', '1200,50', { date: 'today' }));
    expect(p('received Acme 2\u00a0700')).toEqual(command('customer_payment', 'Acme', '2 700'));
  });
  it('[F10-2] what was meant as an amount goes to the database as typed, which refuses it', () => {
    expect(p('paid Atlas 2,700.50')).toEqual(command('supplier_payment', 'Atlas', '2,700.50'));
    expect(p('paid Atlas -5')).toEqual(command('supplier_payment', 'Atlas', '-5'));
  });
  it('[F10-15] a sale takes a code, and keeps a date as one: the database says it takes none', () => {
    expect(p('invoice Acme 1000 t20')).toEqual(command('sale_invoice', 'Acme', '1000', { code: 'T20' }));
    expect(p('facture Acme 1000')).toEqual(command('sale_invoice', 'Acme', '1000'));
    expect(p('invoice Acme 1000 28/06')).toEqual(command('sale_invoice', 'Acme', '1000', { date: '28/06' }));
    expect(p('fee 100 31/05/2025')).toEqual(command('bank_fee', null, '100', { date: '31/05/2025' }));
  });
});
