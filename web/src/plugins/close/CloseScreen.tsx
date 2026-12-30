import { useState } from 'react';
import { act, useOutcome } from '../../core/api/action';
import { rpc } from '../../core/api/client';
import { peek, useReading, useRpc } from '../../core/api/useRpc';
import { formatStamp, monthName, monthYear, plural, shortMonth, type IsoDate } from '../../core/format';
import { Header } from '../../core/header/Header';
import { LockIcon, OpenLockIcon } from '../../core/icons';
import { Refusal } from '../../core/Pages';
import { vars } from '../../core/page/stage';
import { firstName, type Session } from '../../core/session/session';
import { Check, type Checked } from './Check';
import { Front, Passed } from './ClosedMonth';
import { Opening, openingLine, SeeThem, useBlocks, type Opened } from './Opening';
import { ClosedYear, OpenYear, yearLine, type Month } from './Year';
import '../../core/journal/journal.css';
import './close.css';
import { tr } from '../../core/lang';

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
const STAMP = 'close-stamp';
const ACTIONS = [TICK, CLOSE, REOPEN, YEAR, REBUILD, STAMP] as const;

const who = (name: string | null, stamp: string | null) => tr`by ${firstName(name ?? '')}${stamp === null ? '' : tr` on ${formatStamp(stamp).slice(0, 10)}`}`;

/** F8.28: the months of the year on a line; a month or the year is opened on it. */
function Track({ page, year, left, just, onPick }: { page: Page; year: NonNullable<Page['year']>; left: number; just: number | null; onPick: (a: At) => void }) {
  const closed = page.months.filter((m) => m.status !== 'open').length;
  return (
    <section className="st-card cl-track" aria-label={tr`The year ${year.label}`}>
      <div ref={vars({ '--n': String(page.months.length + 1), '--k': String(closed) })}>
        <i aria-hidden="true"></i>{closed ? <i className="done" aria-hidden="true"></i> : null}
        {page.months.map((m) => {
          const past = m.status !== 'open';
          const here = m.id === page.period_id;
          const name = shortMonth(m.starts_on);
          const said = past ? tr`${name}, closed ${who(m.closed_by, m.closed_at)}` : here ? tr`${name}, open, ${plural(left, 'check', 'checks')} left` : tr`${name}, open`;
          return (
            <button key={m.id} type="button" className={past ? 'past' : here ? 'here' : undefined} aria-label={said} title={said} aria-current={here ? 'true' : undefined} onClick={() => { onPick({ period_id: m.id, year_id: null }); }}>
              <span className={past && just === m.id ? 'snap' : undefined}>{past ? <LockIcon size={18} stroke="2.2" /> : here ? '≠' : null}</span>{name}
            </button>
          );
        })}
        <button type="button" className={year.status === 'open' ? undefined : 'past'} aria-label={year.status === 'open' ? tr`The year ${year.label}, not closed` : tr`${year.label} closed ${who(year.closed_by, year.closed_at)}`} onClick={() => { onPick({ period_id: null, year_id: year.id }); }}>
          <span><LockIcon size={18} stroke="2.2" /></span>{year.label}
        </button>
      </div>
    </section>
  );
}

/** F8.28 to F8.31: the closing of a month, and of the year. */
export function CloseScreen({ session }: { session: Session }) {
  const [where, setWhere] = useState<At>({ period_id: null, year_id: null });
  const [opening, setOpening] = useState(false);
  const answer = useRpc<Page>('close', 'screen', where);
  const [last, setLast] = useState<Page | undefined>(answer);
  if (answer && answer !== last) setLast(answer);
  const [just, setJust] = useState<string | null>(null);
  const [sure, setSure] = useState(false);
  // why a month was opened again, while it stays in view
  const [reopened, setReopened] = useState<{ id: number; why: string } | null>(null);
  const outcome = useOutcome(ACTIONS);
  const reading = useReading();
  const busy = outcome.busy || reading;
  const page = answer ?? last;
  const blocks = useBlocks(opening && page?.opening ? page.year?.id ?? null : null);
  if (!page) return <Header title={tr('Close')} headline="" period={monthYear(session.today)} />;
  const { year } = page;
  if (!year) return <><Header title={tr('Close')} headline="" period={monthYear(page.as_of)} /><section className="cl-checks cl-none" aria-label={tr('Close')}><p>{tr('No fiscal year yet: the finance manager opens the first one in Settings.')}</p></section></>;

  const month = page.months.find((m) => m.id === page.period_id) ?? null;
  const name = month ? monthName(month.starts_on) : year.label;
  const open = (month ?? year).status === 'open';
  const left = page.checks.filter((c) => !c.ok).length;
  const done = page.checks.length - left;
  const manages = session.role === 'finance_manager';
  const ticks = session.role !== 'auditor';
  const go = (a: At, over = false) => { if (!busy) { setWhere(a); setOpening(over); setJust(null); setSure(false); setReopened(null); } };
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
    run(CLOSE, [() => rpc('core', 'period_close', { period_id: month.id })], () => { setReopened(null); setJust(peek<Page>('close', 'screen', stay)?.months.find((m) => m.id === month.id)?.status === 'open' ? null : 'closed'); });
  };
  const reopen = (why: string) => { if (month) run(REOPEN, [() => rpc('core', 'period_reopen', { period_id: month.id, reason: why })], () => { setReopened({ id: month.id, why }); setJust(null); }); };
  const closeYear = () => { setWhere({ period_id: null, year_id: year.id }); run(YEAR, [() => rpc('close', 'year_close', { year_id: year.id })], () => { setSure(false); setJust('closed'); }); };
  const earlier = page.months.find((m) => m.status === 'open');
  const ready = open && left === 0;
  const refused = outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null;
  const after = page.next ? monthName(page.next) : tr('the next month');
  // F8.31: the entries that open a year are those of the year before it
  const before = page.years[page.years.findIndex((y) => y.id === year.id) - 1];
  const toOpening = before ? () => { go({ period_id: null, year_id: before.id }, true); } : null;
  const shows = opening && !month ? page.opening : null;
  // just opened again with nothing left to do: it can be closed at once
  const again = month !== null && open && left === 0 && reopened?.id === month.id ? reopened : null;
  const calm = month !== null && (!open || again !== null);
  const headline = shows ? openingLine(shows, manages)(year.label) : again ? tr`${name} is open again` : month ? (open ? '' : tr`${name} is closed`) : open ? yearLine(year.label, page.months, left, page.as_of) : tr`${name} is closed`;
  return (
    <>
      <Header title={tr('Close')} headline={headline} period={shows ? monthYear(blocks?.starts_on ?? shows.date ?? year.ends_on) : month ? monthYear(month.starts_on) : tr`Year ${year.label}`} figures={shows ? null : (
        <div className="cl-count"><span>{done}</span><span>{`/${page.checks.length}`}</span>{month && !calm ? <span>{tr('checks showing =')}</span> : null}</div>
      )} periods={{ options: page.months.map((m) => ({ value: String(m.id), label: monthYear(m.starts_on) })), value: String(month?.id ?? ''),
        onPick: (id) => { const m = page.months.find((x) => String(x.id) === id); if (m) go({ period_id: m.id, year_id: null }); } }} />
      {page.years.length > 1 ? (
        <div className="st-bar cl-top">
          <div className="st-tabs" role="group" aria-label={tr('Year')}>{page.years.map((y) => <button key={y.id} type="button" aria-pressed={y.id === year.id} onClick={() => { if (y.id !== year.id || month || opening) go({ period_id: null, year_id: y.id }); }}>{y.label}</button>)}</div>
          <span className="st-gap"></span>
          {shows ? <SeeThem o={shows} /> : null}
        </div>
      ) : <div className="cl-first"></div>}
      {shows ? (blocks ? <Opening o={shows} blocks={blocks} year={year} just={just === 'stamped'} busy={busy} refused={outcome.refused}
        onStamp={manages ? (id, version) => { run(STAMP, [() => rpc('core', 'draft_approve', { id, version })], () => { setJust('stamped'); }); } : null}
        onRebuild={manages ? () => { run(REBUILD, [() => rpc('close', 'an_rebuild', { year_id: year.id })], () => undefined); } : null} /> : <section className="st-card cl-opening" aria-busy="true" aria-label={tr('Opening')}></section>)
        : !month ? (open ? (
          <OpenYear label={year.label} months={page.months} checks={page.checks} as_of={page.as_of} just={just} busy={busy} refused={outcome.refused} sure={sure} onSure={manages ? setSure : null} onClose={closeYear}
            onTick={ticks ? tick : null} onMonth={(id) => { go({ period_id: id, year_id: null }); }} onOpening={toOpening} />
        ) : <>{refused}<ClosedYear label={year.label} by={who(year.closed_by, year.closed_at)} just={just === 'closed'} next={page.opening?.year ?? null} onOpening={() => { go({ period_id: null, year_id: year.id }, true); }} /></>)
          : (
            <>
              <Track page={page} year={year} left={left} just={just === 'closed' ? month.id : null} onPick={go} />
              {refused}
              {calm ? (
                <>
                  <Passed checks={page.checks} name={name} />
                  <Front key={month.id} month={month.starts_on} by={who(month.closed_by, month.closed_at)} at={open ? 'open' : 'shut'} just={just === 'closed'} reason={again?.why ?? ''} busy={busy}
                    onAsk={manages && year.status === 'open'} onKeep={() => { setJust(null); }} onReopen={reopen} onClose={manages ? closeMonth : null} />
                </>
              ) : (
                <>
                  <section className="cl-checks" aria-label={tr`Checks before closing ${name}`}>
                    {page.checks.map((c, i) => (
                      <Check key={c.code} c={c} n={i + 1} month={month.starts_on} open={open} primary={c === first} just={just === c.code} busy={busy} onTick={ticks ? (s) => { tick(c, s); } : null}
                        onEarlier={earlier && earlier.id !== month.id ? { name: monthName(earlier.starts_on), go: () => { go({ period_id: earlier.id, year_id: null }); } } : null}
                        onOpening={toOpening} />
                    ))}
                  </section>
                  <section className="cl-panel" aria-label={tr('Close the month')}>
                    <span className="cl-lock" aria-hidden="true"><OpenLockIcon /></span>
                    <div className="cl-say">
                      <div>{ready ? tr`Ready to close ${name}` : tr`${plural(left, 'check', 'checks')} before closing`}</div>
                      <div>{tr`After closing, a ${name} change needs a reversal in ${after}.`}</div>
                    </div>
                    {manages ? <button type="button" className="cl-close" disabled={!ready || busy} onClick={closeMonth}><LockIcon size={20} stroke="2" />{tr`Close ${name}`}</button> : null}
                  </section>
                </>
              )}
            </>
          )}
    </>
  );
}
