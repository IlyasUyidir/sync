import { useEffect, useState } from 'react';
import { ApiError, rpc, type Schema } from './client';

// P8.7: one fetch per query while the screen shows it; an action that changes the books calls `invalidate`, and so does
// a change of session.
type Entry = { promise: Promise<unknown>; value?: unknown; error?: unknown };
const cache = new Map<string, Entry>();
const listeners = new Set<() => void>();

function load(schema: Schema, name: string): Entry {
  const key = `${schema}.${name}`;
  let e = cache.get(key);
  if (!e) {
    const entry: Entry = { promise: rpc(schema, name) };
    entry.promise.then((v) => { entry.value = v; }, (err: unknown) => { entry.error = err; })
      .finally(() => listeners.forEach((l) => l()));
    cache.set(key, entry);
    e = entry;
  }
  return e;
}

/** P8.7: a change of session; nothing read before it shows again. */
export function invalidate(): void {
  cache.clear();
  listeners.forEach((l) => l());
}

/** P8.7: after an action that changed the books, every query is read again; the screen keeps what it shows until the new
 * answer comes, so a moment plays on the new data rather than on a blank page. */
export function refetch(): void {
  for (const [key, old] of cache) {
    const [schema = 'core', name = ''] = key.split('.') as [Schema, string];
    const entry: Entry = { promise: rpc(schema, name), value: old.value };
    entry.promise.then((v) => { entry.value = v; entry.error = undefined; }, (err: unknown) => { entry.error = err; })
      .finally(() => listeners.forEach((l) => l()));
    cache.set(key, entry);
  }
}

/** The result of a database function without arguments, or undefined while it loads. */
export function useRpc<T>(schema: Schema, name: string): T | undefined {
  const [, tick] = useState(0);
  useEffect(() => {
    const l = () => tick((n) => n + 1);
    listeners.add(l);
    return () => { listeners.delete(l); };
  }, []);
  const e = load(schema, name);
  // a 401 has already signed the session out (P8.5): the sign-in page replaces the screen
  if (e.error instanceof ApiError && e.error.status === 401) return undefined;
  if (e.error) throw e.error;
  return e.value as T | undefined;
}
