import { monthName, plural, type IsoDate } from '../../core/format';
import { msg, tr } from '../../core/lang';

export type Item = { code: string; label: string; scope: 'month' | 'year'; active: boolean };
/** close.checklist(). `checks`: of a month closed, the ticks it was given; of one that ended, each check; null: not over yet. */
export type Month = { starts_on: IsoDate; status: string; over: boolean; checks: Record<string, boolean> | null };
export type Grid = { year: { label: string; status: string } | null; months: Month[]; given: string[] };
export type Cell = 'yes' | 'no' | 'open' | 'none';

/** What Sync checks by itself (F8.1, F8.20); the opening entries show only when they are missing. */
export const BY_SYNC = [{ code: 'drafts', label: msg('Drafts') }, { code: 'bank_matched', label: msg('Bank') }, { code: 'tva_filed', label: 'TVA' }, { code: 'an_posted', label: msg('Opening entries') }];
export const syncRows = (g: Grid) => BY_SYNC.filter((r) => r.code !== 'an_posted' || g.months.some((m) => m.status === 'open' && m.checks?.an_posted === false));

/** A check of Sync in a month: a closed one passed them all (F8.1). */
export const synced = (m: Month, code: string): Cell => (m.status !== 'open' ? 'yes' : m.checks === null ? 'open' : m.checks[code] === false ? 'no' : 'yes');
/** A tick in a month: a closed one keeps what it was asked, and no more. */
export const ticked = (m: Month, code: string): Cell => (m.status !== 'open' ? (m.checks?.[code] ? 'yes' : 'none') : m.checks === null ? 'open' : m.checks[code] ? 'yes' : 'no');
/** A tick of the year: it waits once every month is closed. */
export const yearly = (g: Grid, code: string): Cell => (g.given.includes(code) ? 'yes' : g.months.length > 0 && g.months.every((m) => m.status !== 'open') ? 'no' : 'open');

/** The month to close: the oldest open one, once it is over. */
export const waiting = (g: Grid): Month | null => { const next = g.months.find((m) => m.status === 'open'); return next?.over ? next : null; };

export function headline(g: Grid, items: Item[]): string {
  if (!g.year) return tr('No year yet');
  const m = waiting(g);
  const [name, left] = m ? [monthName(m.starts_on), Object.entries(m.checks ?? {}).filter(([, ok]) => !ok).length] : [g.year.label, g.months.every((x) => x.status !== 'open') ? items.filter((i) => i.active && i.scope === 'year' && yearly(g, i.code) === 'no').length : null];
  if (left === null) return tr('Every month over is closed');
  return left === 0 ? (g.year.status === 'open' || m ? tr`${name} is ready to close` : tr`${name} is closed`) : tr`${name} waits for ${plural(left, 'tick', 'ticks')}`;
}
