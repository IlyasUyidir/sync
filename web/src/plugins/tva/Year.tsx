import { centsForDrawing, formatAmount, isZero, shortMonth, type Amount, type IsoDate } from '../../core/format';
import type { Page, Period } from './types';
import { tr } from '../../core/lang';

const at = (vars: Record<string, string>) => (el: HTMLElement | null) => { if (el) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v); };
const TALL = 50;
const short = (d: IsoDate) => shortMonth(d);
type Cell = { from: IsoDate; to: IsoDate; period: Period | null };

/** The year of the return shown, a month (or a quarter) after the other, with the return of each. */
export function cells(page: Page): Cell[] {
  const year = page.period_from.slice(0, 4);
  const month = (m: number) => `${year}-${String(m).padStart(2, '0')}-01` as IsoDate;
  const out: Cell[] = [];
  for (let m = 1; m <= 12;) {
    const from = month(m);
    const period = page.periods.find((p) => p.period_from.slice(0, 7) === from.slice(0, 7)) ?? null;
    const last = period ? (period.period_to.slice(0, 4) > year ? 12 : Number(period.period_to.slice(5, 7))) : page.periodicity === 'quarterly' && m % 3 === 1 ? m + 2 : m;
    out.push({ from, to: month(last), period });
    m = last + 1;
  }
  return out;
}

export function Year({ page, picked, onPick }: { page: Page; picked: boolean; onPick: (period: IsoDate) => void }) {
  const all = cells(page).map((c) => {
    const here = c.period?.period_from === page.period_from;
    const over = c.period !== null && c.period.status !== 'running';
    const due = over ? (here ? page.due : c.period?.due ?? null) : null;
    const credit = over ? (here ? page.new_credit : c.period?.new_credit ?? null) : null;
    const sum: Amount | null = credit && !isZero(credit) ? credit : due;
    const done = c.period !== null && (c.period.status === 'paid' || (c.period.status === 'filed' && due !== null && isZero(due)));
    return { ...c, here, over, sum, credit: sum !== null && sum === credit, done, now: c.from.slice(0, 7) <= page.as_of.slice(0, 7) && page.as_of.slice(0, 7) <= c.to.slice(0, 7) };
  });
  const top = all.reduce((t, c) => { const v = c.sum ? centsForDrawing(c.sum) : 0n; return v > t ? v : t; }, 0n);
  return (
    <section className="tv-year" aria-label={page.period_from.slice(0, 4)} ref={at({ '--n': String(all.length) })}>
      {all.map((c) => {
        const tall = c.sum === null ? 7 : Math.max(5, top === 0n ? 0 : Math.round((Number(centsForDrawing(c.sum)) / Number(top)) * TALL));
        const face = (
          <>
            <span className="tv-bars" aria-hidden="true" ref={at({ '--h': `${tall}px` })}>
              <i className={c.sum === null ? 'open' : undefined}></i><i className={c.done ? undefined : 'open'}></i>
            </span>
            <b>{c.from === c.to ? short(c.from) : tr`${short(c.from)} to ${short(c.to)}`}</b>
            <span className="tv-sum">{c.sum ? (c.credit ? tr`Credit ${formatAmount(c.sum)}` : formatAmount(c.sum)) : c.over ? tr('To prepare') : c.now || c.period ? tr('Not over') : '\u00a0'}</span>
          </>
        );
        const look = `tv-m${c.over ? (c.done ? '' : ' due') : ' later'}`;
        const { period } = c;
        return period ? <button key={c.from} type="button" className={`${look}${c.here && picked ? ' picked' : ''}`} aria-current={c.here ? 'true' : undefined} onClick={() => { onPick(period.period_from); }}>{face}</button> : <div key={c.from} className={look}>{face}</div>;
      })}
    </section>
  );
}
