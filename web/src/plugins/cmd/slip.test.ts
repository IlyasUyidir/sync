import { describe, expect, it } from 'vitest';
import type { Amount } from '../../core/format';
import { chosenOf, says, type Candidate } from './slip';

const m = (s: string) => s as unknown as Amount;
const c = (name: string, exact = false): Candidate => ({ id: name, name, kind: 'supplier', ice: null, city: 'Agadir', exact });
const r = (party_text: string, amount: string, ...party_candidates: Candidate[]) => ({ party_text, amount: m(amount), party_candidates });

describe('F10-25 whose the slip is', () => {
  it('the only one it can be, or the one of that very name', () => {
    expect(chosenOf([r('atlas', '10.00', c('Atlas Logistique'))], null, null)).toMatchObject({ kind: 'one', choice: { name: 'Atlas Logistique', amount: '10.00' } });
    expect(chosenOf([r('atlas', '10.00', c('Atlas', true), c('Atlas Trading'))], null, null)).toMatchObject({ kind: 'one', choice: { name: 'Atlas' } });
  });
  it('several, or two ways to read the amount: it asks, and never picks', () => {
    expect(chosenOf([r('atlas', '10.00', c('Atlas Trading'), c('Atlas Logistique'))], null, null)).toMatchObject({ kind: 'several', choices: [{ name: 'Atlas Trading' }, { name: 'Atlas Logistique' }] });
    expect(chosenOf([r('Atlas', '2700.00', c('Atlas', true)), r('Atlas 2', '700.00', c('Atlas 2', true))], null, null)).toMatchObject({ kind: 'several', choices: [{ amount: '2700.00' }, { amount: '700.00' }] });
  });
  it('the one picked, then the card just added, whatever its name became', () => {
    const two = [r('atlas', '10.00', c('Atlas Trading'), c('Atlas Logistique'))];
    expect(chosenOf(two, null, { typed: 'atlas', id: 'x', name: 'Atlas Trading', city: null, amount: m('10.00') })).toMatchObject({ kind: 'one', choice: { id: 'x' } });
    expect(chosenOf([r('zed', '10.00')], { id: 'n', name: 'Zed SARL' }, null)).toMatchObject({ kind: 'one', choice: { id: 'n', name: 'Zed SARL', amount: '10.00' } });
  });
  it('nobody by that name, and nobody written', () => {
    expect(chosenOf([r('zed', '10.00')], null, null)).toEqual({ kind: 'none', typed: 'zed' });
    expect([chosenOf(null, null, null), chosenOf([], null, null)]).toEqual([{ kind: 'unknown' }, { kind: 'unknown' }]);
  });
});

it('F10-26 a hit says what it is and where', () => {
  expect(says({ kind: 'party', id: '1', label: 'Acme', detail: 'supplier · 009001230000969 · Agadir' })).toEqual({ kind: 'Supplier', more: 'Agadir' });
  expect(says({ kind: 'party', id: '1', label: 'Acme', detail: 'customer · 009001230000969' })).toEqual({ kind: 'Customer', more: '' });
  expect(says({ kind: 'invoice', id: '1', label: 'F-1', detail: 'Acme · 10/06/2025 · open' })).toEqual({ kind: 'Invoice', more: 'Acme, 10/06/2025' });
  expect(says({ kind: 'entry', id: '1', label: 'BQ-1', detail: '2025 · 10/06/2025 · Rent' })).toEqual({ kind: 'Entry', more: '10/06/2025, Rent' });
});
