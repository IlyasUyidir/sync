import { useEffect, useRef, useSyncExternalStore } from 'react';
import { currentEpoch } from './api/client';

/** F10.12: what the command bar hands to the form of a screen, which fills its fields with it and nothing more (F10.2). */
export type Hand =
  | { to: 'payment'; invoice: string; amount: string; date: string; cash: boolean; lines: Record<string, { pay: boolean; amount: string | null }> }
  | { to: 'sale'; party: { id: string; text: string }; amount: string; code: string | null }
  | { to: 'template'; code: string; date: string; amount: string; party: { id: string; text: string } | null; tax?: string | undefined }
  | { to: 'account'; number: string; label: string }
  | { to: 'party'; id: string; name: string }
  | { to: 'new-party'; kind: 'customer' | 'supplier'; name: string; then: (id: string, name: string) => void };

let held: { epoch: number; hand: Hand } | null = null;
const subs = new Set<() => void>();
const tell = () => { subs.forEach((s) => { s(); }); };
const subscribe = (f: () => void) => { subs.add(f); return () => { subs.delete(f); }; };

/** Taken once, by the screen it is for, which may be open already; a hand not taken goes with the session (F1.5). */
export function give(hand: Hand): void {
  held = { epoch: currentEpoch(), hand };
  tell();
}

/** `ready`: the screen has what it needs to fill its form. */
export function useHand<K extends Hand['to']>(to: K, take: (hand: Extract<Hand, { to: K }>) => void, ready = true): void {
  const h = useSyncExternalStore(subscribe, () => held);
  const last = useRef(take);
  useEffect(() => { last.current = take; });
  useEffect(() => {
    if (!h || h !== held || h.hand.to !== to || !ready) return;
    held = null;
    tell();
    if (h.epoch === currentEpoch()) last.current(h.hand as Extract<Hand, { to: K }>);
  }, [h, to, ready]);
}

/** Is there a hand for this screen, not taken yet? What it needs is then asked for. */
export function useHanded(to: Hand['to']): boolean {
  return useSyncExternalStore(subscribe, () => held?.hand.to === to);
}
