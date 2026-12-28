// F4.80, F4.81, F4.84, F5.45, C4.13: what is typed and not in the books yet, by what it is for (an invoice, a bank line, a party), kept outside
// the screen while another one shows; it goes with the session (F1.5).
import { useSyncExternalStore } from 'react';
import { currentEpoch } from './api/client';

export type Kept<T> = {
  /** Changes what is typed under a key: what it holds now, else `blank`; null: nothing is kept under it any more. */
  change: (key: string, f: (t: T) => T | null, blank?: T) => void;
  drop: (key: string) => void;
  use: () => ReadonlyMap<string, T>;
};

export function keep<T>(): Kept<T> {
  const nothing: ReadonlyMap<string, T> = new Map();
  let desk: { epoch: number; kept: ReadonlyMap<string, T> } = { epoch: -1, kept: nothing };
  const subs = new Set<() => void>();
  const current = () => (desk.epoch === currentEpoch() ? desk.kept : nothing);
  const change: Kept<T>['change'] = (key, f, blank) => {
    const t = current().get(key) ?? blank;
    if (!t) return;
    const next = f(t);
    const kept = new Map(current());
    if (next) kept.set(key, next); else kept.delete(key);
    desk = { epoch: currentEpoch(), kept };
    subs.forEach((s) => { s(); });
  };
  const subscribe = (f: () => void) => { subs.add(f); return () => { subs.delete(f); }; };
  // a page closed or reloaded would lose what was typed: the browser asks first
  window.addEventListener('beforeunload', (e) => {
    if (current().size) e.preventDefault();
  });
  return { change, drop: (key) => { change(key, () => null); }, use: () => useSyncExternalStore(subscribe, current) };
}
