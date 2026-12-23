import { useSyncExternalStore } from 'react';

// F10.1: the bar is a plugin; the core only says when it opens, from the header's button or the keyboard.
let open = false;
const subs = new Set<() => void>();
export function showBar(on: boolean): void {
  if (open === on) return;
  open = on;
  subs.forEach((s) => { s(); });
}
export const useBar = () => useSyncExternalStore((f) => { subs.add(f); return () => { subs.delete(f); }; }, () => open);
