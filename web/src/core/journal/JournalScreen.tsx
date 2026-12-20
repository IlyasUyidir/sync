import { useState } from 'react';
import { useReading, useRpc } from '../api/useRpc';
import {
  centsForDrawing, formatAmount, formatDate, formatStamp, isZero, monthName, monthYear, plural, type Amount, type IsoDate,
} from '../format';
import { Header, Pair } from '../header/Header';
import { ClipIcon, EqualsIcon, ReverseIcon, StampIcon } from '../icons';
import { firstName, initials, type Session } from '../session/session';
import './journal.css';

// F3.1, F3.14 to F3.19: core.journal_month(), as the caller reads it.
type Line = { account_no: string; account: string; label: string | null; tax_code: string | null; debit: Amount; credit: Amount };
type Row = {
  key: string; kind: 'entry' | 'draft'; journal: string; date: IsoDate; number: string | null; piece_ref: string | null;
  label: string; party: string | null; status: string; receipt: boolean; document: string | null; debit: Amount;
  credit: Amount; balanced: boolean; amount: Amount; difference: Amount; maker: string | null; checker: string | null; validated_at: string | null;
  checkers: string[] | null; reversed_by: string | null; reverses: string | null; draft_id: string | null;
  version: number | null; lines: Line[];
};
export type Month = {
  as_of: IsoDate; from: IsoDate; to: IsoDate; journals: { code: string; label: string; count: number }[]; count: number;
  drafts: number; debit: Amount; credit: Amount; balanced: boolean; rows: Row[];
};

const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] as const;
const ALL = '';

function dayOf(d: IsoDate): number {
  return Number(d.slice(8, 10));
}

/** 0 for Monday … 6 for Sunday, of a day of the month that starts on `from`. */
function weekday(from: IsoDate, day: number): number {
  const [y, m] = from.split('-').map(Number) as [number, number];
  return (new Date(Date.UTC(y, m - 1, day)).getUTCDay() + 6) % 7;
}

/** F3.18: an entry shows its number; a draft has none yet, so its piece reference. */
const piece = (r: Row) => (r.kind === 'entry' ? r.number : r.piece_ref) ?? '';

/** F3.14: a bar of the strip, its height drawn from the row's larger side, as the mockup draws it (P8.3: for drawing only). */
function barHeight(a: Amount): string {
  return `${Math.max(8, Math.round(Math.sqrt(Number(centsForDrawing(a)) / 100) / 1.6))}px`;
}

/** F3.18: who made it, and who validates it (a draft: the finance managers who may, R.6). */
function who(r: Row): string {
  const to = r.kind === 'entry' ? (r.checker ? [r.checker] : []) : (r.checkers ?? []);
  const maker = r.maker ? firstName(r.maker) : '';
  return to.length ? `${maker} → ${to.map(firstName).join(', ')}` : maker;
}

export function JournalScreen({ session }: { session: Session }) {
  const m = useRpc<Month>('core', 'journal_month');
  const [journal, setJournal] = useState(ALL);
  const [picked, setPicked] = useState<string | null>(null);
  const [day, setDay] = useState<number | null>(null);
  // P8.7: while the books are read again, what shows may be old: nothing is picked on it
  const reading = useReading();
  const month = monthName(m?.as_of ?? session.today);
  if (!m) return <Header title="Journal" headline="" period={monthYear(session.today)} />;

  const rows = m.rows;
  const shown = (r: Row) => journal === ALL || r.journal === journal;
  // F3.17: the panel opens on the month's latest draft, else its latest entry. A picked row the new books no longer hold
  // gives way to the first row of its day in the tab, else to the opening row, whose day then shows.
  const explicit = rows.find((r) => r.key === picked);
  const onDay = picked !== null && !explicit && day !== null ? rows.find((r) => dayOf(r.date) === day && shown(r)) : undefined;
  const opening = rows.findLast((r) => r.kind === 'draft') ?? rows.at(-1);
  const selected = explicit ?? onDay ?? opening;
  const lost = picked !== null && !explicit && !onDay;
  const selDay = (lost ? null : day) ?? (selected ? dayOf(selected.date) : dayOf(m.as_of));
  const today = dayOf(m.as_of);
  const days = dayOf(m.to);
  const pick = (d: number) => {
    if (reading) return;
    const first = rows.find((r) => dayOf(r.date) === d && shown(r));
    setDay(d);
    if (first) setPicked(first.key);
  };
  const tab = (code: string) => { if (!reading) setJournal(code); };
  const choose = (r: Row, d: number) => { if (!reading) { setPicked(r.key); setDay(d); } };
  const monday = selDay - weekday(m.from, selDay);
  const lastOfPrevious = dayOf(new Date(Date.UTC(Number(m.from.slice(0, 4)), Number(m.from.slice(5, 7)) - 1, 0)).toISOString().slice(0, 10) as IsoDate);
  const week = Array.from({ length: 7 }, (_, i) => monday + i);
  const [wStart, wEnd] = [Math.max(monday, 1), Math.min(monday + 6, days)];
  const inWeek = rows.filter((r) => dayOf(r.date) >= wStart && dayOf(r.date) <= wEnd);
  const canValidate = session.role === 'finance_manager';
  const canReverse = session.role === 'accountant';

  return (
    <>
      <Header title="Journal" headline={`${m.count} entries`} period={monthYear(m.as_of)} figures={
        <Pair left={{ value: formatAmount(m.debit), label: 'Debit' }} right={{ value: formatAmount(m.credit), label: 'Credit' }}
          mark={m.balanced ? <span className="pair-mark" role="img" aria-label="Debit equals credit"><EqualsIcon size={20} stroke="2.4" /></span> : null} />
      } />
      <div className="j-bar">
        <div role="tablist" aria-label="Journals" className="j-tabs">
          {[{ code: ALL, label: 'All', count: m.count }, ...m.journals].map((j) => (
            <button key={j.code} type="button" className="j-tab" role="tab" aria-selected={journal === j.code} onClick={() => tab(j.code)}>
              {j.label}<span className="j-tab-n">{j.count}</span>
            </button>
          ))}
        </div>
        <span className="j-space"></span>
        {m.drafts > 0 ? (
          <>
            <span className="j-waits">{`${m.drafts}${m.drafts === 1 ? ' draft waits' : ' drafts wait'} for a stamp`}</span>
            {/* F3.10: in the next part of this slice */}
            {canValidate ? <button type="button" className="j-all" disabled><StampIcon />{`Validate all ${m.drafts}`}</button> : null}
          </>
        ) : null}
      </div>
      <div className="jwrap">
        <section className="cal" aria-label={monthYear(m.as_of)}>
          <div className="cal-head">
            <span className="cal-month">{month}</span>
            <span className="cal-line">{`${m.count} entries, ${m.drafts} drafts waiting`}</span>
          </div>
          <div className="cal-scroll">
            <div className="strip" ref={(el) => { el?.style.setProperty('--days', String(days)); }}>
              {Array.from({ length: days }, (_, i) => i + 1).map((d) => {
                const es = rows.filter((r) => dayOf(r.date) === d && shown(r));
                const wd = weekday(m.from, d);
                return (
                  <button key={d} type="button" className={d === today ? 'strip-day today' : 'strip-day'} aria-pressed={d === selDay}
                    title={`${d} ${month}, ${plural(es.length, 'entry', 'entries')}`} onClick={() => pick(d)}>
                    <span className="strip-bars">
                      {es.map((r) => (
                        <i key={r.key} className={`bar${r.kind === 'draft' ? ' draft' : r === selected ? ' selected' : r.journal === 'OD' ? ' general' : ''}`}
                          ref={(el) => { el?.style.setProperty('--h', barHeight(r.amount)); }}></i>
                      ))}
                    </span>
                    <span className={wd >= 5 ? 'strip-wd weekend' : 'strip-wd'}>{WEEKDAYS[wd]?.slice(0, 1)}</span>
                    <span className="strip-d">{d}</span>
                  </button>
                );
              })}
            </div>
          </div>
          <div className="cal-rule"></div>
          <div className="week-head">
            <span className="week-title">{`Week of ${wStart} ${month}`}</span>
            <span className="week-sub">{`${inWeek.length} entries, ${inWeek.filter((r) => r.kind === 'draft').length} drafts`}</span>
          </div>
          {week.map((d) => {
            const outside = d < 1 || d > days;
            const label = d < 1 ? lastOfPrevious + d : d > days ? d - days : d;
            const items = outside ? [] : rows.filter((r) => dayOf(r.date) === d && shown(r));
            return (
              <div key={d} className="wday">
                <div className={`wday-date${outside ? ' outside' : d === today ? ' today' : ''}`}>
                  <span className="wday-d">{label}</span>
                  <span className="wday-wd">{WEEKDAYS[(((weekday(m.from, 1) + d - 1) % 7) + 7) % 7]}</span>
                </div>
                <div className="wday-items">
                  {items.map((r) => {
                    const struck = r.reversed_by !== null;
                    return (
                      <button key={r.key} type="button" className={r.kind === 'draft' ? 'item draft' : 'item'} aria-pressed={r === selected}
                        onClick={() => choose(r, d)}>
                        <b className={struck ? 'item-piece struck' : 'item-piece'}>{piece(r)}</b>
                        <span className="item-text"><span className="item-party">{r.party ?? ''}</span> <span className="item-label">{r.label}</span></span>
                        {struck ? <i className="strike" aria-hidden="true"></i> : null}
                        <span className={struck ? 'item-amt struck' : 'item-amt'}>{formatAmount(r.amount)}</span>
                      </button>
                    );
                  })}
                  {items.length === 0 ? <span className="wday-empty">Nothing booked</span> : null}
                </div>
              </div>
            );
          })}
        </section>
        <aside aria-label="Selected entry" className="sel">
          {selected ? <Panel r={selected} canValidate={canValidate} canReverse={canReverse} /> : null}
        </aside>
      </div>
    </>
  );
}

/** F3.5, F3.18: the selected entry or draft. Its actions come with the next part of this slice (F3.9, F3.12). */
function Panel({ r, canValidate, canReverse }: { r: Row; canValidate: boolean; canReverse: boolean }) {
  const draft = r.kind === 'draft';
  const struck = r.reversed_by !== null;
  const debits = r.lines.filter((l) => !isZero(l.debit));
  const credits = r.lines.filter((l) => !isZero(l.credit));
  return (
    <article className={draft ? 'sel-card draft' : 'sel-card'}>
      <div className="sel-head">
        <h2 className={struck ? 'sel-party struck' : 'sel-party'}>{r.party ?? ''}</h2>
        {draft
          ? <span className="maker" title={`Draft by ${r.maker ? firstName(r.maker) : ''}`}>{r.maker ? initials(r.maker) : ''}</span>
          : <span className="stamp" title={`Validated by ${r.checker ? firstName(r.checker) : ''}`}>{r.checker ? initials(r.checker) : ''}</span>}
      </div>
      <div className="sel-meta mono">
        <span>{piece(r)}</span>
        <span>{formatDate(r.date)}</span>
        {draft || r.validated_at === null
          ? <span>{`${who(r)} waiting`}</span>
          : <span>{`${who(r)} `}<span data-mask>{formatStamp(r.validated_at)}</span></span>}
        {r.document ? <span><ClipIcon />{` ${r.document}`}</span> : null}
        {draft && !r.receipt ? <span className="no-receipt">no receipt</span> : null}
      </div>
      <div className="lines mono">
        <div className="line line-head"><span className="line-name">{r.label}</span><span className="line-amt">debit</span><span className="line-amt">credit</span></div>
        {debits.map((l, i) => (
          <div key={`d${i}`} className="line">
            <span className="line-name">{`${l.account_no} `}<span className="line-account">{l.account}</span></span>
            <span className="line-amt">{formatAmount(l.debit)}</span><span></span>
          </div>
        ))}
        {credits.map((l, i) => (
          <div key={`c${i}`} className="line">
            <span className="line-name">{`${l.account_no} `}<span className="line-account">{l.account}</span></span>
            <span></span><span className="line-amt">{formatAmount(l.credit)}</span>
          </div>
        ))}
        <div className="line line-total">
          {/* C7.9: an unbalanced draft shows its difference (P7.12: to approve) */}
          <span>{r.balanced ? <span className="line-mark" role="img" aria-label="Debit equals credit"><EqualsIcon size={10} stroke="2.8" /></span>
            : <span className="difference">{`Difference ${formatAmount(r.difference)}`}</span>}</span>
          <span className="line-amt">{formatAmount(r.debit)}</span>
          <span className="line-amt">{formatAmount(r.credit)}</span>
        </div>
      </div>
      <div className="sel-actions">
        {draft && canValidate ? (
          <><button type="button" className="j-out" disabled>Send back</button><button type="button" className="j-outv" disabled>Validate</button></>
        ) : null}
        {!draft && !struck && r.reverses === null && canReverse
          ? <button type="button" className="j-out" disabled><ReverseIcon />Reverse</button> : null}
        {struck ? <span className="reversed-by mono">{`reversed by ${r.reversed_by ?? ''}`}</span> : null}
      </div>
    </article>
  );
}
