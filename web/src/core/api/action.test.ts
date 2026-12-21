// P8.7, C9.8, F3.11: when an action reads the books again, and that a later call never runs on a read under way.
import { afterEach, describe, expect, test, vi } from 'vitest';

const books = vi.hoisted(() => ({ reread: vi.fn(() => Promise.resolve()), settle: Promise.resolve() }));
vi.mock('./useRpc', () => ({
  announce: () => undefined,
  isReading: () => false,
  reread: books.reread,
  settled: () => books.settle,
}));
vi.mock('./client', async (actual) => ({ ...await actual<typeof import('./client')>(), currentEpoch: () => 1 }));

const { act } = await import('./action');
const { ApiError } = await import('./client');

afterEach(() => { books.reread.mockClear(); books.settle = Promise.resolve(); });

const refused = (code: string) => () => Promise.reject(new ApiError(409, code, 'Refused', code));

describe('act', () => {
  test('P8.7 a later call waits while the books are read again, then runs', async () => {
    let release: () => void = () => undefined;
    books.settle = new Promise<void>((r) => { release = r; });
    const order: string[] = [];
    const done = act('two-calls', [async () => { order.push('first'); }, async () => { order.push('second'); }], () => true);
    await new Promise((r) => setTimeout(r, 10));
    expect(order).toEqual(['first']);
    release();
    await done;
    expect(order).toEqual(['first', 'second']);
  });

  test('C9.8 a refusal saying the entry is already reversed reads the books again', async () => {
    await act('reverse', [refused('SYNC-ECR-11')], () => true);
    expect(books.reread).toHaveBeenCalledTimes(1);
  });

  test('F3.11 with refusalRereads any refusal reads the books again; without it, a refusal that is not stale does not', async () => {
    await act('validate', [refused('SYNC-PERM-02')], () => true);
    expect(books.reread).toHaveBeenCalledTimes(0);
    await act('validate', [refused('SYNC-PERM-02')], () => true, { refusalRereads: true });
    expect(books.reread).toHaveBeenCalledTimes(1);
  });
});
