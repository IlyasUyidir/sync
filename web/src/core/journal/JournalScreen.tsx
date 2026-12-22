import { useEffect, useState } from 'react';
import { act, useOutcome } from '../api/action';
import { ApiError, currentEpoch, rpc, rpcId } from '../api/client';
import { peek, useReading, useRpc } from '../api/useRpc';
import { Refusal } from '../Pages';
import {
  centsForDrawing, formatAmount, formatDate, formatStamp, isZero, monthName, monthYear, plural, type Amount, type IsoDate,
} from '../format';
import { Header, Pair } from '../header/Header';
import { ClipIcon, EqualsIcon, ReverseIcon, StampIcon } from '../icons';
import { firstName, initials, type Session } from '../session/session';
import { AccountT, type AccountMonth, type Movement } from './AccountT';
import { JournalList, noFilters, type Filters, type ListAt, type ListLine } from './JournalList';
import './journal.css';

// F3.1, F3.14 to F3.19: core.journal_month(), as the caller reads it.
type Line = { account_no: string; account: string; label: string | null; tax_code: string | null; debit: Amount; credit: Amount };
type Row = {
  key: string; kind: 'entry' | 'draft'; journal: string; date: IsoDate; number: string | null; piece_ref: string | null;
  label: string; party: string | null; status: string; receipt: boolean; document: string | null; debit: Amount;
  credit: Amount; balanced: boolean; amount: Amount; difference: Amount; maker: string | null; checker: string | null; validated_at: string | null;
  checkers: string[] | null; reversed_by: string | null; reverses: string | null; reverses_id: number | string | null; draft_id: string | null;
  version: number | null; entry_id: number | string | null; reason: string | null; lines: Line[];
  // core.journal_entry() only: its reversal waits as a draft, in any month
  reversal_waiting?: boolean;
};
export type Month = {
  as_of: IsoDate; from: IsoDate; to: IsoDate; journals: { code: string; label: string; count: number }[]; count: number;
  drafts: number; debit: Amount; credit: Amount; balanced: boolean; rows: Row[];
};

const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] as const;
const ALL = '';
// the actions the Journal runs: their outcome shows here (F1.13)
const ACTIONS = ['validate', 'validate-all', 'send-back', 'reverse'] as const;
// F3.10: why Validate all skipped a draft, from what the books say of it or from the database's refusal
type Skipped = { what: string; why: string };
const SKIP: Record<string, string> = { 'SYNC-PERM-02': 'your own', 'SYNC-ECR-09': 'changed', 'SYNC-ECR-10': 'changed' };
// F3.9, F3.12: the panel asks for a reason before Send back, or shows the mirror before Reverse
type Asking = { what: 'send-back' | 'reverse'; key: string };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** F3.9: the reason as `core.draft_reject` counts it: characters, without the spaces around it (btrim). */
export function reasonLength(reason: string): number {
  return [...reason.replace(/^ +| +$/g, '')].length;
}

// F3.14, P9.6: the entries whose reversal this session validated, until each first shows; kept across screens, dropped
// with the session (F1.5)
let strikes: { epoch: number; keys: Set<string> } = { epoch: -1, keys: new Set() };
function pendingStrikes(): Set<string> {
  if (strikes.epoch !== currentEpoch()) strikes = { epoch: currentEpoch(), keys: new Set() };
  return strikes.keys;
}

/** C8.22: refs repeat each fiscal year, so a reversal is tied to its entry by id. */
const sameId = (a: number | string | null, b: number | string | null) => a !== null && b !== null && String(a) === String(b);

/** F3.12: the entry's reversal waits as a draft of the month. */
const waitsReversal = (rows: Row[], r: Row) => r.kind === 'entry'
  && (r.reversal_waiting === true || rows.some((x) => x.kind === 'draft' && sameId(x.reverses_id, r.entry_id)));

/** F3.14, P9.6: the strike of a reversed entry; it plays the first time the entry shows after its reversal was validated,
 * and only then: shown again, or under reduced motion, it is drawn at once. */
function Strike({ entry }: { entry: string }) {
  const [play] = useState(() => pendingStrikes().has(entry));
  useEffect(() => { pendingStrikes().delete(entry); }, [entry]);
  return <i className={play ? 'strike play' : 'strike'} aria-hidden="true"></i>;
}

/** P8.7: core.entry_reverse answers with the reversal draft's id; an answer without one takes the path of a lost answer. */
async function reverseId(entryId: number | string): Promise<string> {
  const id = await rpc<unknown>('core', 'entry_reverse', { entry_id: entryId });
  if (typeof id === 'string' && UUID.test(id)) return id;
  throw new Error('No id in the answer of entry_reverse');
}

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
  // P9.6: the entries the last validation made, which the stamp moment plays on
  const [just, setJust] = useState<string[]>([]);
  const [skipped, setSkipped] = useState<Skipped[]>([]);
  const [asking, setAsking] = useState<Asking | null>(null);
  // F3.22: the month, or the list of lines with its filters and the entry a line picked
  const [view, setView] = useState<'month' | 'list'>('month');
  const [filters, setFilters] = useState<Filters | null>(null);
  const [listAt, setListAt] = useState<ListAt | null>(null);
  const [linePick, setLinePick] = useState<Pick<ListLine, 'entry_id' | 'entry_key'> | null>(null);
  const lineEntry = useRpc<Row>('core', 'journal_entry', view === 'list' && linePick ? { entry_id: linePick.entry_id } : null);
  const [reason, setReason] = useState('');
  // F3.6: the account whose T the panel shows, over the month of the row it was opened from; `back`: the line of the
  // row that takes the focus once the T is left (P9.9): the one it was opened from, or the first on its account
  const [tAccount, setTAccount] = useState<{ no: string; line: number; key: string; date: IsoDate } | null>(null);
  const [back, setBack] = useState<Back>(null);
  const t = useRpc<AccountMonth>('core', 'account_month', tAccount ? { account_no: tAccount.no, on_date: tAccount.date } : null);
  // P8.7: while the books are read again, what shows may be old: nothing is picked on it
  const reading = useReading();
  const outcome = useOutcome(ACTIONS);
  const month = monthName(m?.as_of ?? session.today);
  if (!m) return <Header title="Journal" headline="" period={monthYear(session.today)} />;

  const rows = m.rows;
  const shownFilters = filters ?? noFilters(m.from, m.to);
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
  const leaveT = (to: Back) => { setTAccount(null); setBack(to); };
  const pick = (d: number) => {
    if (reading) return;
    const first = rows.find((r) => dayOf(r.date) === d && shown(r));
    setDay(d);
    leaveT(null);
    if (first) setPicked(first.key);
  };
  const tab = (code: string) => { if (!reading) setJournal(code); };
  const choose = (r: Row, d: number) => { if (!reading) { setPicked(r.key); setDay(d); leaveT(null); } };
  const monday = selDay - weekday(m.from, selDay);
  const lastOfPrevious = dayOf(new Date(Date.UTC(Number(m.from.slice(0, 4)), Number(m.from.slice(5, 7)) - 1, 0)).toISOString().slice(0, 10) as IsoDate);
  const week = Array.from({ length: 7 }, (_, i) => monday + i);
  const [wStart, wEnd] = [Math.max(monday, 1), Math.min(monday + 6, days)];
  const inWeek = rows.filter((r) => dayOf(r.date) >= wStart && dayOf(r.date) <= wEnd);
  const canValidate = session.role === 'finance_manager';
  const canReverse = session.role === 'accountant';
  const busy = outcome.busy || reading;
  // P9.6: the stamp is the moment of a validation, never of another action
  const stamping = outcome.moment && (outcome.action === 'validate' || outcome.action === 'validate-all');
  // F3.9, F3.12: what the panel may still ask for, on the books as they show now
  const reversible = (r: Row) => canReverse && r.kind === 'entry' && r.entry_id !== null && r.reversed_by === null && r.reverses === null
    && !waitsReversal(rows, r);
  const askable = (what: Asking['what'], r: Row) => (what === 'reverse' ? reversible(r) : canValidate && r.kind === 'draft');
  const ask = (what: Asking['what'], r: Row) => { if (!busy && askable(what, r)) { leaveT(null); setAsking({ what, key: r.key }); setReason(''); } };
  const close = () => { setAsking(null); setReason(''); };
  // the new books no longer allow what the panel asks for (reversed meanwhile, its reversal waiting, posted): it closes
  const askedRow = asking ? rows.find((r) => r.key === asking.key) ?? (lineEntry?.key === asking.key ? lineEntry : undefined) : undefined;
  if (asking && !reading && !(askedRow && askable(asking.what, askedRow))) close();
  // F3.6: the T of the account of a line of the row the panel shows; a movement opens its entry there; the rest of a long
  // month is in the List (F3.21)
  const panelRow = view === 'list' ? (lineEntry && linePick && lineEntry.key === linePick.entry_key ? lineEntry : undefined) : selected;
  // the T belongs to a line of the row the panel shows: once the books read again no longer hold that row, its date or the
  // account, or the panel follows another row, it closes, and does not come back with them
  const tHolds = tAccount !== null && panelRow?.key === tAccount.key && panelRow.date === tAccount.date
    && panelRow.lines.some((l) => l.account_no === tAccount.no);
  const loadingRow = view === 'list' && linePick !== null && lineEntry === undefined;
  if (tAccount && !reading && !loadingRow && !tHolds) leaveT(null);
  const openT = (no: string, line: number) => {
    if (panelRow && !reading) { close(); setTAccount({ no, line, key: panelRow.key, date: panelRow.date }); }
  };
  const pickMovement = (l: Movement) => {
    if (reading) return;
    if (view === 'list') setLinePick(l); else { setPicked(l.entry_key); setDay(dayOf(l.date)); }
    leaveT(t ? { no: t.account_no, line: null } : null);
  };
  const listOf = (a: AccountMonth) => {
    if (reading) return;
    setFilters({ ...noFilters(a.from, a.to), account: a.account_no });
    setJournal(ALL);
    setView('list');
    setLinePick(null);
    leaveT(null);
  };
  // F3.14: once the database accepts the validation of a reversal, the entry it reverses strikes the first time it shows
  const willStrike = (r: Row) => { if (r.reverses_id !== null) pendingStrikes().add(`e${String(r.reverses_id)}`); };
  // F3.9, C8.3, P8.4: one approval at the version the panel shows; the panel follows the draft into its entry, and the
  // stamp plays once the new month shows it validated (P9.6). F3.11: a refusal reads the books again.
  const validate = (r: Row) => {
    if (r.draft_id === null || r.version === null || busy) return;
    leaveT(null);
    const made: string[] = [];
    void act('validate', [async () => {
      made.push(`e${await rpcId('core', 'draft_approve', { id: r.draft_id, version: r.version })}`);
      willStrike(r);
    }], () => made.every((k) => peek<Month>('core', 'journal_month')?.rows.some((x) => x.key === k) ?? false), { refusalRereads: true })
      .then(() => { if (made.length) { setJust(made); setPicked(made[0] ?? null); } });
  };
  // F3.9: Send back, with its reason, at the version the panel shows; the draft stays, sent back (C7.1)
  const sendBack = (r: Row) => {
    if (r.draft_id === null || r.version === null || busy || reasonLength(reason) < 10) return;
    let sent = false;
    void act('send-back', [async () => { await rpc('core', 'draft_reject', { id: r.draft_id, version: r.version, reason }); sent = true; }],
      () => peek<Month>('core', 'journal_month')?.rows.some((x) => x.key === r.key && x.status === 'rejected') ?? false,
      { refusalRereads: true })
      .then(() => { if (sent) close(); });
  };
  // F3.12, C9.1: the reversal draft, then its submit (C7.19), so that a finance manager can validate it; the panel follows it.
  // A refused submit leaves it a draft, and the refusal shows.
  const reverse = (r: Row) => {
    if (r.entry_id === null || busy || !reversible(r)) return;
    let made = '';
    void act('reverse', [
      async () => { made = await reverseId(r.entry_id as number | string); },
      async () => { await rpc('core', 'draft_submit', { id: made }); },
    ], () => peek<Month>('core', 'journal_month')?.rows.some((x) => x.key === `d${made}` && x.status === 'submitted') ?? false)
      .then(() => { if (made) { close(); setPicked(`d${made}`); setDay(null); } });
  };
  // F3.10: every draft of the month, in its order; one not submitted is skipped before any call, one the database refuses
  // as the maker's own, changed or blocked is skipped with that reason, and the others are validated. A lost answer stops
  // it (P8.7).
  const validateAll = () => {
    if (busy) return;
    const made: string[] = [];
    const skip: Skipped[] = [];
    const drafts = rows.filter((r) => r.kind === 'draft');
    const what = (r: Row) => piece(r) || r.label;
    const calls = drafts.flatMap((r) => {
      if (r.status !== 'submitted' || r.draft_id === null || r.version === null) {
        skip.push({ what: what(r), why: 'not submitted' });
        return [];
      }
      return [async () => {
        try {
          made.push(`e${await rpcId('core', 'draft_approve', { id: r.draft_id, version: r.version })}`);
          willStrike(r);
        } catch (e) {
          if (!(e instanceof ApiError) || e.code === '') throw e;
          skip.push({ what: what(r), why: SKIP[e.code] ?? 'blocked' });
        }
      }];
    });
    void act('validate-all', calls, () => made.length > 0).then(() => { setJust(made); setSkipped(skip); });
  };

  return (
    <>
      <Header title="Journal" headline={m.drafts ? `${m.count} rows, ${plural(m.drafts, 'draft', 'drafts')}` : `${m.count} entries`} period={monthYear(m.as_of)} figures={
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
        {/* F3.22: the month or the list (journal-view, P7.5) */}
        <div role="group" aria-label="View" className="j-tabs">
          {(['month', 'list'] as const).map((v) => (
            <button key={v} type="button" className="j-tab" aria-pressed={view === v} onClick={() => { if (!reading) { setView(v); close(); leaveT(null); } }}>
              {v === 'month' ? 'Month' : 'List'}
            </button>
          ))}
        </div>
        <span className="j-space"></span>
        {m.drafts > 0 ? (
          <>
            <span className="j-waits">{`${m.drafts}${m.drafts === 1 ? ' draft waits' : ' drafts wait'} for a stamp`}</span>
            {canValidate ? <button type="button" className="j-all" onClick={validateAll}><StampIcon />{`Validate all ${m.drafts}`}</button> : null}
          </>
        ) : null}
      </div>
      {/* F1.13: a refusal as the database says it; F3.10: what Validate all skipped, and why (P7.12: to approve) */}
      {outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null}
      {skipped.length && !outcome.busy ? (
        <p className="j-skipped" role="status">{`Skipped ${skipped.length}: ${skipped.map((s) => `${s.what}, ${s.why}`).join('; ')}`}</p>
      ) : null}
      <div className="jwrap">
        {view === 'list' ? (
          <div className="jlist">
            <JournalList journal={journal} filters={shownFilters} onFilters={setFilters} onClear={() => { setFilters(null); }}
              at={listAt} onAt={setListAt} reading={reading} picked={linePick?.entry_key ?? null} onPick={(l) => { if (!reading) { setLinePick(l); close(); leaveT(null); } }} />
          </div>
        ) : (
        <section className="cal" aria-label={monthYear(m.as_of)}>
          <div className="cal-head">
            <span className="cal-month">{month}</span>
            <span className="cal-line">{`${m.count} rows, ${m.drafts} drafts waiting`}</span>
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
            <span className="week-sub">{`${inWeek.length} rows, ${inWeek.filter((r) => r.kind === 'draft').length} drafts`}</span>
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
                        {struck ? <Strike entry={r.key} /> : null}
                        <span className={struck ? 'item-amt struck' : 'item-amt'}>
                          {stamping && just.includes(r.key) ? (
                            <span className="mini" ref={(el) => { el?.style.setProperty('--delay', `${just.indexOf(r.key) * 0.22}s`); }}>
                              {r.checker ? initials(r.checker) : ''}
                            </span>
                          ) : null}{formatAmount(r.amount)}
                        </span>
                      </button>
                    );
                  })}
                  {items.length === 0 ? <span className="wday-empty">Nothing booked</span> : null}
                </div>
              </div>
            );
          })}
        </section>
        )}
        <aside aria-label="Selected entry" className="sel">
          {t && panelRow && tAccount && tHolds ? (
            <AccountT a={t} from={piece(panelRow) || panelRow.label} onBack={() => { if (!reading) leaveT({ no: tAccount.no, line: tAccount.line }); }} onPick={pickMovement} onList={() => { listOf(t); }} />
          ) : view === 'list' ? (panelRow && lineEntry ? (
            <Panel r={lineEntry} back={back} onAccount={openT} today={m.as_of} canValidate={false} canReverse={canReverse} stamped={false}
              waiting={waitsReversal(rows, lineEntry)} asking={asking?.key === lineEntry.key && askable(asking.what, lineEntry) ? asking.what : null}
              reason={reason} busy={busy} onReason={setReason} onAsk={(what) => ask(what, lineEntry)} onCancel={close}
              onValidate={() => undefined} onSendBack={() => undefined} onReverse={() => reverse(lineEntry)} />
          ) : null) : selected ? (
            <Panel r={selected} back={back} onAccount={openT} today={m.as_of} canValidate={canValidate} canReverse={canReverse}
              stamped={stamping && just.includes(selected.key)} waiting={waitsReversal(rows, selected)}
              asking={asking?.key === selected.key && askable(asking.what, selected) ? asking.what : null} reason={reason} busy={busy} onReason={setReason}
              onAsk={(what) => ask(what, selected)} onCancel={close} onValidate={() => validate(selected)}
              onSendBack={() => sendBack(selected)} onReverse={() => reverse(selected)} />
          ) : null}
        </aside>
      </div>
    </>
  );
}

/** The line that takes the focus after a T: the one it was opened from, or (`line` null) the first on the account. */
type Back = { no: string; line: number | null } | null;

/** The lines of a row, debits first, as the panel lists them; with `onAccount`, a line's account opens its T (F3.6). */
function LineRows({ lines, back = null, onAccount }: { lines: Line[]; back?: Back; onAccount?: (no: string, line: number) => void }) {
  const all = lines.map((l, i) => ({ l, i }));
  const debits = all.filter(({ l }) => !isZero(l.debit));
  const credits = all.filter(({ l }) => !isZero(l.credit));
  const focus = back === null ? undefined : back.line ?? [...debits, ...credits].find(({ l }) => l.account_no === back.no)?.i;
  const name = (l: Line, i: number) => {
    const text = <>{`${l.account_no} `}<span className="line-account">{l.account}</span></>;
    return onAccount
      ? <button type="button" className="line-name" autoFocus={focus === i} onClick={() => { onAccount(l.account_no, i); }}>{text}</button>
      : <span className="line-name">{text}</span>;
  };
  return (
    <>
      {debits.map(({ l, i }) => (
        <div key={`d${i}`} className="line">
          {name(l, i)}
          <span className="line-amt">{formatAmount(l.debit)}</span><span></span>
        </div>
      ))}
      {credits.map(({ l, i }) => (
        <div key={`c${i}`} className="line">
          {name(l, i)}
          <span></span><span className="line-amt">{formatAmount(l.credit)}</span>
        </div>
      ))}
    </>
  );
}

/** C9.2: the reversal's lines: the same, debit and credit swapped. */
const mirror = (lines: Line[]): Line[] => lines.map((l) => ({ ...l, debit: l.credit, credit: l.debit }));

/** F3.5, F3.18: the selected entry or draft; Validate and Send back (F3.9), Reverse (F3.12). */
function Panel({ r, today, canValidate, canReverse, stamped, waiting, asking, reason, busy, back, onAccount, onReason, onAsk, onCancel,
  onValidate, onSendBack, onReverse }: {
  r: Row; today: IsoDate; canValidate: boolean; canReverse: boolean; stamped: boolean; waiting: boolean;
  asking: Asking['what'] | null; reason: string; busy: boolean; back: Back; onAccount: (no: string, line: number) => void; onReason: (v: string) => void; onAsk: (what: Asking['what']) => void;
  onCancel: () => void; onValidate: () => void; onSendBack: () => void; onReverse: () => void;
}) {
  const draft = r.kind === 'draft';
  const struck = r.reversed_by !== null;
  const sentBack = draft && r.status === 'rejected';
  const short = 10 - reasonLength(reason);
  const reversible = !draft && !struck && r.reverses === null && canReverse;
  return (
    <article className={`sel-card${draft ? ' draft' : ''}${stamped ? ' thunk' : ''}`}>
      <div className="sel-head">
        <h2 className={struck ? 'sel-party struck' : 'sel-party'}>{r.party ?? ''}</h2>
        {draft
          ? <span className="maker" title={`Draft by ${r.maker ? firstName(r.maker) : ''}`}>{r.maker ? initials(r.maker) : ''}</span>
          : <span className={stamped ? 'stamp stampin' : 'stamp'} title={`Validated by ${r.checker ? firstName(r.checker) : ''}`}>{r.checker ? initials(r.checker) : ''}</span>}
      </div>
      <div className="sel-meta mono">
        <span>{piece(r)}</span>
        <span>{formatDate(r.date)}</span>
        {sentBack
          ? <span>{`${who(r)} `}<span className="sent">sent back</span></span>
          : draft || r.validated_at === null
            ? <span>{`${who(r)} `}waiting</span>
            : <span>{`${who(r)} `}<span data-mask>{formatStamp(r.validated_at)}</span></span>}
        {r.document ? <span><ClipIcon />{` ${r.document}`}</span> : null}
        {draft && !r.receipt ? <span className="no-receipt">no receipt</span> : null}
      </div>
      {/* F3.18: the reason it was sent back with (P7.12: to approve) */}
      {sentBack && r.reason !== null ? <p className="sent-back"><b>Sent back</b>{r.reason}</p> : null}
      <div className="lines mono">
        <div className="line line-head"><span className="line-name">{r.label}</span><span className="line-amt">debit</span><span className="line-amt">credit</span></div>
        <LineRows lines={r.lines} back={back} onAccount={onAccount} />
        <div className="line line-total">
          {/* C7.9: an unbalanced draft shows its difference (P7.12: to approve) */}
          <span>{r.balanced ? <span className="line-mark" role="img" aria-label="Debit equals credit"><EqualsIcon size={10} stroke="2.8" /></span>
            : <span className="difference">{`Difference ${formatAmount(r.difference)}`}</span>}</span>
          <span className="line-amt">{formatAmount(r.debit)}</span>
          <span className="line-amt">{formatAmount(r.credit)}</span>
        </div>
      </div>
      {/* F3.9: the reason, before Send back (P7.12: to approve) */}
      {asking === 'send-back' ? (
        <div className="reason">
          <label className="reason-label" htmlFor="reason">Why it goes back</label>
          <textarea id="reason" value={reason} autoFocus onChange={(e) => { onReason(e.target.value); }}></textarea>
          {short > 0 ? <span className="reason-hint">{plural(short, 'more character', 'more characters')}</span> : null}
        </div>
      ) : null}
      {/* F3.12: the mirror lines, before anything is written (P7.12: to approve) */}
      {asking === 'reverse' ? (
        <div className="mirror">
          <div className="mirror-head">{`Reversal of ${r.number ?? ''}`}<span>{formatDate(today)}</span></div>
          <div className="lines mono"><LineRows lines={mirror(r.lines)} /></div>
          <p className="mirror-note">{`Goes to a finance manager to validate. ${r.number ?? ''} stays as it is.`}</p>
        </div>
      ) : null}
      <div className="sel-actions">
        {asking !== null ? (
          <>
            <button type="button" className="j-out" onClick={onCancel}>Cancel</button>
            {asking === 'send-back'
              ? <button type="button" className="j-outv" disabled={busy || short > 0} onClick={onSendBack}>Send back</button>
              : <button type="button" className="j-outv" disabled={busy} onClick={onReverse}><ReverseIcon />Reverse</button>}
          </>
        ) : null}
        {asking === null && draft && canValidate ? (
          <><button type="button" className="j-out" onClick={() => { onAsk('send-back'); }}>Send back</button>
            <button type="button" className="j-outv" onClick={onValidate}>Validate</button></>
        ) : null}
        {asking === null && reversible && !waiting
          ? <button type="button" className="j-out" onClick={() => { onAsk('reverse'); }}><ReverseIcon />Reverse</button> : null}
        {reversible && waiting ? <span className="reversed-by mono">reversal waiting</span> : null}
        {struck ? <span className="reversed-by mono">{`reversed by ${r.reversed_by ?? ''}`}</span> : null}
      </div>
    </article>
  );
}
