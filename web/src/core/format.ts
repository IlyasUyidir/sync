// G2.1 amounts as 2 700,00; G3.1 dates as 29/06/2025; G3.2 times in Africa/Casablanca. Formatting only: no arithmetic (P8.3).
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October',
  'November', 'December'] as const;

/** A date as the database sends it: yyyy-mm-dd. */
export type IsoDate = string & { readonly __isoDate: unique symbol };

function parts(d: IsoDate): [string, string, string] {
  const [y, m, day] = d.split('-');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(d) || y === undefined || m === undefined || day === undefined) {
    throw new Error(`not a date: ${d}`);
  }
  return [y, m, day];
}

export function formatDate(d: IsoDate): string {
  const [y, m, day] = parts(d);
  return `${day}/${m}/${y}`;
}

export function monthName(d: IsoDate): string {
  const name = MONTHS[Number(parts(d)[1]) - 1];
  if (name === undefined) throw new Error(`not a date: ${d}`);
  return name;
}

export function monthYear(d: IsoDate): string {
  return `${monthName(d)} ${parts(d)[0]}`;
}

/** P8.3: an amount as the database sends it (the text 6790.20). Opaque: no operator applies to it. */
export type Amount = { readonly __amount: unique symbol };

function text(a: Amount): string {
  return a as unknown as string;
}

/** Whether the books wrote zero (a text test). */
export function isZero(a: Amount): boolean {
  return /^-?0+(\.0+)?$/.test(text(a));
}

/** A position on a chart, in whole cents, for drawing only; never shown or added (G1.2: no floating point). */
export function centsForDrawing(a: Amount): bigint {
  const m = /^(-?)(\d+)(?:\.(\d{1,2}))?$/.exec(text(a));
  if (!m) throw new Error(`not an amount: ${text(a)}`);
  const [, minus = '', whole = '', frac = ''] = m;
  const cents = BigInt(whole) * 100n + BigInt(`${frac}00`.slice(0, 2));
  return minus ? -cents : cents;
}

/** G2.1: 6790.20 → 6 790,20; -430.20 → −430,20; with `sign`, a positive amount shows +. */
export function formatAmount(a: Amount, sign = false): string {
  const m = /^(-?)(\d+)(?:\.(\d+))?$/.exec(text(a));
  if (!m) throw new Error(`not an amount: ${text(a)}`);
  const [, minus = '', whole = '', frac = ''] = m;
  const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ' ');
  const cents = `${frac}00`.slice(0, 2);
  return `${minus ? '−' : sign ? '+' : ''}${grouped},${cents}`;
}

const STAMP = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Africa/Casablanca', day: '2-digit', month: '2-digit', year: 'numeric', hour: '2-digit', minute: '2-digit',
  hourCycle: 'h23',
});

/** A real-clock time (G3.4) as 19/12/2026 13:23, in Africa/Casablanca. */
export function formatStamp(iso: string): string {
  const p = Object.fromEntries(STAMP.formatToParts(new Date(iso)).map((x) => [x.type, x.value]));
  return `${p.day}/${p.month}/${p.year} ${p.hour}:${p.minute}`;
}

export function plural(n: number, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}
