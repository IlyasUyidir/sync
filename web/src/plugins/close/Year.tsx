import type { ReactNode } from 'react';
import { Link } from 'react-router';
import type { Said } from '../../core/api/action';
import { monthName, plural, shortMonth, type IsoDate } from '../../core/format';
import { OpenLockIcon } from '../../core/icons';
import { Refusal } from '../../core/Pages';
import { vars } from '../../core/page/stage';
import { firstName } from '../../core/session/session';
import { words, type Checked } from './Check';
import { msg, sayDb, tr } from '../../core/lang';

export type Month = { id: number; starts_on: IsoDate; status: string; closed_at: string | null; closed_by: string | null };
const short = (m: Month) => shortMonth(m.starts_on);
/** What a check of the year is about, in a word or two. */
const about: Record<string, string> = { drafts: msg('Drafts'), bank_matched: msg('Bank'), tva_filed: 'TVA', bilan: msg('Balance sheet'), an_posted: msg('Opening entries') };

/** A month open but not over yet waits; the others that are open keep the year open. */
const isLate = (m: Month, as_of: IsoDate) => m.status === 'open' && m.starts_on.slice(0, 7) < as_of.slice(0, 7);
/** What is left of the year, over its checks. */
export function yearLine(label: string, months: Month[], left: number, as_of: IsoDate): string {
  const late = months.filter((m) => isLate(m, as_of));
  const [first] = late;
  if (first) return late.length === 1 ? tr`${monthName(first.starts_on)} is still open` : tr`${late.length} months are still open`;
  if (months.some((m) => m.status === 'open')) return tr`${label} is under way`;
  return left === 0 ? tr`${label} can close` : tr('Every month is closed');
}

/** F8.28, F8.30: a year that is still open: its months as shop fronts, its checks, and the bar that closes it. */
export function OpenYear({ label, months, checks, as_of, just, busy, refused, sure, onSure, onClose, onTick, onMonth, onOpening }: {
  label: string; months: Month[]; checks: Checked[]; as_of: IsoDate; just: string | null; busy: boolean; refused: Said | null; sure: boolean; onSure: ((on: boolean) => void) | null; onClose: () => void;
  onTick: ((c: Checked, state: boolean) => void) | null; onMonth: (id: number) => void; onOpening: (() => void) | null;
}) {
  const left = checks.filter((c) => !c.ok).length;
  // the fronts say which months are open
  const drawn = checks.filter((c) => c.code !== 'months_closed');
  const [rows, firstItem] = [drawn.length > 8 ? 2 : 1, drawn.findIndex((c) => c.kind === 'item')];
  return (
    <>
      <section className="st-card cl-fronts" aria-label={tr`The months of ${label}`}>
        <div ref={vars({ '--n': String(months.length) })}>{months.map((m) => {
          const shut = m.status !== 'open';
          return (
            <button key={m.id} type="button" className={shut ? 'shut' : isLate(m, as_of) ? 'late' : undefined} aria-label={`${monthName(m.starts_on)}, ${shut ? tr('closed') : tr('open')}`} onClick={() => { onMonth(m.id); }}>
              <span><span aria-hidden="true">≠</span><i></i></span><b>{short(m)}</b>
            </button>
          );
        })}</div>
        <i aria-hidden="true"></i>
      </section>
      <section className="st-card cl-strip" aria-label={tr('Checks of the year')} ref={vars({ '--n': String(Math.ceil(drawn.length / rows)) })}>{drawn.map((c, i) => {
        const w = words(c, true);
        const said = c.kind === 'item' ? (c.ok && c.tick ? tr`Ticked by ${firstName(c.tick.by)}` : '') : c.ok ? w.done : sayDb(c.messages[0] ?? '');
        let act: ReactNode = null;
        if (c.kind === 'item') act = onTick ? <button type="button" disabled={busy} aria-label={c.ok ? tr`Untick ${sayDb(c.label)}` : tr`Mark ${sayDb(c.label)} as done`} onClick={() => { onTick(c, !c.ok); }}>{c.ok ? tr('Untick') : tr('Mark as done')}</button> : null;
        else if (!c.ok && c.code === 'an_posted') act = onOpening ? <button type="button" onClick={onOpening}>{tr('See them')}</button> : null;
        else if (!c.ok && w.to) act = <Link to={w.to} aria-label={w.act}>{c.code === 'drafts' ? tr('See them') : tr('Open')}</Link>;
        return (
          <div key={c.code} className={i === firstItem && i > 0 ? 'hand' : undefined}>
            <span><span className={`cl-tick${c.ok ? '' : ' ne'}${just === c.code ? ' snap' : ''}`} role="img" aria-label={c.ok ? tr('In sync') : tr('Out of sync')}>{c.ok ? '=' : '≠'}</span>{act}</span>
            <span><b title={sayDb(c.label)}>{tr(about[c.code] ?? '') || sayDb(c.label).replace(/ booked$/, '')}</b><small title={c.messages.map(sayDb).join('\n') || undefined}>{said}</small></span>
          </div>
        );
      })}</section>
      {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
      <section className="cl-bar" aria-label={tr('Close the year')}>
        <span aria-hidden="true"><OpenLockIcon /></span>
        <b>{sure ? tr`${label} never opens again` : left ? tr`${plural(left, 'check', 'checks')} before closing` : tr`Ready to close ${label}`}</b>
        {onSure && sure ? <button type="button" className="quiet" onClick={() => { onSure(false); }}>{tr('Not yet')}</button> : null}
        {onSure ? <button type="button" className="cl-close" disabled={left > 0 || busy} onClick={() => { if (sure) onClose(); else onSure(true); }}>{sure ? tr('Close it for good') : tr`Close ${label}`}</button> : null}
      </section>
    </>
  );
}

/** F8.30, F8.31: a closed year: one shutter over all of it. */
export function ClosedYear({ label, by, just, next, onOpening }: { label: string; by: string; just: boolean; next: string | null; onOpening: () => void }) {
  return (
    <section className={just ? 'cl-whole fall' : 'cl-whole'} aria-label={tr`The year ${label}`}>
      <div>
        <span className="cl-by"><small>{by}</small>{next === null ? null : <button type="button" onClick={onOpening}>{tr`Open ${next}`}</button>}</span>
        <b className={label.length > 5 ? 'long' : undefined}>{tr`${label} · CLOSED`}</b>
        <i aria-hidden="true"></i>
      </div>
    </section>
  );
}
