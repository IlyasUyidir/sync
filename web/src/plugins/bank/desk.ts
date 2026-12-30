// What Bank's three desks draw with: a statement added, an entry written, a match made by hand. Heights are for drawing only (P8.3).
import { centsForDrawing, formatDate, monthName, shortMonth, type Amount, type IsoDate } from '../../core/format';
import type { Row } from './types';
import { tr } from '../../core/lang';

const size = (a: Amount) => { const c = Number(centsForDrawing(a)); return Math.abs(c); };
export const dayMonth = (d: IsoDate) => formatDate(d).slice(0, 5);
/** How an amount fits its block: the long ones smaller. */
export const fit = (t: string, long = 10, longest = 13) => (t.length > longest ? 'longest' : t.length > long ? 'long' : '');
/** FRAIS CARTE, as a label is written: Frais carte. */
export const written = (label: string) => (label === label.toUpperCase() ? `${label.charAt(0)}${label.slice(1).toLowerCase()}` : label);

// ---- the statements so far

export type Statement = { id: number; date_from: IsoDate; date_to: IsoDate; closing: Amount; whole: boolean };
/** January, or 1 to 27 June. */
export function spanName(from: IsoDate, to: IsoDate, whole = false): string {
  const day = (d: IsoDate) => String(Number(d.slice(8)));
  if (whole) return monthName(to);
  if (from === to) return tr`${day(to)} ${monthName(to)}`;
  return from.slice(0, 7) === to.slice(0, 7) ? tr`${day(from)} to ${day(to)} ${monthName(to)}` : tr`${day(from)} ${shortMonth(from)} to ${day(to)} ${shortMonth(to)}`;
}
/** How high each closing balance stands: the tallest takes it all. */
export function rises(closings: Amount[], tall: number): number[] {
  const top = Math.max(1, ...closings.map(size));
  return closings.map((c) => Math.max(4, Math.round((size(c) / top) * tall)));
}

// ---- a match by hand

export type Item = { key: string; side: Row['side']; id: number; date: IsoDate; label: string; ref: string | null; amount: Amount };
/** What can be picked: the lines and entries that wait; an entry a line seems to match counts on its own side. */
export function itemsOf(rows: Row[]): Item[] {
  return rows.flatMap((r): Item[] => {
    const own: Item = { key: `${r.side}${r.id}`, side: r.side, id: r.id, date: r.date, label: r.label, ref: r.side === 'books' ? r.ref : null, amount: r.amount };
    return r.side === 'statement' && r.match?.kind === 'entry' ? [own, { key: `books${r.match.entry_line_id}`, side: 'books', id: r.match.entry_line_id, date: r.match.date, label: r.match.label, ref: r.match.ref, amount: r.amount }] : [own];
  });
}

export type Placed = Item & { up: boolean; y: number; h: number; tone: number };
const TOP = 62;
const TALL = 240;
const LEAST = 44;
const GAP = 4;
const LIST = 34;
const STEP = 62;
/** Where each stands: the ones picked piled up from the bottom of their frame, as high as their share of the larger side; the others in a list below. */
export function place(items: Item[], on: ReadonlySet<string>): { items: Placed[]; frame: number; height: number } {
  const sides = (['statement', 'books'] as const).map((s) => ({ up: items.filter((i) => i.side === s && on.has(i.key)), rest: items.filter((i) => i.side === s && !on.has(i.key)) }));
  const frame = Math.max(TALL, ...sides.map(({ up }) => up.length * (LEAST + GAP) - GAP));
  const top = Math.max(1, ...sides.map(({ up }) => up.reduce((t, i) => t + size(i.amount), 0)));
  const placed = sides.flatMap(({ up, rest }) => {
    // what the smallest ones take over their share comes off the others
    const room = frame - GAP * (up.length - 1);
    let free = room;
    let share = top;
    for (const i of [...up].sort((a, b) => size(a.amount) - size(b.amount))) if ((size(i.amount) / share) * free < LEAST) { free -= LEAST; share -= size(i.amount); }
    let y = TOP + frame;
    const pile = up.map((i, tone) => {
      const h = Math.max(LEAST, Math.floor((size(i.amount) / Math.max(share, 1)) * free));
      y -= h;
      const at = { ...i, up: true, y, h, tone: tone % 3 };
      y -= GAP;
      return at;
    });
    return [...pile, ...rest.map((i, n) => ({ ...i, up: false, y: TOP + frame + LIST + n * STEP, h: STEP - 8, tone: 0 }))];
  });
  const height = Math.max(...sides.map(({ rest }) => TOP + frame + LIST + rest.length * STEP + 16));
  return { items: placed.sort((a, b) => (a.key < b.key ? -1 : 1)), frame, height };
}
