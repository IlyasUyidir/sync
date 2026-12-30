import { useState, type ReactNode } from 'react';
import { Link } from 'react-router';
import { act, useOutcome } from '../../core/api/action';
import { rpcId } from '../../core/api/client';
import { peek, useReading, useRpc } from '../../core/api/useRpc';
import { Refusal } from '../../core/Pages';
import { SyncMark } from '../../core/components/SyncMark';
import { BankStroke, ClockIcon, DraftsStroke, InboxStroke, LateStroke, LockSmall } from '../../core/icons';
import { Header } from '../../core/header/Header';
import {
  centsForDrawing, formatAmount, formatDate, formatStamp, isZero, monthName, monthYear, plural, type Amount, type IsoDate,
} from '../../core/format';
import { firstName, initials, type Session } from '../../core/session/session';
import './home.css';
import { msg, tr } from '../../core/lang';

// F9.14 to F9.22: home.board(), as the caller reads it.
type DraftRow = {
  draft_id: string; version: number; status: string; piece_ref: string | null; label: string; amount: Amount; document: boolean;
  invoice_id: string | null; maker_name: string;
};
type BankRow = { account_no: string; side: 'statement' | 'ledger'; date: IsoDate; label: string; amount: Amount };
type InboxRow = { document_id: string; filename: string; received_at: string; received_by_name: string };
type LateRow = {
  invoice_id: string; number: string; party_id: string; party_name: string; days_late: number; amount: Amount; reminded: boolean;
};
type Activity = {
  kind: 'validated' | 'drafted' | 'rejected'; at: string; user_id: string; user_name: string; piece_ref: string | null;
  label: string; entry_id: number | string | null; draft_id: string;
};
export type Board = {
  as_of: IsoDate;
  drafts: { count: number; total: Amount; makers: string[]; in_period: number; rows: DraftRow[] };
  bank: { statement: Amount; ledger: Amount; gap: Amount; open: number; rows: BankRow[] };
  inbox: { count: number; rows: InboxRow[] };
  late: { count: number; total: Amount; customers: number; reminded: number; max_days: number | null; rows: LateRow[] };
  close: { starts_on: IsoDate; drafts: boolean; bank: boolean; tva: boolean; checklist: boolean; done: number } | null;
  tva: {
    period_from: IsoDate; deadline: IsoDate; days_left: number; alert: boolean; collected: Amount | null;
    deductible: Amount | null; due: Amount | null;
  } | null;
  latest: Activity[];
};
// F9.11: no cash before the first fiscal year, so no projection either.
type Kpis = { cash: Amount | null };
type Week = { last_day: IsoDate; ending_cash: Amount | null; negative: boolean };

type Kind = 'drafts' | 'bank' | 'inbox' | 'late';
type Tone = 'orange' | 'violet' | 'muted';
type Row = { key: string; a: string; b: string; note: string; tone: Tone; amount: string };
type Task = {
  kind: Kind; title: string; metric: string; sub: string; open: boolean; status: string; tone: Tone; from: string;
  to: string; left: string; right: string; same: boolean; unit: string; act: string | null; href: string; go: string;
  /** the act opens its screen, as the mockup's link branch does (a Bank or Inbox task is done there) */
  link: boolean;
  rows: Row[];
};

const ICONS: Record<Kind, (p: { size: number; hidden?: boolean }) => ReactNode> = {
  drafts: DraftsStroke, bank: BankStroke, inbox: InboxStroke, late: LateStroke,
};
const ZERO = '0,00';
// the actions Home runs: their outcome shows here (F1.13)
const ACTIONS = ['drafts', 'late'] as const;

export function tasks(b: Board, session: Session): Task[] {
  // F9.1: the board is as of the books' day, which may have moved since the session began
  const month = monthName(b.as_of);
  const d = b.drafts;
  const drafts: Task = {
    kind: 'drafts', title: tr('Drafts'), metric: String(d.count), sub: tr`${formatAmount(d.total)} to stamp`, open: d.count > 0,
    status: d.in_period > 0 ? tr`Blocks ${month}` : tr('Ready'), tone: d.in_period > 0 ? 'orange' : 'violet',
    from: d.makers.map(firstName).join(', '), to: firstName(session.fullName), left: formatAmount(d.total), right: ZERO,
    same: false, unit: plural(d.count, 'draft', 'drafts'),
    // R.6, P8.4: only a finance manager validates, and never their own drafts, which their list does not hold
    act: session.role === 'finance_manager' ? tr`Validate ${d.count}` : null, href: '/journal', go: tr('Open in Journal'), link: false,
    rows: d.rows.map((r) => {
      // F3.19: the opening entries, the only draft the system makes, need no receipt
      const receipt = r.document || r.invoice_id !== null || r.maker_name === 'System';
      return {
        key: r.draft_id, a: r.piece_ref ?? '', b: r.label, note: receipt ? '' : tr('No receipt'), tone: receipt ? 'muted' : 'orange',
        amount: formatAmount(r.amount),
      };
    }),
  };
  const k = b.bank;
  // F5.27, F9.19: the close's bank step decides what blocks (an uncashed cheque does not)
  const bankBlocks = b.close !== null && !b.close.bank;
  const bank: Task = {
    kind: 'bank', title: tr('Bank'), metric: formatAmount(k.gap), sub: plural(k.open, 'line open', 'lines open'),
    open: k.open > 0 || !isZero(k.gap),
    status: bankBlocks ? tr`Blocks ${month}` : tr('Ready'), tone: bankBlocks ? 'orange' : 'violet', from: tr('statement'),
    to: tr('books'), left: formatAmount(k.statement), right: formatAmount(k.ledger), same: isZero(k.gap),
    unit: plural(k.open, 'line', 'lines'), act: tr('Reconcile'), href: '/bank', go: tr('Open Bank'), link: true,
    rows: k.rows.map((r, i) => ({
      key: `${r.side}${i}`, a: r.label, b: formatDate(r.date), note: r.side === 'statement' ? tr('not booked') : tr('on its way'),
      tone: r.side === 'statement' ? 'orange' : 'muted', amount: formatAmount(r.amount, true),
    })),
  };
  const n = b.inbox;
  const inbox: Task = {
    kind: 'inbox', title: tr('Inbox'), metric: String(n.count), sub: tr`${n.count} new`, open: n.count > 0, status: tr('Ready'),
    tone: 'violet', from: tr('paper'), to: tr('drafts'), left: String(n.count), right: '0', same: false,
    unit: plural(n.count, 'document', 'documents'),
    act: tr('Open Inbox'), href: '/inbox', go: tr('Open Inbox'), link: true,
    rows: n.rows.map((r) => ({
      key: r.document_id, a: r.filename, b: firstName(r.received_by_name), note: '', tone: 'muted', amount: '',
    })),
  };
  const l = b.late;
  // F9.23, F4.71: out of sync while a late customer was not reminded today; an accountant or a finance manager reminds
  const unreminded = l.customers - l.reminded;
  const late: Task = {
    kind: 'late', title: tr('Late customers'), metric: formatAmount(l.total),
    sub: tr`${plural(l.customers, 'customer', 'customers')}, ${l.max_days ?? 0}d max`, open: l.count > 0 && unreminded > 0,
    status: tr('Late'), tone: 'orange', from: tr('owed'), to: tr('collected'), left: formatAmount(l.total), right: ZERO, same: false,
    unit: plural(l.customers, 'customer', 'customers'),
    act: session.role === 'accountant' || session.role === 'finance_manager' ? tr`Remind ${unreminded}` : null,
    href: '/invoices', go: tr('Open Invoices'), link: false,
    rows: l.rows.map((r) => ({
      key: r.invoice_id, a: r.party_name, b: r.number, note: plural(r.days_late, 'day', 'days'), tone: 'orange',
      amount: formatAmount(r.amount),
    })),
  };
  return [drafts, bank, inbox, late];
}

/** C10.2 GUARD: the month holding today has not ended, so the headline never says it can close. */
export function headline(open: Task[]): string {
  if (open.length === 0) return tr('Everything is in sync');
  return tr`${plural(open.length, 'thing', 'things')} out of sync`;
}

/** The cash line: today's cash, then each week's ending cash, as steps across the tile (scaled for drawing only). G1.2:
 * scaled in whole cents, rounded half up, never through floating point. */
export function cashPath(today: Amount, weeks: Amount[]): {
  d: string; end: [number, number]; start: [number, number]; ends: [number, number][];
} {
  const values = [today, ...weeks].map(centsForDrawing);
  const lo = values.reduce((a, v) => (v < a ? v : a));
  const hi = values.reduce((a, v) => (v > a ? v : a));
  const y = (v: bigint) => (hi === lo ? 27 : Number((2n * (42n * (hi - lo) - 30n * (v - lo)) + (hi - lo)) / (2n * (hi - lo))));
  const x = (i: number) => 2 + (216 * i) / (values.length - 1);
  let d = `M2 ${y(values[0] ?? lo)}`;
  values.slice(1).forEach((v, i) => { d += ` H${x(i + 1)} V${y(v)}`; });
  return {
    d, start: [2, y(values[0] ?? lo)], end: [218, y(values.at(-1) ?? lo)],
    ends: values.slice(1).map((v, i): [number, number] => [x(i + 1), y(v)]),
  };
}

function TaskCard({ t, selected, just, onPick }: { t: Task; selected: boolean; just: boolean; onPick: () => void }) {
  const Icon = ICONS[t.kind];
  // P9.6: the mockup's flip, once the database has accepted the action and the books say the card is in sync
  return (
    <button type="button" role="tab" aria-selected={selected ? 'true' : 'false'} onClick={onPick}
      className={`tcard${t.open ? '' : ' in-sync'}${just && !t.open ? ' flip' : ''}`}>
      <span className="tcard-head">
        <Icon size={18} />
        <span className="tcard-title">{t.title}</span>
        <span className={`tcard-node${just && !t.open ? ' snapq' : ''}`} role="img" aria-label={t.open ? tr('Out of sync') : tr('In sync')}>
          <SyncMark size={13} stroke="2.8" out={t.open} />
        </span>
      </span>
      <span className="tcard-metric">{t.open ? t.metric : tr('Done')}</span>
      <span className="tcard-sub mono">{t.open ? t.sub : tr('in sync')}</span>
    </button>
  );
}

type Act = { run: () => void; busy: boolean };

function TaskPanel({ t, act }: { t: Task; act: Act | null }) {
  const Icon = ICONS[t.kind];
  return (
    <section aria-label={t.title} className="task cardin">
      <div className="task-head">
        <div className="task-name">
          <span className={`task-icon tone-${t.tone}`}><Icon size={20} hidden /></span>
          <h2>{t.title}</h2>
        </div>
        <div className="task-sum mono">
          <span>{`${t.from} → ${t.to}`}</span>
          <span>{`${t.left} `}<b className={t.same ? 'same' : undefined}>{t.same ? '=' : '≠'}</b>{` ${t.right}`}</span>
          <span>{t.unit}</span>
        </div>
        <span className={`task-status tone-${t.tone}`}>{t.status}</span>
      </div>
      <div className="task-rows mono">
        {t.rows.map((r) => (
          <div key={r.key} className="task-row">
            <span className="task-row-what">{`${r.a} `}<span>{r.b}</span></span>
            <span className={`tone-${r.tone}`}>{r.note}</span>
            <span className="task-row-amount">{r.amount}</span>
          </div>
        ))}
      </div>
      <div className="task-actions">
        <Link className="out" to={t.href}>{t.go}</Link>
        {t.act === null ? null : t.link ? <Link className="act" to={t.href}>{t.act}</Link> : (
          <button type="button" className="act" disabled={act?.busy ?? false} onClick={act?.run}>{t.act}</button>
        )}
      </div>
    </section>
  );
}

const STEPS = [['drafts', msg('Drafts'), 'blocks'], ['bank', msg('Bank'), 'blocks'], ['tva', 'TVA', 'waits'],
  ['checklist', msg('Checklist'), 'waits']] as const;

export function SoFar({ b, cash, weeks }: { b: Board; cash: Amount | null; weeks: Week[] }) {
  const month = monthName(b.as_of);
  const close = b.close;
  const tva = b.tva;
  const last = weeks.at(-1);
  const end = last?.ending_cash ?? null;
  const ends = weeks.flatMap((w) => (w.ending_cash === null ? [] : [w.ending_cash]));
  const chart = cash === null || ends.length !== weeks.length ? null : cashPath(cash, ends);
  const below = weeks.flatMap((w, i) => (w.negative ? [String(i + 1)] : []));
  return (
    <section aria-label={tr`${month} so far`} className="sofar">
      <Link to="/close" className="tile">
        {/* F9.19: no period holds today → no close to count, and nothing blocks */}
        <div className="tile-head"><span>{tr`Closing ${month}`}</span><span>{close ? `${close.done}/4` : '—'}</span></div>
        <div className="track">
          {STEPS.map(([key, name, blocks]) => {
            const ok = close?.[key] ?? false;
            const tone = close ? blocks : 'waits';
            return (
              <span key={key} className="step">
                <span className={`step-node ${ok ? 'done' : tone}`} role="img" aria-label={`${tr(name)} ${ok ? tr('in sync') : tr('not done')}`}>
                  <SyncMark size={15} stroke="2.8" out={!ok} />
                </span>
                <span className="step-name">{tr(name)}</span>
              </span>
            );
          })}
          <span className="step"><span className="step-lock" aria-hidden="true"><LockSmall /></span><span className="step-name">{tr('Lock')}</span></span>
        </div>
      </Link>
      <div className="tile">
        <div className="tile-head">
          <span>{tr('TVA return')}</span>
          {/* F9.12, F6.49, G9.4: the deadline alert, orange and in words (P7.12: to approve) */}
          {tva?.alert ? <span className="tile-alert">{tva.days_left < 0 ? tr('Late') : tr('Due soon')}</span> : null}
          <span>{tva ? plural(tva.days_left, 'day', 'days') : ''}</span>
        </div>
        <div className="tile-figure">{tva?.due ? formatAmount(tva.due) : tva ? tr('To prepare') : '—'}</div>
        <div className="tile-foot mono">
          <span>{tva?.collected && tva.deductible ? `+${formatAmount(tva.collected)} −${formatAmount(tva.deductible)}` : tva ? monthYear(tva.period_from) : ''}</span>
          <span>{tva ? tr`due ${formatDate(tva.deadline)}` : ''}</span>
        </div>
      </div>
      <div className="tile">
        <div className="tile-head"><span>{tr('Cash#ahead')}</span><span>{tr`next ${plural(weeks.length, 'week', 'weeks')}`}</span></div>
        {chart === null || cash === null || last === undefined || end === null ? (
          <div className="tile-figure">—</div>
        ) : (
          <>
            <div className="tile-chart">
              <svg viewBox="0 0 220 54" width="100%" height="54" role="img"
                aria-label={tr`Cash goes from ${formatAmount(cash)} today to ${formatAmount(end)} by ${formatDate(last.last_day)}`}>
                <path d={chart.d} strokeWidth="2.5" strokeLinejoin="round"></path>
                <circle cx={chart.start[0]} cy={chart.start[1]} r="4"></circle>
                <circle cx={chart.end[0]} cy={chart.end[1]} r="4"></circle>
                {/* F9.4, G9.4: a week that ends below 0, orange, and said under the line */}
                {chart.ends.map(([cx, cy], i) => (weeks[i]?.negative
                  ? <circle key={weeks[i]?.last_day} className="negative" cx={cx} cy={cy} r="4"></circle> : null))}
              </svg>
            </div>
            <div className="tile-foot mono">
              <span>{formatAmount(cash)}</span>
              <span className={last.negative ? 'negative' : undefined}>{`→ ${formatAmount(end)}`}</span>
            </div>
            {below.length > 0 ? <div className="tile-note negative">{tr`Below 0 in ${below.length === 1 ? tr('week') : tr('weeks')} ${below.join(', ')}`}</div> : null}
            <div className="tile-note">{tr('Projection from due dates — not official')}</div>
          </>
        )}
      </div>
    </section>
  );
}

/** F9.14, P9.6: the mockup's all-done panel and its moment. `Play again` plays the moment again and nothing else: the books
 * are not put back (the mockup's replay resets its own sample). `still`: reached through a refusal or a lost answer, the
 * panel shows at its last frame; `Play again` still plays it. */
function AllDone({ still }: { still: boolean }) {
  const [play, setPlay] = useState(0);
  return (
    <section key={play} aria-label={tr('Nothing out of sync')} className={still && play === 0 ? 'land still' : 'land'}>
      <span className="land-mark">
        <span className="burst" aria-hidden="true">{[1, 2, 3, 4, 5, 6, 7, 8].map((n) => <i key={n}></i>)}</span>
        <span className="pop" role="img" aria-label={tr('In sync')}><SyncMark size={30} stroke="2.4" out={false} /></span>
      </span>
      <span className="land-title">{tr('Nothing out of sync')}</span>
      <button type="button" className="land-again" onClick={() => setPlay((n) => n + 1)}>{tr('Play again')}</button>
      <Link className="act land-go" to="/close">{tr('Go to Close')}</Link>
    </section>
  );
}

const VERBS = { validated: msg('Validated'), drafted: msg('Drafted#event'), rejected: msg('Rejected') } as const;

function Latest({ events, me }: { events: Activity[]; me: string }) {
  return (
    <section aria-label={tr('Latest activity')} className="latest">
      <span className="latest-label"><ClockIcon />{tr('Latest')}</span>
      {events.map((e) => (
        // F9.21: an event is one entry validated, or one draft made or rejected (only its latest rejection is kept)
        <span key={`${e.kind}:${String(e.entry_id ?? e.draft_id)}`} className="latest-item">
          <span className={`latest-who${e.user_id === me ? ' me' : ''}`}>{initials(e.user_name)}</span>
          <span>{`${tr(VERBS[e.kind])} ${e.piece_ref ? `${e.piece_ref}, ${e.label}` : e.label}`}</span>
          <span data-mask className="latest-when">{formatStamp(e.at)}</span>
        </span>
      ))}
    </section>
  );
}

export function HomeScreen({ session }: { session: Session }) {
  const board = useRpc<Board>('home', 'board');
  const kpis = useRpc<Kpis>('home', 'kpis');
  const weeks = useRpc<Week[]>('home', 'cash_projection');
  const [picked, setPicked] = useState<Kind | null>(null);
  const outcome = useOutcome(ACTIONS);
  // P8.7: the books being read again (a change in another tab): nothing acts until the new answers show
  const reading = useReading();
  // F9.1: the books' day once the board shows, the session's while it loads
  const day = board?.as_of ?? session.today;
  const month = monthName(day);
  // C8.2, P8.4: each draft the board shows, with the version it shows, one approval each, in the board's order; the first
  // refusal stops the rest and shows as the database says it (F1.13). The moment plays only when all are accepted and the
  // new board shows the drafts in sync (P9.6).
  function validate(rows: DraftRow[]) {
    void act('drafts', rows.map((r) => () => rpcId('core', 'draft_approve', { id: r.draft_id, version: r.version })),
      () => peek<Board>('home', 'board')?.drafts.count === 0);
  }
  // F9.23, F4.71: each late customer not reminded today, once, in the board's order; the first refusal stops the rest. The
  // moment plays only when all are accepted and the new board shows every late customer reminded (P9.6).
  function remind(rows: LateRow[]) {
    const customers = [...new Set(rows.filter((r) => !r.reminded).map((r) => r.party_id))];
    void act('late', customers.map((id) => () => rpcId('inv', 'remind', { party_id: id })),
      () => { const l = peek<Board>('home', 'board')?.late; return l !== undefined && l.reminded === l.customers; });
  }
  const run: Partial<Record<Kind, () => void>> = {
    drafts: () => validate(board?.drafts.rows ?? []), late: () => remind(board?.late.rows ?? []),
  };
  if (!board || !kpis || !weeks) return <Header title={month} headline="" period={monthYear(day)} />;
  const all = tasks(board, session);
  const open = all.filter((t) => t.open);
  const selected = open.find((t) => t.kind === picked) ?? open[0];
  const go = selected ? run[selected.kind] : undefined;
  return (
    <>
      <Header title={month} headline={headline(open)} period={monthYear(day)} />
      <div role="tablist" aria-label={tr('What is out of sync')} className="tasks">
        {all.map((t) => (
          <TaskCard key={t.kind} t={t} selected={t === selected} just={outcome.moment && t.kind === outcome.action} onPick={() => setPicked(t.kind)} />
        ))}
      </div>
      {/* F1.13: a refused validation stays in view, whatever panel the books open next */}
      {outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null}
      {/* one panel, kept across tabs: the mockup morphs it, so cardin plays once, on the first view (P9.6) */}
      {selected ? (
        <TaskPanel t={selected} act={go ? { run: go, busy: outcome.busy || reading } : null} />
      ) : <AllDone still={outcome.refused !== null} />}
      <SoFar b={board} cash={kpis.cash} weeks={weeks} />
      <Latest events={board.latest} me={session.userId} />
    </>
  );
}
