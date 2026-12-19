// G3.1: dates as 29/06/2025. The header names the month of a date the database gave.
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
