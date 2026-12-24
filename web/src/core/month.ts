import type { IsoDate } from './format';

/** F3.27: what a screen opens the Journal on: a month, by any of its days. */
export type ToMonth = { month: IsoDate };

let open: (month: IsoDate) => void = () => undefined;
/** Set once by the shell, which knows how to go there. */
export function onMonth(f: (month: IsoDate) => void): void { open = f; }
export function openMonth(month: IsoDate): void { open(month); }
