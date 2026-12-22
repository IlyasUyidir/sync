// F4.72: the places of the timeline.
import { describe, expect, test } from 'vitest';
import type { Amount, IsoDate } from '../../core/format';
import { barOf, monthsOf, place, share, weight } from './timeline';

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
