import { useSyncExternalStore } from 'react';
import { currentEpoch } from '../api/client';
import { isDirty, type Work } from './draft';

// F3.7, F1.5: the draft being written, kept while other screens show and dropped with the session, so a page opened
// meanwhile never loses what was typed, and a save answered meanwhile is not saved a second time.
let desk: { epoch: number; work: Work | null } = { epoch: -1, work: null };
const subs = new Set<() => void>();

const current = () => (desk.epoch === currentEpoch() ? desk.work : null);


// a page closed or reloaded would lose what is not saved, whatever screen shows: the browser asks first
window.addEventListener('beforeunload', (e) => {
  const work = current();
  if (work && isDirty(work)) e.preventDefault();
});

export function putWork(f: (w: Work | null) => Work | null): void {
  desk = { epoch: currentEpoch(), work: f(current()) };
  subs.forEach((s) => { s(); });
}

function subscribe(f: () => void): () => void {
  subs.add(f);
  return () => { subs.delete(f); };
}

export function useWork(): Work | null {
  return useSyncExternalStore(subscribe, current);
}
