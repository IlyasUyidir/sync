import { describe, expect, it } from 'vitest';
import { codeOf } from '../../plugins/close/ItemsPart';
import { percent } from '../../plugins/tva/files';
import { changes } from '../admin/AuditScreen';
import { rateArg } from './Rates';

describe('F1.15 what is typed in Settings, as the database takes it', () => {
  it('a rate in percent moves its point, never through a float', () => {
    expect(['20', '7', '12,5', '9.75', '0', '100', 'x', ''].map(rateArg)).toEqual(['0.2000', '0.0700', '0.1250', '0.0975', '0.0000', undefined, undefined, undefined]);
    expect(['0.2000', '0.07', '0.1250', '0.0000'].map((r) => percent(r as never))).toEqual(['20 %', '7 %', '12,5 %', '0 %']);
  });
  it('a checklist item has a code of letters, one of its own', () => {
    expect(codeOf('CNSS n° 2 payée', [])).toBe('cnss_n_payee');
    expect(codeOf('الكراء', [])).toBe('item');
    expect(codeOf('Rent', ['rent', 'rent_b'])).toBe('rent_b_b');
  });
  it('F1.19 only the fields that differ, null as nothing', () => {
    expect(changes({ a: 1, b: null, c: { x: 1 } }, { a: 1, b: 'y', c: { x: 2 } })).toEqual([{ field: 'b', was: '', is: 'y' }, { field: 'c', was: '{"x":1}', is: '{"x":2}' }]);
    expect(changes(null, { a: 1, b: null })).toEqual([{ field: 'a', was: '', is: '1' }]);
  });
});
