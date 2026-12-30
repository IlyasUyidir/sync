import { centsForDrawing, formatAmount, isZero, type Amount, type IsoDate } from '../../core/format';
import { SECTIONS } from './names';
import type { Item, Page } from './types';
import { msg, sayDb, tr } from '../../core/lang';

// The climb of the TVA screen: each payment a step to what is owed. The heights are for drawing only (P8.3): every amount
// written on it is the database's own.

/** The height of the plot, and the least a step shows. */
export const HEIGHT = 282;
const LEAST = 5;
/** More steps than this, and they are too thin to carry their words. */
export const WIDE = 8;

export type Side = 'collected' | 'deducted' | 'other';
export type Step = { key: string; side: Side; amount: string; name: string; foot: string; title: string; items: Item[]; up: boolean; low: number; high: number; was: { from: number; to: number } | null };
export type Climb = { steps: Step[]; level: number; zero: number };
type Move = Omit<Step, 'up' | 'low' | 'high' | 'was'> & { cents: bigint };

const sideOf = (section: string): Side => (section === 'collected' ? 'collected' : section.startsWith('deductible') ? 'deducted' : 'other');
export const counted = (page: Page) => page.items.filter((i) => i.status === 'counted');
export const isSide = (i: Item, side: Side) => sideOf(i.section) === side;
/** 21/05 */
export const dayMonth = (d: IsoDate) => `${d.slice(8)}/${d.slice(5, 7)}`;
/** An amount as its step moves: what is deducted goes down. */
export function moved(a: Amount, side: Side): string {
  if (isZero(a)) return formatAmount(a);
  const text = formatAmount(a, true);
  return side !== 'deducted' ? text : text.startsWith('+') ? `−${text.slice(1)}` : `+${text.slice(1)}`;
}
const cents = (a: Amount, side: Side) => (side === 'deducted' ? -centsForDrawing(a) : centsForDrawing(a));
const size = (n: bigint) => (n < 0n ? -n : n);
/** TVA 14 % → 20 % (electricity, other transport) → 14 % → 20 % */
export const rateOf = (label: string, code: string) => /^TVA (\d[^()]*)/.exec(label)?.[1]?.trim() ?? code;

function payments(page: Page): Move[] {
  const rate = new Map(page.sections.map((s) => [s.code, sayDb(s.label)]));
  return counted(page).map((i, n) => {
    const side = sideOf(i.section);
    return { key: `${n}`, side, amount: moved(i.tax, side), name: i.party ?? i.label ?? i.ref ?? '', foot: dayMonth(i.date), title: `${formatAmount(i.base)}, ${rate.get(i.code) ?? i.code}`, items: [i], cents: cents(i.tax, side), day: i.date };
  }).sort((a, b) => (a.day === b.day ? Number(size(a.cents) - size(b.cents)) : a.day < b.day ? -1 : 1));
}

const SHORT: Record<string, string> = { deductible_goods: msg('Goods and services'), deductible_assets: msg('Assets'), exempt_with_deduction: msg('Exempt'), exempt_without_deduction: msg('Exempt'), export: msg('Exports'), suspension: msg('In suspension') };
function rates(page: Page): Move[] {
  return page.sections.map((s) => {
    const side = sideOf(s.section);
    return { key: `${s.section}-${s.code}`, side, amount: moved(s.tax, side), name: tr(SHORT[s.section] ?? SECTIONS[s.section] ?? s.section), foot: rateOf(s.label, s.code), title: `${formatAmount(s.base)}, ${sayDb(s.label)}`,
      items: counted(page).filter((i) => i.section === s.section && i.code === s.code), cents: cents(s.tax, side) };
  });
}

/** The steps of a period to its TVA due. A credit is climbed the other way up: it is what the State owes. */
export function climb(page: Page, byRate: boolean): Climb {
  const moves = byRate ? rates(page) : payments(page);
  const more = (key: string, name: string, amount: string, by: bigint) => { moves.push({ key, side: 'other', amount, name, foot: '', title: '', items: [], cents: by }); };
  const credit = !isZero(page.new_credit);
  const end = credit ? -centsForDrawing(page.new_credit) : centsForDrawing(page.due);
  const lost = centsForDrawing(page.refused);
  const carried = centsForDrawing(page.credit_in);
  if (!byRate && page.items_more) more('more', tr`${page.items_more} more`, '', end + carried - lost - moves.reduce((sum, m) => sum + m.cents, 0n));
  if (lost !== 0n) more('lost', tr('Not deductible'), formatAmount(page.refused, true), lost);
  if (carried !== 0n) more('carried', tr('Credit carried in'), moved(page.credit_in, 'deducted'), -carried);

  const way = credit ? -1n : 1n;
  let at = 0n;
  const path = moves.map((m) => { const from = at; at += way * m.cents; return [from, at] as const; });
  const all = [0n, way * end, ...path.flat()];
  const top = all.reduce((a, b) => (a > b ? a : b));
  const bottom = all.reduce((a, b) => (a < b ? a : b));
  const span = Number(top - bottom);
  const y = (v: bigint) => (span === 0 ? 0 : (Number(v - bottom) / span) * HEIGHT);
  const zero = y(0n);
  return {
    level: y(way * end), zero,
    steps: moves.map(({ cents: by, ...m }, n) => {
      const [a, b] = path[n] ?? [0n, 0n];
      const low = y(a < b ? a : b);
      const high = Math.max(y(a < b ? b : a), low + LEAST);
      // what was climbed before it, up to it (or, under zero, down to it)
      const was = low > zero + 1 ? { from: zero, to: low - 2 } : high < zero - 1 ? { from: high + 2, to: zero } : null;
      return { ...m, up: way * by >= 0n, low, high, was: was && was.to > was.from ? was : null };
    }),
  };
}

/** The heights of the State's four steps, up to the level of the books. */
export const rungs = (height: number): [number, number, number, number] => [0.25, 0.5, 0.75, 1].map((part) => Math.max(Math.floor(height * part), LEAST)) as [number, number, number, number];
