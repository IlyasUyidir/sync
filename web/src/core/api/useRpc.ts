import { useEffect, useState, useSyncExternalStore } from 'react';
import { ApiError, currentEpoch, rpc, type Schema } from './client';

// P8.7: one fetch per query while the screen shows it; an action that changes the books calls `refetch`, a tab told of
// another tab's change `reread`, a change of session `invalidate`.
// A query with arguments (a filtered list, one entry) is cached under them while a component shows it, so what is read
// again after a change is what shows.
type Args = Record<string, unknown>;
type Answer = { value: unknown } | { error: unknown };
// `now`: the answer that shows; `next`: one that came during a read of the books, shown when the read ends; `asked`: the
// request whose answer is awaited (an answer to an earlier one is dropped)
type Entry = { schema: Schema; name: string; args: Args | undefined; now?: Answer; next?: Answer; asked: object | null };
const cache = new Map<string, Entry>();
// how many components show each query
const shown = new Map<string, number>();
const listeners = new Set<() => void>();
// a read of the books under way: every query of the cache is asked again, and all their answers show together
let reading: { done: Promise<void>; end: () => void } | null = null;

const keyOf = (schema: Schema, name: string, args?: Args) => (args ? `${schema}.${name}?${JSON.stringify(args)}` : `${schema}.${name}`);
const notify = () => { listeners.forEach((l) => l()); };

function ask(key: string, e: Entry): void {
  const request = {};
  const sent = currentEpoch();
  e.asked = request;
  delete e.next;
  const take = (a: Answer) => {
    // dropped, or asked again since: the newer answer is the one that counts
    if (cache.get(key) !== e || e.asked !== request) return;
    e.asked = null;
    // F1.5: an answer for a session that has ended changes nothing
    if (sent === currentEpoch()) {
      if (reading) e.next = a;
      else e.now = a;
    }
    if (reading) endRead();
    else notify();
  };
  rpc(e.schema, e.name, e.args).then((value) => { take({ value }); }, (error: unknown) => { take({ error }); });
}

/** The read ends once every query of the cache has its answer: those that came with it show, together. */
function endRead(): void {
  const r = reading;
  if (!r || [...cache.values()].some((e) => e.asked !== null)) return;
  for (const e of cache.values()) {
    if (e.next) e.now = e.next;
    delete e.next;
  }
  reading = null;
  r.end();
  notify();
}

/** A query asked for during a read belongs to it: the read ends with its answer too. */
function load(schema: Schema, name: string, args?: Args): Entry {
  const key = keyOf(schema, name, args);
  let e = cache.get(key);
  if (!e) {
    e = { schema, name, args, asked: null };
    cache.set(key, e);
    ask(key, e);
  }
  return e;
}

/** A component shows a query until the function returned is called. A query with arguments that nothing shows any more is
 * dropped, once the components that change together have settled; a read no longer waits for it. */
function show(key: string): () => void {
  shown.set(key, (shown.get(key) ?? 0) + 1);
  return () => {
    const n = (shown.get(key) ?? 1) - 1;
    if (n > 0) { shown.set(key, n); return; }
    shown.delete(key);
    queueMicrotask(() => {
      if (shown.has(key) || !cache.get(key)?.args) return;
      cache.delete(key);
      endRead();
    });
  };
}

/** P8.7, F1.5: a change of session; nothing read before it shows again, and a read still under way is no longer waited for. */
export function invalidate(): void {
  const r = reading;
  reading = null;
  cache.clear();
  r?.end();
  notify();
}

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
  while (reading !== null) await reading.done;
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
 * the new (P8.3): an answer still awaited from before is dropped, a query first asked for meanwhile waits with the others,
 * and one nothing shows any more is not waited for. A change during a read asks every query again; both end together.
 * Resolves once the new answers show, or the session changed; never rejects (a failed read shows as the screen's error).
 * Tells no one. */
export function reread(): Promise<void> {
  if (!reading) {
    let end: () => void = () => undefined;
    const done = new Promise<void>((resolve) => { end = resolve; });
    reading = { done, end };
  }
  const { done } = reading;
  for (const [key, e] of cache) ask(key, e);
  notify();
  endRead();
  return done;
}

/** The value a query shows now, outside a component (undefined while it loads or after an error). */
export function peek<T>(schema: Schema, name: string, args?: Args): T | undefined {
  const now = cache.get(keyOf(schema, name, args))?.now;
  return now && 'value' in now ? now.value as T : undefined;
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
  const { now } = load(schema, name, args);
  if (!now) return undefined;
  if ('value' in now) return now.value as T;
  // a 401 has already signed the session out (P8.5): the sign-in page replaces the screen
  if (now.error instanceof ApiError && now.error.status === 401) return undefined;
  throw now.error;
}
