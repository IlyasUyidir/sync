import { expect, test } from 'vitest';
import type { IsoDate } from '../../core/format';
import { blockName } from './names';
import { openingLine, type Opened } from './Opening';
import { yearLine, type Month } from './Year';

const d = (s: string) => s as IsoDate;
const months = (open: number[]): Month[] => Array.from({ length: 12 }, (_, i) => ({ id: i, starts_on: d(`2025-${String(i + 1).padStart(2, '0')}-01`), status: open.includes(i + 1) ? 'open' : 'closed', closed_at: null, closed_by: null }));

test('F8-28 the year says what still keeps it open', () => {
  expect([yearLine('2025', months([12]), 2, d('2026-01-05')), yearLine('2025', months([11, 12]), 3, d('2026-01-05')), yearLine('2025', months([]), 1, d('2026-01-05')), yearLine('2025', months([]), 0, d('2026-01-05')), yearLine('2025', months([6, 7, 8]), 5, d('2025-06-29'))])
    .toEqual(['December is still open', '2 months are still open', 'Every month is closed', '2025 can close', '2025 is under way']);
});

test('F8-34 the opening entries: whose turn it is, and the names of their blocks', () => {
  const o = (status: string | null, draft_id: string | null = 'x'): Opened => ({ year: '2026', draft_id, entry_id: null, status, date: null, reason: null });
  expect([openingLine(o('submitted'), true)('2025'), openingLine(o('submitted'), false)('2025'), openingLine(o('posted'), true)('2025'), openingLine(o('rejected'), true)('2025'), openingLine(o(null, null), true)('2025')])
    .toEqual(['2026 waits for your stamp', '2026 waits for its stamp', '2026 starts where 2025 ended', 'The opening entries were sent back', '2026 starts from nothing']);
  expect([blockName('28', 'x', '2025', false), blockName('result', 'x', '2025', false), blockName('result', 'x', '2025', true), blockName('3467', 'Créances', '2025', true)]).toEqual(['Depreciation', 'Result of 2025', 'Loss of 2025', 'Créances']);
});
