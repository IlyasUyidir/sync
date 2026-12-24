import { useState } from 'react';
import { act, useOutcome } from '../../core/api/action';
import { rpc } from '../../core/api/client';
import { peek, useReading, useRpc } from '../../core/api/useRpc';
import { formatStamp, monthName, monthYear, plural, type IsoDate } from '../../core/format';
import { Header } from '../../core/header/Header';
import { LockIcon, NotEqualsIcon, OpenLockIcon } from '../../core/icons';
import { Refusal } from '../../core/Pages';
import { firstName, type Session } from '../../core/session/session';
import { Check, type Checked } from './Check';
import { Opening, type Opened } from './Opening';
import '../../core/journal/journal.css';
import './close.css';

type Month = { id: number; starts_on: IsoDate; status: string; closed_at: string | null; closed_by: string | null };
/** F8.28: close.screen(): a month, or a year when `period_id` is null. */
export type Page = {
  as_of: IsoDate; years: { id: number; label: string; status: string }[]; months: Month[]; period_id: number | null; next: IsoDate | null; checks: Checked[]; opening: Opened | null;
  year: { id: number; label: string; status: string; ends_on: IsoDate; closed_at: string | null; closed_by: string | null } | null;
};
type At = { period_id: number | null; year_id: number | null };

const TICK = 'close-tick';
const CLOSE = 'close-month';
const REOPEN = 'close-reopen';
const YEAR = 'close-year';
const REBUILD = 'close-rebuild';
const ACTIONS = [TICK, CLOSE, REOPEN, YEAR, REBUILD] as const;

const at = (vars: Record<string, string>) => (el: HTMLElement | null) => { if (el) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v); };
const who = (name: string | null, stamp: string | null) => `by ${firstName(name ?? '')}${stamp === null ? '' : ` on ${formatStamp(stamp)}`}`;
/** Where the line of the closed months ends, in percent of the drawing: the middle of the last of them (for drawing only). */
export const doneWidth = (closed: number, months: number) => (closed === 0 ? 0 : Math.round(((closed - 0.5) * (1128 - 120)) / months / 11.28 - 4));

/** F8.28: the months of the year on a line; a month or the year is opened on it. */
function Track({ page, year, left, just, onPick }: { page: Page; year: NonNullable<Page['year']>; left: number; just: number | null; onPick: (a: At) => void }) {
  const shut = year.status !== 'open';
  const closed = page.months.filter((m) => m.status !== 'open').length;
  const last = page.months.at(-1);
  return (
    <section className="cl-year" aria-label={`The year ${year.label}`}>
      <div className="cl-line" ref={at({ '--n': String(page.months.length), '--done': `${doneWidth(closed, page.months.length)}%` })}>
        <i aria-hidden="true"></i><i className="done" aria-hidden="true"></i>
        {page.months.map((m) => {
          const past = m.status !== 'open';
          const here = m.id === page.period_id;
          const name = monthName(m.starts_on).slice(0, 3);
          const said = past ? `${name}, closed ${who(m.closed_by, m.closed_at)}` : here ? `${name}, open, ${plural(left, 'check', 'checks')} left` : `${name}, open`;
          return (
            <button key={m.id} type="button" className={`cl-month${past ? ' past' : ''}${here ? ' here' : ''}`} aria-label={said} title={said} aria-current={here ? 'true' : undefined} onClick={() => { onPick({ period_id: m.id, year_id: null }); }}>
              <span className={past && just === m.id ? 'snap' : undefined}>{past ? <LockIcon size={16} stroke="2.4" /> : here ? <NotEqualsIcon size={22} /> : null}</span>
              <span>{name}</span>
            </button>
          );
        })}
        <button type="button" className={`cl-month cl-end${shut ? ' past' : ''}${page.period_id === null ? ' here' : ''}`} aria-current={page.period_id === null ? 'true' : undefined}
          aria-label={shut ? `${year.label} closed ${who(year.closed_by, year.closed_at)}` : `The year ${year.label}, not closed`} onClick={() => { onPick({ period_id: null, year_id: year.id }); }}>
          <span><LockIcon size={18} stroke="2.2" /></span>
          <span>{shut ? <>{year.label}<br />is closed</> : <>{`${year.label} closes`}<br />{`after ${last ? monthName(last.starts_on) : ''}`}</>}</span>
        </button>
      </div>
    </section>
  );
}

/** F8.28 to F8.31: the closing of a month, and of the year. */
export function CloseScreen({ session }: { session: Session }) {
  const [where, setWhere] = useState<At>({ period_id: null, year_id: null });
  const answer = useRpc<Page>('close', 'screen', where);
  const [last, setLast] = useState<Page | undefined>(answer);
  if (answer && answer !== last) setLast(answer);
  const [just, setJust] = useState<string | null>(null);
  const [asking, setAsking] = useState<'reopen' | 'year' | null>(null);
  const [reason, setReason] = useState('');
  const outcome = useOutcome(ACTIONS);
  const reading = useReading();
  const busy = outcome.busy || reading;
  const page = answer ?? last;
  if (!page) return <Header title="Close" headline="" period={monthYear(session.today)} />;
  const { year } = page;
  if (!year) return <><Header title="Close" headline="" period={monthYear(page.as_of)} /><section className="cl-checks cl-none" aria-label="Close"><p>No fiscal year yet: the finance manager opens the first one in Settings.</p></section></>;

  const month = page.months.find((m) => m.id === page.period_id) ?? null;
  const name = month ? monthName(month.starts_on) : year.label;
  const open = (month ?? year).status === 'open';
  const left = page.checks.filter((c) => !c.ok).length;
  const done = page.checks.length - left;
  const manages = session.role === 'finance_manager';
  const ticks = session.role !== 'auditor';
  const pick = (a: At) => { if (!busy) { setWhere(a); setJust(null); setAsking(null); setReason(''); } };
  // F8.29: what the first open row that something can be done about
  const first = open ? page.checks.find((c) => !c.ok && c.code !== 'month_ended' && c.code !== 'months_closed') : undefined;
  const run = (action: string, calls: (() => Promise<unknown>)[], then: () => void) => {
    if (busy) return;
    let ok = false;
    void act(action, [...calls, () => { ok = true; return Promise.resolve(); }], () => ok, { refusalRereads: true }).then(() => { if (ok) then(); });
  };
  const tick = (c: Checked, state: boolean) => {
    run(TICK, [() => rpc('close', 'tick_set', { item_code: c.code, target_id: month?.id ?? year.id, state, note: null })], () => { setJust(state ? c.code : null); });
  };
  // the month closed stays in view, its shutter down
  const closeMonth = () => {
    if (!month) return;
    const stay: At = { period_id: month.id, year_id: null };
    setWhere(stay);
    run(CLOSE, [() => rpc('core', 'period_close', { period_id: month.id })], () => { setJust(peek<Page>('close', 'screen', stay)?.months.find((m) => m.id === month.id)?.status === 'open' ? null : 'closed'); });
  };
  const reopen = () => { if (month && reason.trim() !== '') run(REOPEN, [() => rpc('core', 'period_reopen', { period_id: month.id, reason: reason.trim() })], () => { setAsking(null); setReason(''); setJust(null); }); };
  const closeYear = () => { run(YEAR, [() => rpc('close', 'year_close', { year_id: year.id })], () => { setAsking(null); setJust('closed'); }); };
  const earlier = page.months.find((m) => m.status === 'open');
  const ready = open && left === 0;
  const refused = outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null;
  const by = month ? who(month.closed_by, month.closed_at) : who(year.closed_by, year.closed_at);
  const after = page.next ? monthName(page.next) : 'the next month';
  return (
    <>
      <Header title="Close" headline="" period={monthYear(month?.starts_on ?? year.ends_on)} figures={
        <div className="cl-count"><span>{done}</span><span>{`/${page.checks.length}`}</span><span>checks showing =</span></div>
      } periods={{ options: page.months.map((m) => ({ value: String(m.id), label: monthYear(m.starts_on) })), value: String(month?.id ?? ''),
        onPick: (id) => { const m = page.months.find((x) => String(x.id) === id); if (m) pick({ period_id: m.id, year_id: null }); } }} />
      {page.years.length > 1 ? (
        <div className="cl-years" role="tablist" aria-label="Year">{page.years.map((y) => <button key={y.id} type="button" role="tab" aria-selected={y.id === year.id} onClick={() => { if (y.id !== year.id) pick({ period_id: null, year_id: y.id }); }}>{y.label}</button>)}</div>
      ) : null}
      <Track page={page} year={year} left={left} just={just === 'closed' ? month?.id ?? null : null} onPick={pick} />
      {refused}
      <section className="cl-checks" aria-label={`Checks before closing ${name}`}>
        {page.checks.map((c, i) => (
          <Check key={c.code} c={c} n={i + 1} month={month?.starts_on ?? null} open={open} primary={c === first} just={just === c.code} busy={busy} onTick={ticks && open ? (s) => { tick(c, s); } : null}
            onEarlier={earlier && earlier.id !== month?.id ? { name: monthName(earlier.starts_on), go: () => { pick({ period_id: earlier.id, year_id: null }); } } : null} />
        ))}
      </section>
      <section className="cl-panel" aria-label={month ? 'Close the month' : 'Close the year'}>
        {open ? null : (
          <div className={just === 'closed' ? 'cl-shutter shutter' : 'cl-shutter'}>
            <span>{`${name.toUpperCase()} · CLOSED`}</span>
            <span><small>{by}</small>{month && manages && year.status === 'open' && asking === null ? <button type="button" onClick={() => { setAsking('reopen'); }}>Reopen</button> : null}<span className="cl-handle" aria-hidden="true"></span></span>
            <i aria-hidden="true"></i>
          </div>
        )}
        <span className={open ? 'cl-lock' : `cl-lock down${just === 'closed' ? ' shut' : ''}`} aria-hidden="true">{open ? <OpenLockIcon /> : <LockIcon size={40} stroke="2" />}</span>
        <div className="cl-say">
          <div>{open ? (ready ? `Ready to close ${name}` : `${plural(left, 'check', 'checks')} before closing`) : `${name} is closed`}</div>
          <div>{month ? (open ? `After closing, a ${name} change needs a reversal in ${after}.` : `Changes now go through a reversal in ${after}.`)
            : open ? `It opens the next year with its opening entries. ${name} never opens again after that.` : `Its balances are the opening entries of ${page.opening?.year ?? 'the next year'}.`}</div>
        </div>
        {open && manages && asking === null ? (
          <button type="button" className="cl-close" disabled={!ready || busy} onClick={() => { if (month) closeMonth(); else setAsking('year'); }}><LockIcon size={20} stroke="2" />{`Close ${name}`}</button>
        ) : null}
        {asking === 'year' ? (
          <span className="cl-sure"><button type="button" onClick={() => { setAsking(null); }}>Not yet</button><button type="button" className="cl-close" autoFocus disabled={busy} onClick={closeYear}>{`Close ${name} for good`}</button></span>
        ) : null}
      </section>
      {asking === 'reopen' ? (
        <form className="cl-ask" aria-label={`Reopen ${name}`} onSubmit={(e) => { e.preventDefault(); reopen(); }}>
          <label htmlFor="cl-why">{`Why reopen ${name}`}</label>
          <input id="cl-why" value={reason} autoFocus onChange={(e) => { setReason(e.target.value); }} />
          <button type="button" onClick={() => { setAsking(null); }}>Keep it closed</button>
          <button type="submit" className="main" disabled={reason.trim() === '' || busy}>Reopen it</button>
        </form>
      ) : null}
      {page.opening && !month ? <Opening o={page.opening} onRebuild={manages && page.opening.status === 'rejected' ? () => { run(REBUILD, [() => rpc('close', 'an_rebuild', { year_id: year.id })], () => undefined); } : null} busy={busy} /> : null}
    </>
  );
}
