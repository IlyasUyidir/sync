import { describe, expect, test } from 'vitest';
import { parseJson } from './api/client';
import { formatAmount, formatStamp, type Amount } from './format';

describe('amounts', () => {
  test('P8-2 adding two Amount values is a type error', () => {
    const a = '1.00' as unknown as Amount;
    // @ts-expect-error P8-2: an Amount has no arithmetic (P8.3)
    const sum = a + a;
    expect(typeof sum).toBe('string');
  });

  test('an amount keeps the text the database wrote, counts stay numbers', () => {
    expect(parseJson('{"total": 6790.20, "zero": 0.00, "count": 2, "big": 12345678901234.56}'))
      .toEqual({ total: '6790.20', zero: '0.00', count: 2, big: '12345678901234.56' });
    expect(parseJson('{"whole": 9007199254740993}')).toEqual({ whole: '9007199254740993' });
  });

  test('G2.1 an amount shows as 2 700,00, a negative as −2 700,00', () => {
    const f = (s: string, sign = false) => formatAmount(s as unknown as Amount, sign);
    expect([f('2700.00'), f('-430.20'), f('0.00'), f('6790.2'), f('1234567.05'), f('15120.00', true)])
      .toEqual(['2 700,00', '−430,20', '0,00', '6 790,20', '1 234 567,05', '+15 120,00']);
  });

  test('G3.2 a real-clock time shows in Africa/Casablanca', () => {
    expect(formatStamp('2025-06-29T13:23:07.5+00:00')).toBe('29/06/2025 14:23');
    expect(formatStamp('2025-06-01T23:30:00+00:00')).toBe('02/06/2025 00:30');
  });
});
