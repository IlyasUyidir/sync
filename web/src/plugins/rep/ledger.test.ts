import { expect, test } from 'vitest';
import type { Amount } from '../../core/format';
import { wide } from './Ledger';

test('F7-34 the longest month takes all the room, a small one can still be seen, nothing draws nothing', () => {
  const m = (s: string) => s as unknown as Amount;
  expect([wide(m('47040.00'), 4704000), wide(m('6000.00'), 4704000), wide(m('1.00'), 4704000), wide(m('0.00'), 4704000)]).toEqual([280, 36, 3, 0]);
});
