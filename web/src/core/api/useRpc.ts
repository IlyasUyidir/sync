import { useEffect, useState, useSyncExternalStore } from 'react';
import { ApiError, currentEpoch, rpc, type Schema } from './client';

// P8.7: one fetch per query while the screen shows it; an action that changes the books calls `refetch`, a tab told of
// another tab's change `reread`, a change of session `invalidate`.
// A query with arguments (a filtered list, one entry) is cached under them while a component shows it, so what is read
// again after a change is what shows.
type Args = Record<string, unknown>;
// `held`: first asked for while the books were being read again; its answer shows with theirs
type Entry = { promise: Promise<unknown>; value?: unknown; error?: unknown; args?: Args | undefined; held?: boolean };
const cache = new Map<string, Entry>();
// how many components show each query
const shown = new Map<string, number>();
const listeners = new Set<() => void>();

const keyOf = (schema: Schema, name: string, args?: Args) => (args ? `${schema}.${name}?${JSON.stringify(args)}` : `${schema}.${name}`);

function load(schema: Schema, name: string, args?: Args): Entry {
  const key = keyOf(schema, name, args);
  let e = cache.get(key);
  if (!e) {
    const entry: Entry = { promise: rpc(schema, name, args), args, held: reading !== null };
    entry.promise.then((v) => { entry.value = v; }, (err: unknown) => { entry.error = err; })
      .finally(() => listeners.forEach((l) => l()));
    cache.set(key, entry);
    e = entry;
  }
  return e;
}

/** A component shows a query until the function returned is called. A query with arguments that nothing shows any more is
 * dropped, once the components that change together have settled. */
function show(key: string): () => void {
  shown.set(key, (shown.get(key) ?? 0) + 1);
  return () => {
    const n = (shown.get(key) ?? 1) - 1;
    if (n > 0) { shown.set(key, n); return; }
    shown.delete(key);
    queueMicrotask(() => { if (!shown.has(key) && cache.get(key)?.args) cache.delete(key); });
  };
}

/** P8.7, F1.5: a change of session; nothing read before it shows again, and a read still under way is no longer waited for. */
export function invalidate(): void {
  reading = null;
  cache.clear();
  listeners.forEach((l) => l());
}

let reading: Promise<void> | null = null;
// P8.7: how the other tabs of the session hear that the books changed; set once by the session.
let tellOthers: () => void = () => undefined;

export function onBooksChanged(f: () => void): void {
  tellOthers = f;
}

/** P8.7: one write here was accepted, or may have been: the other tabs of the session are told now, so a tab closed before
 * the rest of its action ends never keeps the news from them. */
export function announce(): void {
  tellOthers();
}

/** P8.7: after an action that changed the books here: the other tabs of the session are told, and this one reads again. */
export function refetch(): Promise<void> {
  tellOthers();
  return reread();
}

/** P8.7: true from the moment a read of the books starts until its answers show: what the screen shows may be old, so
 * nothing acts on it. */
export function isReading(): boolean {
  return reading !== null;
}

/** P8.7: resolves once no read of the books is under way: a later step of an action waits for it, so it never acts on what
 * a read now under way may change. */
export async function settled(): Promise<void> {
  while (reading !== null) await reading;
}

function subscribe(f: () => void): () => void {
  listeners.add(f);
  return () => { listeners.delete(f); };
}

export function useReading(): boolean {
  return useSyncExternalStore(subscribe, isReading);
}

/** P8.7: every query is read again (after a change here, or one another tab of the session told). The screen keeps what it
 * shows until all the new answers have come, then shows them together, so no figure of the old read sits beside one of
 * the new (P8.3), a query first asked for meanwhile included; an answer for a session that has ended, or for a query
 * dropped or asked again meanwhile, is dropped (F1.5). Resolves once the new answers show, or
 * are dropped; never rejects (a failed read shows as the screen's error). Tells no one. */
export function reread(): Promise<void> {
  const asked = [...cache];
  const sent = currentEpoch();
  const settled = Promise.allSettled(asked.map(([key, { args }]) => {
    const [schema = 'core', name = ''] = key.split('?')[0]?.split('.') as [Schema, string];
    return rpc(schema, name, args);
  }));
  const mine: Promise<void> = settled.then((answers) => {
    // a later read began meanwhile: its answers are newer than these, and show when it ends; or the session changed
    if (reading !== mine) return reading ?? undefined;
    reading = null;
    if (sent !== currentEpoch()) {
      listeners.forEach((l) => l());
      return;
    }
    answers.forEach((a, i) => {
      const [key, was] = asked[i] ?? [];
      // a query dropped meanwhile is not brought back, and one asked again since has the newer answer
      if (key === undefined || cache.get(key) !== was) return;
      const args = was?.args;
      const entry: Entry = a.status === 'fulfilled'
        ? { promise: Promise.resolve(a.value), value: a.value, args }
        : { promise: Promise.reject(a.reason as Error), error: a.reason, args };
      entry.promise.catch(() => undefined);
      cache.set(key, entry);
    });
    for (const e of cache.values()) e.held = false;
    listeners.forEach((l) => l());
  });
  reading = mine;
  listeners.forEach((l) => l());
  return mine;
}

/** The value a query shows now, outside a component (undefined while it loads or after an error). */
export function peek<T>(schema: Schema, name: string): T | undefined {
  const e = cache.get(`${schema}.${name}`);
  return e && !e.error ? e.value as T : undefined;
}

/** The result of a database function, or undefined while it loads; with `args` null, nothing is read. */
export function useRpc<T>(schema: Schema, name: string, args?: Args | null): T | undefined {
  const [, tick] = useState(0);
  useEffect(() => {
    const l = () => tick((n) => n + 1);
    listeners.add(l);
    return () => { listeners.delete(l); };
  }, []);
  const key = args === null ? null : keyOf(schema, name, args);
  useEffect(() => (key === null ? undefined : show(key)), [key]);
  if (args === null) return undefined;
  const e = load(schema, name, args);
  if (e.held && isReading()) return undefined;
  // a 401 has already signed the session out (P8.5): the sign-in page replaces the screen
  if (e.error instanceof ApiError && e.error.status === 401) return undefined;
  if (e.error) throw e.error;
  return e.value as T | undefined;
}
