import { centsForDrawing, formatAmount, plural, type Amount } from '../../core/format';
import type { Step } from './types';
import { tr } from '../../core/lang';

const at = (vars: Record<string, string>) => (el: HTMLElement | null) => { if (el) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v); };

/** F5.42: where a step stands, in tenths of a percent of the drawing: its tallest total takes 94 % (positions only, P8.3). */
export function heights(steps: Step[]): { b: number; h: number }[] {
  const all = steps.flatMap((s) => [centsForDrawing(s.from), centsForDrawing(s.to)]);
  const low = all.reduce((x, y) => (y < x ? y : x), 0n);
  const top = all.reduce((x, y) => (y > x ? y : x), 0n) - low;
  const of = (c: bigint) => (top === 0n ? 0 : Math.round((Number(c) / Number(top)) * 940) / 10);
  return steps.map((s) => {
    const [a, b] = [centsForDrawing(s.from) - low, centsForDrawing(s.to) - low];
    return { b: of(a < b ? a : b), h: Math.max(of(a < b ? b - a : a - b), 0.1) };
  });
}

const nameOf = (s: Step) => {
  const n = s.count ?? 1;
  if (s.kind === 'books') return tr('Your books');
  if (s.kind === 'bank') return tr('Statement');
  if (s.kind === 'start') return tr('Apart since the first statement');
  if (s.label === null) return s.kind === 'waits' ? tr`${plural(n, 'entry', 'entries')} on their way` : tr`${plural(n, 'line', 'lines')} not booked`;
  return s.kind === 'waits' ? tr`${s.label}, on its way` : tr`${s.label}, not booked`;
};

/** F5.42: from the books to the statement: each difference a step of the way. */
export function Waterfall({ steps, even, falling, just }: { steps: Step[]; even: boolean; falling: string | null; just: boolean }) {
  const place = heights(steps);
  const total = (s: Step) => s.kind === 'books' || s.kind === 'bank';
  const amount = (s: Step, a: Amount) => formatAmount(a, !total(s));
  return (
    <section className="wf" aria-label={tr('From your books to the statement')} ref={at({ '--n': String(steps.length) })}>
      <div className="wf-bars">
        {even ? <i className={just ? 'wf-level level' : 'wf-level'} aria-hidden="true" ref={at({ '--b': `${place.at(-1)?.h ?? 0}%` })}></i> : null}
        {steps.map((s, n) => {
          const cls = `${total(s) ? 'total' : s.kind}${falling !== null && s.id != null && falling === `${s.kind === 'waits' ? 'books' : 'statement'}${s.id}` ? ' fall' : ''}${just && s.kind === 'books' ? ' riseA' : ''}`;
          return (
            <div key={`${s.kind}${s.id ?? n}`} className="wf-step" ref={at({ '--b': `${place[n]?.b ?? 0}%`, '--h': `${place[n]?.h ?? 0}%` })}>
              <i className={cls}></i><span className={cls}>{amount(s, s.amount)}</span>
            </div>
          );
        })}
      </div>
      <div className="wf-names">{steps.map((s, n) => <div key={`${s.kind}${s.id ?? n}`}>{nameOf(s)}</div>)}</div>
    </section>
  );
}
