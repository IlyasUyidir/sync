import { describe, expect, test } from 'vitest';
import type { Amount, IsoDate } from '../../core/format';
import { itemsOf, place, rises, spanName, written, type Item } from './desk';
import type { Row } from './types';

const m = (s: string) => s as unknown as Amount;
const d = (s: string) => s as IsoDate;

test('F5-55 a statement is named by what it covers', () => {
  expect([spanName(d('2025-01-02'), d('2025-01-31'), true), spanName(d('2025-06-01'), d('2025-06-27')), spanName(d('2025-05-28'), d('2025-06-03')), spanName(d('2025-06-28'), d('2025-06-28'))])
    .toEqual(['January', '1 to 27 June', '28 May to 3 Jun', '28 June']);
  expect(rises([m('30000.00'), m('130857.40'), m('0.00'), m('-65428.70')], 100)).toEqual([23, 100, 4, 50]);
});

describe('F5-47 a match by hand', () => {
  const rows: Row[] = [
    { side: 'statement', id: 1, date: d('2025-06-28'), label: 'VIR', ref: null, amount: m('-5160.00'), match: null },
    { side: 'statement', id: 2, date: d('2025-06-28'), label: 'CB', ref: null, amount: m('-10.00'), match: { kind: 'entry', entry_line_id: 9, entry_id: 3, ref: 'BQ-9', label: 'Taxi', date: d('2025-06-27'), days: 1 } },
    { side: 'books', id: 7, date: d('2025-06-26'), label: 'Nour', ref: 'BQ-7', amount: m('-3840.00'), entry_id: 1, days: 3 },
    { side: 'books', id: 8, date: d('2025-06-27'), label: 'Nour', ref: 'BQ-8', amount: m('-1320.00'), entry_id: 2, days: 2 },
  ];
  test('an entry a line seems to match can be picked on its own side', () => {
    expect(itemsOf(rows).map((i) => [i.key, i.ref])).toEqual([['statement1', null], ['statement2', null], ['books9', 'BQ-9'], ['books7', 'BQ-7'], ['books8', 'BQ-8']]);
  });
  test('what is picked fills its frame from the bottom, the rest stays in the list', () => {
    const { items, frame, height } = place(itemsOf(rows), new Set(['statement1', 'books7', 'books8']));
    const at = (key: string) => { const i = items.find((x) => x.key === key); return i && [i.up, i.y, i.h]; };
    expect([frame, at('statement1'), at('books7'), at('books8'), at('statement2'), at('books9')]).toEqual([240, [true, 62, 240], [true, 127, 175], [true, 63, 60], [false, 336, 54], [false, 336, 54]]);
    expect(height).toBe(414);
  });
  test('many small ones: each can still be read, and the frame grows', () => {
    const many: Item[] = Array.from({ length: 9 }, (_, n) => ({ key: `books${n}`, side: 'books', id: n, date: d('2025-06-01'), label: 'x', ref: null, amount: m(n === 0 ? '9000.00' : '1.00') }));
    const { items, frame } = place(many, new Set(many.map((i) => i.key)));
    expect(frame).toBe(428);
    expect(items.every((i) => i.h >= 44 && i.y >= 62 && i.y + i.h <= 62 + 428)).toBe(true);
  });
});

test('F5-45 a label in capitals is written as one', () => {
  expect([written('FRAIS CARTE'), written('Loyer Agadir')]).toEqual(['Frais carte', 'Loyer Agadir']);
});
