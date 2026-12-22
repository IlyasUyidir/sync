// F4.72: where each invoice stands on the timeline. Positions for drawing only (P8.3); the days late and every amount shown
// come from the database.
import { centsForDrawing, monthName, type Amount, type IsoDate } from '../../core/format';

/** A payment on an invoice, with its letter (F4.74). */
export type Dot = { letter: string; date: IsoDate; amount: Amount };
export type Invoice = {
  id: string; number: string; date: IsoDate; due: IsoDate; total: Amount; credited: Amount; settled: Amount; open: Amount; late: number | null; dots: Dot[];
};
export type Span = { from: IsoDate; to: IsoDate };

const DAY = 864e5;
/** The least length of a bar, in % of the timeline. */
const THIN = 3;

/** A day's place between the first and the last of the timeline, in % of its width; outside them, at the end. */
export function place(d: IsoDate, { from, to }: Span): number {
  const t0 = Date.parse(from);
  const at = Math.round(((Date.parse(d) - t0) / (Date.parse(to) - t0)) * 10000) / 100;
  return Math.min(Math.max(at, 0), 100);
}

/** The firsts of the months the timeline holds. */
export function monthsOf(s: Span): { name: string; at: number }[] {
  const months: { name: string; at: number }[] = [];
  for (let t = Date.parse(s.from); t <= Date.parse(s.to); t += DAY) {
    const d = new Date(t).toISOString().slice(0, 10) as IsoDate;
    if (d.endsWith('-01')) months.push({ name: monthName(d), at: place(d, s) });
  }
  return months;
}

/** The invoice's bar from its date to its due date, never too thin to see, then how far its delay goes, up to today. */
export function barOf(i: Pick<Invoice, 'date' | 'due'>, s: Span & { as_of: IsoDate }): { x: number; w: number; due: number; late: number } {
  const x = Math.min(place(i.date, s), 100 - THIN);
  const at = place(i.due, s);
  const due = at - x < THIN ? x + THIN : at;
  return { x, w: due - x, due, late: Math.max(place(s.as_of, s) - due, 0.6) };
}

/** A part of an amount in whole %, for the length of what is drawn. */
export function share(part: Amount, of: Amount): number {
  const whole = centsForDrawing(of);
  return whole > 0n ? Math.round(Number(centsForDrawing(part)) / Number(whole) * 100) : 0;
}

/** An amount's share of a scale, against the others of it. */
export const weight = (a: Amount) => Math.max(Number(centsForDrawing(a)) / 100, 0.0001);

const later = (a: IsoDate, b: IsoDate) => (a > b ? a : b);

/** F4.79: one invoice's own bar, over the width it has: from its date to its due date, today while it is late, or its last payment. A late one
 * leaves room at the end for how late it is. */
export function lifeOf(o: { date: IsoDate; due: IsoDate; as_of: IsoDate; late: number | null; dots: IsoDate[] }): { due: number; end: number; at: (d: IsoDate) => number } {
  const last = [o.due, ...(o.late === null ? [] : [o.as_of]), ...o.dots].reduce(later);
  const room = o.late === null ? 100 : 88;
  // due the day it is made: the whole bar is that day
  const at = (d: IsoDate) => (last > o.date ? Math.round(place(d, { from: o.date, to: last }) * room) / 100 : room);
  return { due: Math.max(at(o.due), THIN), end: at(last), at };
}
