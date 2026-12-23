import { afterEach, expect, test, vi } from 'vitest';
import { signedArg } from '../journal/JournalList';
import { changedIn, rebased } from '../page/parts';
import { MOST_ROWS, rpc } from './client';

afterEach(() => { vi.unstubAllGlobals(); });

test('P8-7 a list as long as the most rows of an answer is refused, never shown as whole', async () => {
  let rows = MOST_ROWS - 1;
  vi.stubGlobal('fetch', () => Promise.resolve(new Response(JSON.stringify(Array.from({ length: rows }, () => 1)))));
  expect(await rpc<number[]>('rep', 'x')).toHaveLength(MOST_ROWS - 1);
  rows += 1;
  await expect(rpc('rep', 'x')).rejects.toThrow('Too many lines to read at once');
});

test('P8-8 a balance typed may be below zero, with either minus', () => {
  expect(['−142,60', '-142.60', ' - 1 200', '142,6', '', '-0', '-', '−x', '1-2'].map(signedArg)).toEqual(['-142.60', '-142.60', '-1200', '142.6', null, '0', undefined, undefined, undefined]);
});

test('C4-10 a save sends what was typed, over what a colleague saved since', () => {
  const was = { ice: '1', phone: 'a' };
  const now = { ice: '2', phone: 'a' };
  const typed = rebased({ ice: '1', phone: 'b' }, was, now);
  expect(typed).toEqual({ ice: '2', phone: 'b' });
  expect(changedIn(typed, now)).toEqual(['phone']);
});
