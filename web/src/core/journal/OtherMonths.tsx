import { monthName, monthYear, plural, shortMonth, type IsoDate } from '../format';
import { BackIcon, ForwardIcon } from '../icons';
import { barHeight, dayOf, Item, weekday, WEEKDAYS, type Row } from './rows';
import { tr } from '../lang';

export type Beside = 'before' | 'after';
const BARS = 3;

/** The months of the rows, in their order, each with its own. */
function byMonth(rows: Row[]): Row[][] {
  const months = new Map<string, Row[]>();
  for (const r of rows) months.set(r.date.slice(0, 7), [...(months.get(r.date.slice(0, 7)) ?? []), r]);
  return [...months.values()];
}

/** Short enough for its place: June, Sep. */
const short = (d: IsoDate) => (monthName(d).length > 5 ? shortMonth(d) : monthName(d));

/** F3.23: the drafts dated before or after the month, at that end of its strip: a dashed bar each, three at most, and their
 * month, or Earlier and Later when they are of several. `drawn`: those of the tab. */
export function MonthBeside({ side, rows, drawn, picked, onPick }: { side: Beside; rows: Row[]; drawn: Row[]; picked: boolean; onPick: () => void }) {
  const [first, second] = byMonth(rows);
  const at = first?.[0];
  if (!at) return null;
  const name = second ? (side === 'before' ? tr('Earlier') : tr('Later')) : short(at.date);
  return (
    <button type="button" className="near" aria-pressed={picked} title={`${second ? name : monthYear(at.date)}, ${plural(rows.length, 'draft', 'drafts')}`} onClick={onPick}>
      <span className="strip-bars">
        {drawn.slice(0, BARS).map((r) => <i key={r.key} className="bar draft" ref={(el) => { el?.style.setProperty('--h', barHeight(r.amount)); }}></i>)}
      </span>
      <span className="near-go">{side === 'before' ? <BackIcon /> : <ForwardIcon />}</span>
      <span className="near-m">{name}</span>
    </button>
  );
}

/** F3.23: those drafts in place of the week, month by month, each day that has some. */
export function MonthsBeside({ rows, year, selected, onPick }: { rows: Row[]; year: string; selected: Row | undefined; onPick: (r: Row) => void }) {
  return (
    <>
      {byMonth(rows).map((of) => {
        const at = of[0];
        if (!at) return null;
        const days = [...new Set(of.map((r) => r.date))];
        const first = `${at.date.slice(0, 7)}-01` as typeof at.date;
        return (
          <section key={first} aria-label={monthYear(at.date)}>
            <div className="week-head"><span className="week-title">{at.date.startsWith(year) ? monthName(at.date) : monthYear(at.date)}</span><span className="week-sub">{plural(of.length, 'draft', 'drafts')}</span></div>
            {days.map((d) => (
              <div key={d} className="wday">
                <div className="wday-date"><span className="wday-d">{dayOf(d)}</span><span className="wday-wd">{tr(WEEKDAYS[weekday(first, dayOf(d))] ?? '')}</span></div>
                <div className="wday-items">{of.filter((r) => r.date === d).map((r) => <Item key={r.key} r={r} picked={r === selected} stamp={null} onPick={() => { onPick(r); }} />)}</div>
              </div>
            ))}
          </section>
        );
      })}
    </>
  );
}
