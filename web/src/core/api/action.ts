import { useEffect, useState, useSyncExternalStore } from 'react';
import { ApiError, currentEpoch } from './client';
import { announce, isReading, reread, settled, useReading } from './useRpc';
import { msg } from '../lang';

export type Said = { sentence: string; code: string };
/** The last action of the session: running, or ended on its first refusal, or with every call accepted. `moment`: every
 * call was accepted and the new answers show the action's part in sync (P9.6). */
export type Outcome = { action: string; busy: boolean; refused: Said | null; moment: boolean };

// C8.6, C8.7: what the screen showed has changed since it was read (another status, another version); C9.8: the entry
// was reversed meanwhile, or its reversal is pending; F4.71: the customer was reminded meanwhile, or has nothing overdue
// any more (paid meanwhile)
const STALE = new Set(['SYNC-ECR-09', 'SYNC-ECR-10', 'SYNC-ECR-11', 'SYNC-INV-23', 'SYNC-INV-24']);
const IDLE: Outcome = { action: '', busy: false, refused: null, moment: false };
// P8.7: no answer, a gateway's error without the database's code, or an answer the database did not write: the call may
// have been done. It is never sent again; the books are read again before anything can act on them.
const LOST: Said = { sentence: msg('No answer from the server: check the books before trying again'), code: '' };

const answered = (e: unknown): e is ApiError => e instanceof ApiError && !(e.status >= 500 && e.code === '');

function refusal(e: unknown): { said: Said; stale: boolean } {
  return answered(e) ? { said: { sentence: e.message, code: e.code }, stale: STALE.has(e.code) } : { said: LOST, stale: true };
}

/** F1.13: why a call that writes nothing gave no answer: the database's refusal, or `lost`. */
export function said(e: unknown, lost: string): Said {
  return answered(e) ? { sentence: e.message, code: e.code } : { sentence: lost, code: '' };
}

// The outcome belongs to the session (its epoch, F1.5), not to the screen that started it: it outlives that screen and the
// route's error page, and a new session starts without it. `shownBy`: the screen that showed it once it had ended.
let state: { epoch: number; outcome: Outcome; shownBy: object | null } = { epoch: -1, outcome: IDLE, shownBy: null };
const subs = new Set<() => void>();

function current(): Outcome {
  return state.epoch === currentEpoch() ? state.outcome : IDLE;
}

function publish(epoch: number, outcome: Outcome): void {
  if (epoch !== currentEpoch()) return;
  state = { epoch, outcome, shownBy: null };
  subs.forEach((f) => f());
}

function subscribe(f: () => void): () => void {
  subs.add(f);
  return () => { subs.delete(f); };
}

/** P8.4, C8.2: an action made of calls, one after the other; the first refusal stops the rest and is kept as the database
 * said it (F1.13). P8.7: the books are read again when a call was accepted, when the refusal says the screen showed what
 * no longer is, or when a call's answer was lost; the action stays busy until the new answers show, so nothing acts twice
 * on what was read before it. A later call waits while the books are read again (another tab's change), so it never runs
 * on a read under way. `closes` tells, on the new answers, whether the action's part is in sync. `refusalRereads`: any
 * refusal reads the books again (F3.11: a refused validation reloads the draft). An answer after the session ended
 * changes nothing and sends nothing more (F1.5). */
export async function act(action: string, calls: (() => Promise<unknown>)[], closes: () => boolean,
  { refusalRereads = false }: { refusalRereads?: boolean } = {}): Promise<void> {
  const epoch = currentEpoch();
  // P8.7: another tab changed the books and they are being read again: the screen may show what no longer is
  if (current().busy || isReading()) return;
  publish(epoch, { action, busy: true, refused: null, moment: false });
  let accepted = 0;
  let refused: Said | null = null;
  let stale = false;
  for (const [i, call] of calls.entries()) {
    if (i > 0) await settled();
    if (epoch !== currentEpoch()) return;
    try {
      await call();
      accepted += 1;
      if (epoch === currentEpoch()) announce();
    } catch (e) {
      ({ said: refused, stale } = refusal(e));
      // a lost answer: the write may have been done
      if (refused === LOST && epoch === currentEpoch()) announce();
      break;
    }
  }
  if (epoch !== currentEpoch()) return;
  if (refused) publish(epoch, { action, busy: true, refused, moment: false });
  // the other tabs were told of each write as it was accepted
  if (accepted > 0 || stale || (refused !== null && refusalRereads)) await reread();
  publish(epoch, { action, busy: false, refused, moment: refused === null && accepted === calls.length && closes() });
}

/** An action of this tab runs, or the books are being read again: nothing can act (P8.7). */
export function useBusy(): boolean {
  const acting = useSyncExternalStore(subscribe, () => current().busy);
  return useReading() || acting;
}

/** The outcome of the screen's actions (any action when absent) for the screen that shows it. An outcome that ended is
 * shown by one screen: once it has been in view, a screen opened after it starts clean, so a refusal or a moment is not
 * said twice. */
export function useOutcome(actions?: string | readonly string[]): Outcome {
  const o = useSyncExternalStore(subscribe, current);
  const [me] = useState(() => ({}));
  const shownElsewhere = !o.busy && state.shownBy !== null && state.shownBy !== me;
  const mine = actions === undefined || (typeof actions === 'string' ? o.action === actions : actions.includes(o.action));
  // a card beside the one that acted neither shows nor ends the outcome of the other
  useEffect(() => {
    if (!mine || o === IDLE || o.busy || state.outcome !== o) return;
    if (state.shownBy === null) state.shownBy = me;
    else if (state.shownBy !== me) publish(state.epoch, IDLE);
  }, [o, me, mine]);
  return shownElsewhere || !mine ? IDLE : o;
}
