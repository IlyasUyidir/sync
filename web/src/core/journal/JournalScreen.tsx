import { useState } from 'react';
import { Link } from 'react-router';
import { act, said, useOutcome, type Said } from '../api/action';
import { ApiError, currentEpoch, rpc, rpcId, uuidOf } from '../api/client';
import { peek, useReading, useRpc } from '../api/useRpc';
import { Refusal } from '../Pages';
import { formatAmount, formatDate, formatStamp, monthName, monthYear, plural, type IsoDate } from '../format';
import { useHand } from '../hand';
import { Header, Pair } from '../header/Header';
import { ClipIcon, EqualsIcon, PlusIcon, ReverseIcon, StampIcon } from '../icons';
import { firstName, initials, type Session } from '../session/session';
import { AccountT, type AccountMonth, type Movement } from './AccountT';
import { putWork, useWork } from './desk';
import { DraftEditor } from './DraftEditor';
import { hasOwn, isBlank, isDirty, newWork, openedWork, templateStep, type Form, type Opened, type TypedTemplate, type Work } from './draft';
import { JournalList, noFilters, type Filters, type ListAt, type ListLine } from './JournalList';
import { MonthBeside, MonthsBeside } from './OtherMonths';
import { PaperCard, StoryCard } from './Story';
import { barHeight, dayOf, isOpening, Item, LineRows, pendingStrikes, piece, weekday, WEEKDAYS, type Back, type Line, type Month, type Row, type ToInvoice } from './rows';
import { TemplateStep } from './TemplateStep';
import './journal.css';
import { msg, sayDb, tr } from '../lang';

const ALL = '';
// the actions the Journal runs: their outcome shows here (F1.13)
const ACTIONS = ['validate', 'validate-all', 'send-back', 'reverse', 'draft-save', 'draft-submit', 'draft-withdraw', 'draft-discard', 'draft-template'] as const;
// F3.10: why Validate all skipped a draft, from what the books say of it or from the database's refusal
type Skipped = { what: string; why: string };
const SKIP: Record<string, string> = { 'SYNC-PERM-02': msg('your own'), 'SYNC-ECR-09': msg('changed'), 'SYNC-ECR-10': msg('changed') };
// F3.9, F3.12: the panel asks for a reason before Send back, or shows the mirror before Reverse
type Asking = { what: 'send-back' | 'reverse'; key: string };

/** F3.9: the reason as `core.draft_reject` counts it: characters, without the spaces around it (btrim). */
export function reasonLength(reason: string): number {
  return [...reason.replace(/^ +| +$/g, '')].length;
}

/** C8.22: refs repeat each fiscal year, so a reversal is tied to its entry by id. */
const sameId = (a: number | string | null, b: number | string | null) => a !== null && b !== null && String(a) === String(b);

/** F3.12: the entry's reversal waits as a draft of the month. */
const waitsReversal = (rows: Row[], r: Row) => r.kind === 'entry'
  && (r.reversal_waiting === true || rows.some((x) => x.kind === 'draft' && sameId(x.reverses_id, r.entry_id)));

/** The rows the books show: the month's, and the live drafts of other months (F3.23). */
const shownRows = (m: Month | undefined): Row[] => (m ? [...m.rows, ...m.others] : []);

/** F3.18: who made it, and who validates it (a draft: the finance managers who may, R.6). A new draft has only its maker. */
function who(r: Row | null, by?: Session): string {
  if (r === null) return by ? firstName(by.fullName) : '';
  const to = r.kind === 'entry' ? (r.checker ? [r.checker] : []) : (r.checkers ?? []);
  const maker = r.maker ? firstName(r.maker) : '';
  return to.length ? `${maker} → ${to.map(firstName).join(', ')}` : maker;
}

/** F3.25: the row another screen opens the Journal on: a draft (`d` and its id) or an entry (`e` and its id), and its date. */
export type At = { row: string; date: IsoDate };

export function JournalScreen({ session, at = null, on = null }: { session: Session; at?: At | null; on?: IsoDate | null }) {
  // an entry of another month shows in the List's panel, which reads any entry (F3.22)
  const elsewhere = at !== null && at.row.startsWith('e') && at.date.slice(0, 7) !== session.today.slice(0, 7);
  // F3.27: the month picked; none, the books' day's
  const [picks, setPicks] = useState<IsoDate | null>(on);
  const monthArgs = picks ? { on_date: picks } : undefined;
  const books = useRpc<Month>('core', 'journal_month', monthArgs);
  const [last, setLast] = useState(books);
  if (books && books !== last) setLast(books);
  const m = books ?? last;
  const inBooks = (f: (r: Row) => boolean) => shownRows(peek<Month>('core', 'journal_month', monthArgs)).some(f);
  const [journal, setJournal] = useState(ALL);
  const [picked, setPicked] = useState<string | null>(at?.row ?? null);
  const [day, setDay] = useState<number | null>(null);
  // P9.6: the entries the last validation made, which the stamp moment plays on
  const [just, setJust] = useState<string[]>([]);
  const [skipped, setSkipped] = useState<Skipped[]>([]);
  const [asking, setAsking] = useState<Asking | null>(null);
  // F3.22: the month, or the list of lines with its filters and the entry a line picked
  const [view, setView] = useState<'month' | 'list'>(elsewhere ? 'list' : 'month');
  const [filters, setFilters] = useState<Filters | null>(null);
  const [listAt, setListAt] = useState<ListAt | null>(null);
  const [linePick, setLinePick] = useState<Pick<ListLine, 'entry_id' | 'entry_key'> | null>(elsewhere ? { entry_id: at.row.slice(1), entry_key: at.row } : null);
  const lineEntry = useRpc<Row>('core', 'journal_entry', view === 'list' && linePick ? { entry_id: linePick.entry_id } : null);
  const [reason, setReason] = useState('');
  // F3.6: the account whose T the panel shows, over the month of the row it was opened from; `back`: the line of the
  // row that takes the focus once the T is left (P9.9): the one it was opened from, or the first on its account
  const [tAccount, setTAccount] = useState<{ no: string; line: number; key: string; date: IsoDate } | null>(null);
  const [back, setBack] = useState<Back>(null);
  // F3.28: what the panel shows of its row in place of it: its seal and history, or its document
  const [shows, setShows] = useState<{ what: 'story' | 'paper'; key: string } | null>(null);
  const t = useRpc<AccountMonth>('core', 'account_month', tAccount ? { account_no: tAccount.no, on_date: tAccount.date } : null);
  // P8.7: while the books are read again, what shows may be old: nothing is picked on it
  const reading = useReading() || books === undefined;
  // F3.7: the draft on the desk, what it chooses from, the view it is left for once its maker says so, and why one did not open
  const work = useWork();
  const writes = session.role === 'accountant';
  const form = useRpc<Form>('core', 'draft_form', writes ? undefined : null);
  const [leaving, setLeaving] = useState<{ next: () => void } | null>(null);
  const [fetching, setFetching] = useState<{ busy: boolean; refused: Said | null }>({ busy: false, refused: null });
  // P9.9: the control that takes the focus once the editor closes
  const [refocus, setRefocus] = useState<'edit' | 'new' | null>(null);
  // F1.5: the session this screen shows; an answer that comes in a later one touches nothing on its desk
  const session0 = currentEpoch();
  const here = () => session0 === currentEpoch();
  const unsaved = work !== null && isDirty(work);
  const outcome = useOutcome(ACTIONS);
  // F10.12, F10.13: a template from the command bar, in the fields of its step; a draft being written is left only once its maker says so
  useHand('template', (h) => {
    const t0 = form?.templates.find((x) => x.code === h.code);
    if (!form || !t0) return;
    const go = () => {
      const w = newWork(form);
      const step = templateStep(t0, form, { ...w.sheet, date: h.date, party: h.party ?? { id: null, text: '' } });
      setLeaving(null);
      setView('month');
      putWork(() => ({ ...w, template: { ...step, items: step.items.map((i) => ({ ...i, amount: h.amount, ...(t0.tva ? { tax: { id: h.tax ?? null, text: h.tax ?? '' } } : {}) })) } }));
    };
    if (unsaved) setLeaving({ next: go }); else go();
  }, writes && form !== undefined && m !== undefined);
  const month = monthName(m?.from ?? session.today);
  if (!m) return <Header title={tr('Journal')} headline="" period={monthYear(session.today)} />;

  const rows = m.rows;
  const all = shownRows(m);
  const shownFilters = filters ?? noFilters(m.from, m.to);
  const shown = (r: Row) => journal === ALL || r.journal === journal;
  // F3.17: the panel opens on the month's latest draft, else its latest entry. A picked row the new books no longer hold
  // gives way to the first row of its day in the tab, else to the opening row, whose day then shows.
  const explicit = all.find((r) => r.key === picked);
  const onDay = picked !== null && !explicit && day !== null ? rows.find((r) => dayOf(r.date) === day && shown(r)) : undefined;
  const opening = rows.findLast((r) => r.kind === 'draft') ?? rows.at(-1);
  const selected = explicit ?? onDay ?? opening;
  const lost = picked !== null && !explicit && !onDay;
  // F3.23: a draft of another month shows its months in place of the week; no day of the strip is then the picked one
  const beside = selected && selected.date < m.from ? 'before' : selected && selected.date > m.to ? 'after' : null;
  const others = { before: m.others.filter((r) => r.date < m.from), after: m.others.filter((r) => r.date > m.to) };
  const today = m.as_of >= m.from && m.as_of <= m.to ? dayOf(m.as_of) : 0;
  const selDay = beside ? 0 : (lost ? null : day) ?? (selected ? dayOf(selected.date) : today || 1);
  const days = dayOf(m.to);
  const leaveT = (to: Back) => { setTAccount(null); setShows(null); setBack(to); };
  const pick = (d: number) => {
    if (reading) return;
    const first = rows.find((r) => dayOf(r.date) === d && shown(r));
    setDay(d);
    leaveT(null);
    if (first) setPicked(first.key);
    else if (beside) setPicked(null);
  };
  const tab = (code: string) => { if (!reading) setJournal(code); };
  const choose = (r: Row) => { if (!reading) { setPicked(r.key); setDay(r.date < m.from || r.date > m.to ? null : dayOf(r.date)); leaveT(null); } };
  const monday = selDay - weekday(m.from, selDay);
  const lastOfPrevious = dayOf(new Date(Date.UTC(Number(m.from.slice(0, 4)), Number(m.from.slice(5, 7)) - 1, 0)).toISOString().slice(0, 10) as IsoDate);
  const week = Array.from({ length: 7 }, (_, i) => monday + i);
  const [wStart, wEnd] = [Math.max(monday, 1), Math.min(monday + 6, days)];
  const inWeek = rows.filter((r) => dayOf(r.date) >= wStart && dayOf(r.date) <= wEnd);
  const canValidate = session.role === 'finance_manager';
  const canReverse = writes;
  const busy = outcome.busy || reading || fetching.busy;
  // P9.6: the stamp is the moment of a validation, never of another action
  const stamping = outcome.moment && (outcome.action === 'validate' || outcome.action === 'validate-all');
  // F3.9, F3.12: what the panel may still ask for, on the books as they show now
  const reversible = (r: Row) => canReverse && r.kind === 'entry' && r.entry_id !== null && r.reversed_by === null && r.reverses === null
    && !waitsReversal(all, r);
  const askable = (what: Asking['what'], r: Row) => (what === 'reverse' ? reversible(r) : canValidate && r.kind === 'draft');
  const ask = (what: Asking['what'], r: Row) => { if (!busy && askable(what, r)) { leaveT(null); setAsking({ what, key: r.key }); setReason(''); } };
  const close = () => { setAsking(null); setReason(''); };
  // the new books no longer allow what the panel asks for (reversed meanwhile, its reversal waiting, posted): it closes
  const askedRow = asking ? all.find((r) => r.key === asking.key) ?? (lineEntry?.key === asking.key ? lineEntry : undefined) : undefined;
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
  const panelShows = shows && panelRow?.key === shows.key && (shows.what === 'story' ? panelRow.kind === 'entry' : panelRow.document_id) ? shows.what : null;
  const show = (what: 'story' | 'paper') => { if (panelRow && !reading) { close(); leaveT(null); setShows({ what, key: panelRow.key }); } };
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
    }], () => made.every((k) => peek<Month>('core', 'journal_month', monthArgs)?.rows.some((x) => x.key === k) ?? false), { refusalRereads: true })
      .then(() => { if (made.length) { setJust(made); setPicked(made[0] ?? null); } });
  };
  // F3.9: Send back, with its reason, at the version the panel shows; the draft stays, sent back (C7.1)
  const sendBack = (r: Row) => {
    if (r.draft_id === null || r.version === null || busy || reasonLength(reason) < 10) return;
    let sent = false;
    void act('send-back', [async () => { await rpc('core', 'draft_reject', { id: r.draft_id, version: r.version, reason }); sent = true; }],
      () => inBooks((x) => x.key === r.key && x.status === 'rejected'),
      { refusalRereads: true })
      .then(() => { if (sent) close(); });
  };
  // F3.12, C9.1: the reversal draft, then its submit (C7.19), so that a finance manager can validate it; the panel follows it.
  // A refused submit leaves it a draft, and the refusal shows.
  const reverse = (r: Row) => {
    if (r.entry_id === null || busy || !reversible(r)) return;
    let made = '';
    void act('reverse', [
      async () => { made = uuidOf(await rpc<unknown>('core', 'entry_reverse', { entry_id: r.entry_id }), 'entry_reverse'); },
      async () => { await rpc('core', 'draft_submit', { id: made }); },
    ], () => inBooks((x) => x.key === `d${made}` && x.status === 'submitted'))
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
        skip.push({ what: what(r), why: tr('not submitted') });
        return [];
      }
      return [async () => {
        try {
          made.push(`e${await rpcId('core', 'draft_approve', { id: r.draft_id, version: r.version })}`);
          willStrike(r);
        } catch (e) {
          if (!(e instanceof ApiError) || e.code === '') throw e;
          skip.push({ what: what(r), why: tr(SKIP[e.code] ?? msg('blocked')) });
        }
      }];
    });
    void act('validate-all', calls, () => made.length > 0).then(() => { setJust(made); setSkipped(skip); });
  };
  // F3.7: the editor. What was typed and not saved is left only once its maker says so.
  const shut = (to: 'edit' | 'new' | null) => { putWork(() => null); setLeaving(null); setRefocus(to); };
  const leave = (next: () => void) => {
    if (outcome.busy) return;
    if (unsaved) setLeaving({ next });
    else next();
  };
  // F3.27: another month, from its opening row; the list's period follows it
  const toMonth = (to: IsoDate) => {
    if (reading) return;
    leave(() => { if (work) shut(null); setPicks(to); setPicked(null); setDay(null); setFilters(null); setListAt(null); setLinePick(null); setSkipped([]); close(); leaveT(null); });
  };
  const backFrom = (w: Work) => { leave(() => { shut(w.id === null ? 'new' : 'edit'); }); };
  // what is typed while a call takes the draft off the desk, or reads it again, would go with it, unsaid: nothing is typed until
  // it answers
  const taking = fetching.busy || outcome.busy && ['draft-submit', 'draft-template', 'draft-discard'].includes(outcome.action);
  const change = (f: (w: Work) => Work) => { if (!taking) { setLeaving(null); putWork((w) => (w ? f(w) : w)); } };
  const startNew = () => { if (form && !busy) { close(); leaveT(null); setRefocus(null); setFetching({ busy: false, refused: null }); setView('month'); putWork(() => newWork(form)); } };
  // C7.28: opened as the books hold it now, whatever the month showed; `lost`: what to do when it does not come
  const open = (id: string, lost: () => void = () => undefined) => {
    if (outcome.busy) return;
    setFetching({ busy: true, refused: null });
    rpc<Opened>('core', 'draft_open', { id }).then((o) => {
      if (!here()) return;
      close();
      leaveT(null);
      setRefocus(null);
      setLeaving(null);
      setPicked(`d${id}`);
      setDay(null);
      // submitted, or gone, in another tab: the panel shows it as it is; a draft begun while this one was read stays, even
      // on a Journal left and opened again
      putWork((now) => (now !== work ? now : o.mine && ['draft', 'rejected'].includes(o.status) ? openedWork(o) : null));
      setFetching({ busy: false, refused: null });
    }, (e: unknown) => { if (here()) { lost(); setFetching({ busy: false, refused: said(e, tr('No answer from the server')) }); } });
  };
  // C7.26: the draft the books hold after a save, at its version; what was typed meanwhile stays typed
  const saveCall = (w: Work, draft: string, then: (id: string, version: number) => void) => async () => {
    const a = await rpc<{ id?: unknown; version?: unknown } | null>('core', 'draft_save', { draft: JSON.parse(draft) as unknown, id: w.id, version: w.version });
    const id = uuidOf(a?.id, 'draft_save');
    if (typeof a?.version !== 'number') throw new Error('No version in the answer of draft_save');
    const { version } = a;
    then(id, version);
    putWork((x) => (x?.key === w.key ? { ...x, id, version, base: draft } : x));
    setPicked(`d${id}`);
    setDay(null);
  };
  const save = (w: Work, draft: string) => {
    if (busy) return;
    let made = '';
    void act('draft-save', [saveCall(w, draft, (id) => { made = id; })], () => inBooks((x) => x.key === `d${made}`));
  };
  // C7.19: what is typed is saved first; what goes is the version the desk shows, never one another session saved since; a
  // refused submit leaves it saved, on the desk
  const submit = (w: Work, draft: string) => {
    if (busy) return;
    let id = w.id ?? '';
    let { version } = w;
    let sent = false;
    void act('draft-submit', [
      ...(w.id === null || draft !== w.base ? [saveCall(w, draft, (x, v) => { id = x; version = v; })] : []),
      async () => { await rpc('core', 'draft_finish', { id, version, action: 'submit' }); sent = true; },
    ], () => inBooks((x) => x.key === `d${id}` && x.status === 'submitted')).then(() => { if (sent && here()) { shut(null); setPicked(`d${id}`); setDay(null); } });
  };
  const discard = (w: Work, why: string) => {
    if (busy || w.id === null) return;
    let gone = false;
    void act('draft-discard', [async () => { await rpc('core', 'draft_finish', { id: w.id, version: w.version, action: 'discard', reason: why }); gone = true; }], () => !inBooks((x) => x.key === `d${w.id ?? ''}`))
      .then(() => { if (gone && here()) shut('new'); });
  };
  const withdraw = (r: Row) => {
    if (busy || r.draft_id === null) return;
    void act('draft-withdraw', [() => rpc('core', 'draft_withdraw', { id: r.draft_id })], () => inBooks((x) => x.key === r.key && x.status === 'draft'));
  };
  // F3.24: the draft a template makes, then opened in the editor; made and not opened, it leaves the desk all the same, so it
  // is not made twice. The lines typed by hand before are not part of it: their maker says so first.
  const make = (w: Work, code: string, params: string) => {
    if (busy) return;
    if (w.sheet.lines.some((l) => !isBlank(l))) setLeaving({ next: () => { setLeaving(null); makeIt(code, params); } });
    else makeIt(code, params);
  };
  const makeIt = (code: string, params: string) => {
    let made = '';
    void act('draft-template', [async () => { made = uuidOf(await rpc<unknown>('core', 'draft_from_template', { code, params: JSON.parse(params) as unknown }), 'draft_from_template'); }],
      () => inBooks((x) => x.key === `d${made}`)).then(() => { if (made && here()) open(made, () => { putWork((now) => (now === work ? null : now)); setPicked(`d${made}`); setDay(null); }); });
  };
  const toTemplates = () => {
    const first = form?.templates[0];
    if (form && first && !busy) change((w) => ({ ...w, template: templateStep(first, form, w.sheet) }));
  };
  // F3.24: back to the blank draft, with the header the step shares; what it has no field for is left once its maker says so
  const toBlank = (step: TypedTemplate) => {
    const go = () => { change((x) => ({ ...x, template: null, sheet: { ...x.sheet, date: step.date, label: step.label, piece: step.piece } })); };
    if (hasOwn(step)) setLeaving({ next: go });
    else go();
  };
  const editorOf = (w: Work, f: Form) => {
    const shared = { work: w, form: f, session, busy, leaving: leaving !== null, onWork: change, onBack: () => { backFrom(w); }, onStay: () => { setLeaving(null); }, onLeave: () => leaving?.next() };
    return w.template
      ? <TemplateStep {...shared} step={w.template} onDrop={(go) => { setLeaving({ next: go }); }} onBlank={() => { if (w.template) toBlank(w.template); }} onMake={(code, params) => { make(w, code, params); }} />
      : <DraftEditor key={w.key} {...shared} from={month} to={who(all.find((r) => r.draft_id !== null && r.draft_id === w.id) ?? null, session)} onTemplates={toTemplates}
        onReload={() => { if (w.id !== null) open(w.id); }} onSave={(d) => { save(w, d); }} onSubmit={(d) => { submit(w, d); }} onDiscard={(why) => { discard(w, why); }} />;
  };

  return (
    <>
      <Header title={tr('Journal')} headline={m.drafts ? `${plural(m.count, 'row', 'rows')}, ${plural(m.drafts, 'draft', 'drafts')}` : plural(m.count, 'entry', 'entries')} period={monthYear(m.from)} month={{ value: m.from, onPick: toMonth }} figures={
        <Pair left={{ value: formatAmount(m.debit), label: tr('Debit') }} right={{ value: formatAmount(m.credit), label: tr('Credit') }}
          mark={m.balanced ? <span className="pair-mark" role="img" aria-label={tr('Debit equals credit')}><EqualsIcon size={20} stroke="2.4" /></span> : null} />
      } />
      <div className="j-bar">
        <div role="tablist" aria-label={tr('Journals')} className="j-tabs">
          {[{ code: ALL, label: tr('All'), count: m.count }, ...m.journals].map((j) => (
            <button key={j.code} type="button" className="j-tab" role="tab" aria-selected={journal === j.code} onClick={() => tab(j.code)}>
              {sayDb(j.label)}<span className="j-tab-n">{j.count}</span>
            </button>
          ))}
        </div>
        {/* F3.22: the month or the list (journal-view, P7.5) */}
        <div role="group" aria-label={tr('View')} className="j-tabs">
          {(['month', 'list'] as const).map((v) => (
            <button key={v} type="button" className="j-tab" aria-pressed={view === v} onClick={() => { if (!reading) leave(() => { if (work) shut(null); setView(v); close(); leaveT(null); }); }}>
              {v === 'month' ? tr('Month') : tr('List')}
            </button>
          ))}
        </div>
        <span className="j-space"></span>
        {m.drafts > 0 ? (
          <>
            <span className="j-waits">{tr`${plural(m.drafts, 'draft waits', 'drafts wait')} for a stamp`}</span>
            {canValidate ? <button type="button" className="j-all" onClick={validateAll}><StampIcon />{tr`Validate all ${m.drafts}`}</button> : null}
          </>
        ) : null}
        {/* F3.7: a new draft (P7.12: approved on the prototype) */}
        {writes && work === null ? <button type="button" className="j-all" autoFocus={refocus === 'new'} disabled={busy || form === undefined} onClick={startNew}><PlusIcon />{tr('New draft')}</button> : null}
      </div>
      {/* F1.13: a refusal as the database says it; F3.10: what Validate all skipped, and why (P7.12: to approve) */}
      {outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null}
      {fetching.refused ? <Refusal sentence={fetching.refused.sentence} code={fetching.refused.code} /> : null}
      {skipped.length && !outcome.busy ? (
        <p className="j-skipped" role="status">{tr`Skipped ${skipped.length}: ${skipped.map((s) => `${s.what}, ${s.why}`).join('; ')}`}</p>
      ) : null}
      <div className="jwrap">
        {work && form ? editorOf(work, form) : <>
        {view === 'list' ? (
          <div className="jlist">
            <JournalList journal={journal} filters={shownFilters} onFilters={setFilters} onClear={() => { setFilters(null); }}
              at={listAt} onAt={setListAt} reading={reading} picked={linePick?.entry_key ?? null} onPick={(l) => { if (!reading) { setLinePick(l); close(); leaveT(null); } }} />
          </div>
        ) : (
        <section className="cal" aria-label={monthYear(m.from)}>
          <div className="cal-head">
            <span className="cal-month">{month}</span>
            <span className="cal-line">{tr`${plural(m.count, 'row', 'rows')}, ${plural(m.drafts, 'draft', 'drafts')} waiting`}</span>
          </div>
          <div className="cal-scroll">
            <div className={m.others.length ? 'strip-wrap' : 'strip-alone'}>
              {others.before.length ? <><MonthBeside side="before" rows={others.before} drawn={others.before.filter(shown)} picked={beside === 'before'} onPick={() => { const r = others.before.findLast(shown) ?? others.before.at(-1); if (r) choose(r); }} /><i className="near-cut" aria-hidden="true"></i></> : null}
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
                    <span className={wd >= 5 ? 'strip-wd weekend' : 'strip-wd'}>{tr(WEEKDAYS[wd] ?? '').slice(0, 1)}</span>
                    <span className="strip-d">{d}</span>
                  </button>
                );
              })}
            </div>
              {others.after.length ? <><i className="near-cut" aria-hidden="true"></i><MonthBeside side="after" rows={others.after} drawn={others.after.filter(shown)} picked={beside === 'after'} onPick={() => { const r = others.after.find(shown) ?? others.after[0]; if (r) choose(r); }} /></> : null}
            </div>
          </div>
          <div className="cal-rule"></div>
          {beside ? <MonthsBeside rows={others[beside].filter((r) => shown(r) || r === selected)} year={m.from.slice(0, 4)} selected={selected} onPick={choose} /> : <>
          <div className="week-head">
            <span className="week-title">{tr`Week of ${wStart} ${month}`}</span>
            <span className="week-sub">{`${plural(inWeek.length, 'row', 'rows')}, ${plural(inWeek.filter((r) => r.kind === 'draft').length, 'draft', 'drafts')}`}</span>
          </div>
          {week.map((d) => {
            const outside = d < 1 || d > days;
            const label = d < 1 ? lastOfPrevious + d : d > days ? d - days : d;
            const items = outside ? [] : rows.filter((r) => dayOf(r.date) === d && shown(r));
            return (
              <div key={d} className="wday">
                <div className={`wday-date${outside ? ' outside' : d === today ? ' today' : ''}`}>
                  <span className="wday-d">{label}</span>
                  <span className="wday-wd">{tr(WEEKDAYS[(((weekday(m.from, 1) + d - 1) % 7) + 7) % 7] ?? '')}</span>
                </div>
                <div className="wday-items">
                  {items.map((r) => (
                    <Item key={r.key} r={r} picked={r === selected} stamp={stamping && just.includes(r.key) ? just.indexOf(r.key) : null} onPick={() => { choose(r); }} />
                  ))}
                  {items.length === 0 ? <span className="wday-empty">{tr('Nothing booked')}</span> : null}
                </div>
              </div>
            );
          })}
          </>}
        </section>
        )}
        <aside aria-label={tr('Selected entry')} className="sel">
          {t && panelRow && tAccount && tHolds ? (
            <AccountT a={t} from={piece(panelRow) || panelRow.label} onBack={() => { if (!reading) leaveT({ no: tAccount.no, line: tAccount.line }); }} onPick={pickMovement} onList={() => { listOf(t); }} />
          ) : panelRow && panelShows === 'story' ? <StoryCard r={panelRow} session={session} onBack={() => { leaveT(null); }} />
          : panelRow && panelShows === 'paper' ? <PaperCard r={panelRow} onBack={() => { leaveT(null); }} />
          : view === 'list' ? (panelRow && lineEntry ? (
            <Panel r={lineEntry} back={back} onAccount={openT} onShow={show} today={m.as_of} canValidate={false} canReverse={canReverse} stamped={false}
              waiting={waitsReversal(all, lineEntry)} asking={asking?.key === lineEntry.key && askable(asking.what, lineEntry) ? asking.what : null}
              reason={reason} busy={busy} onReason={setReason} onAsk={(what) => ask(what, lineEntry)} onCancel={close}
              onValidate={() => undefined} onSendBack={() => undefined} onReverse={() => reverse(lineEntry)} mine={false} focusEdit={false} onEdit={() => undefined} onWithdraw={() => undefined} />
          ) : null) : selected ? (
            <Panel r={selected} back={back} onAccount={openT} onShow={show} today={m.as_of} canValidate={canValidate} canReverse={canReverse}
              stamped={stamping && just.includes(selected.key)} waiting={waitsReversal(all, selected)}
              asking={asking?.key === selected.key && askable(asking.what, selected) ? asking.what : null} reason={reason} busy={busy} onReason={setReason}
              onAsk={(what) => ask(what, selected)} onCancel={close} onValidate={() => validate(selected)}
              onSendBack={() => sendBack(selected)} onReverse={() => reverse(selected)}
              mine={writes && selected.kind === 'draft' && selected.maker_id === session.userId} focusEdit={refocus === 'edit'}
              onEdit={() => { if (selected.draft_id !== null && !busy) open(selected.draft_id); }} onWithdraw={() => { withdraw(selected); }} />
          ) : null}
        </aside>
        </>}
      </div>
    </>
  );
}

/** C9.2: the reversal's lines: the same, debit and credit swapped. */
const mirror = (lines: Line[]): Line[] => lines.map((l) => ({ ...l, debit: l.credit, credit: l.debit }));

/** F3.5, F3.18: the selected entry or draft; Validate and Send back (F3.9), Reverse (F3.12). */
function Panel({ r, today, canValidate, canReverse, stamped, waiting, asking, reason, busy, back, onAccount, onShow, onReason, onAsk, onCancel,
  onValidate, onSendBack, onReverse, mine, focusEdit, onEdit, onWithdraw }: {
  r: Row; today: IsoDate; canValidate: boolean; canReverse: boolean; stamped: boolean; waiting: boolean;
  asking: Asking['what'] | null; reason: string; busy: boolean; back: Back; onAccount: (no: string, line: number) => void; onShow: (what: 'story' | 'paper') => void; onReason: (v: string) => void; onAsk: (what: Asking['what']) => void;
  onCancel: () => void; onValidate: () => void; onSendBack: () => void; onReverse: () => void;
  mine: boolean; focusEdit: boolean; onEdit: () => void; onWithdraw: () => void;
}) {
  const draft = r.kind === 'draft';
  const struck = r.reversed_by !== null;
  const sentBack = draft && r.status === 'rejected';
  const short = 10 - reasonLength(reason);
  // room for the largest amount, the total: 100 000,00 and up, then the millions
  const digits = Math.max(formatAmount(r.debit).length, formatAmount(r.credit).length);
  const size = digits > 10 ? ' wider' : digits > 9 ? ' wide' : '';
  const reversible = !draft && !struck && r.reverses === null && canReverse;
  return (
    <article className={`sel-card${draft ? ' draft' : ''}${stamped ? ' thunk' : ''}`}>
      <div className="sel-head">
        <h2 className={struck ? 'sel-party struck' : 'sel-party'}>{isOpening(r) ? r.label : r.party ?? ''}</h2>
        {draft
          ? <span className="maker" title={tr`Draft by ${r.maker ? firstName(r.maker) : ''}`}>{r.maker ? initials(r.maker) : ''}</span>
          : <span className={stamped ? 'stamp stampin' : 'stamp'} title={tr`Validated by ${r.checker ? firstName(r.checker) : ''}`}>{r.checker ? initials(r.checker) : ''}</span>}
      </div>
      <div className="sel-meta mono">
        <span>{piece(r)}</span>
        <span>{formatDate(r.date)}</span>
        {sentBack
          ? <span>{`${who(r)} `}<span className="sent">{tr('sent back')}</span></span>
          // C8.12: a draft dated after today waits for its day
          : draft && r.date > today ? <><span>{who(r)}</span><span className="no-receipt">{tr`waits for ${dayOf(r.date)} ${monthName(r.date)}`}</span></>
          : draft || r.validated_at === null
            ? <span>{`${who(r)} ${tr('waiting')}`}</span>
            : <button type="button" title={tr('Seal and history')} onClick={() => { onShow('story'); }}>{`${who(r)} `}<span data-mask>{formatStamp(r.validated_at)}</span></button>}
        {r.document ? <button type="button" title={tr('See the document')} onClick={() => { onShow('paper'); }}><ClipIcon />{` ${r.document}`}</button> : null}
        {draft && !r.receipt && !isOpening(r) ? <span className="no-receipt">{tr('no receipt')}</span> : null}
      </div>
      {/* F3.18: the reason it was sent back with (P7.12: to approve) */}
      {sentBack && r.reason !== null ? <p className="sent-back"><b>{tr('Sent back')}</b>{r.reason}</p> : null}
      <div className={`lines mono${size}`}>
        <div className="line line-head"><span className="line-name">{r.label}</span><span className="line-amt">{tr('debit')}</span><span className="line-amt">{tr('credit')}</span></div>
        <LineRows lines={r.lines} back={back} onAccount={onAccount} />
        <div className="line line-total">
          {/* C7.9: an unbalanced draft shows its difference (P7.12: to approve) */}
          <span>{r.balanced ? <span className="line-mark" role="img" aria-label={tr('Debit equals credit')}><EqualsIcon size={10} stroke="2.8" /></span>
            : <span className="difference">{tr`Difference ${formatAmount(r.difference)}`}</span>}</span>
          <span className="line-amt">{formatAmount(r.debit)}</span>
          <span className="line-amt">{formatAmount(r.credit)}</span>
        </div>
      </div>
      {/* F3.9: the reason, before Send back (P7.12: to approve) */}
      {asking === 'send-back' ? (
        <div className="reason">
          <label className="reason-label" htmlFor="reason">{tr('Why it goes back')}</label>
          <textarea id="reason" value={reason} autoFocus onChange={(e) => { onReason(e.target.value); }}></textarea>
          {short > 0 ? <span className="reason-hint">{plural(short, 'more character', 'more characters')}</span> : null}
        </div>
      ) : null}
      {/* F3.12: the mirror lines, before anything is written (P7.12: to approve) */}
      {asking === 'reverse' ? (
        <div className="mirror">
          <div className="mirror-head">{tr`Reversal of ${r.number ?? ''}`}<span>{formatDate(today)}</span></div>
          <div className={`lines mono${size}`}><LineRows lines={mirror(r.lines)} /></div>
          <p className="mirror-note">{tr`Goes to a finance manager to validate. ${r.number ?? ''} stays as it is.`}</p>
        </div>
      ) : null}
      <div className="sel-actions">
        {asking !== null ? (
          <>
            <button type="button" className="j-out" onClick={onCancel}>{tr('Cancel')}</button>
            {asking === 'send-back'
              ? <button type="button" className="j-outv" disabled={busy || short > 0} onClick={onSendBack}>{tr('Send back')}</button>
              : <button type="button" className="j-outv" disabled={busy} onClick={onReverse}><ReverseIcon />{tr('Reverse')}</button>}
          </>
        ) : null}
        {asking === null && draft && canValidate ? (
          <><button type="button" className="j-out" onClick={() => { onAsk('send-back'); }}>{tr('Send back')}</button>
            <button type="button" className="j-outv" onClick={onValidate}>{tr('Validate')}</button></>
        ) : null}
        {/* F3.7: its maker takes it back from the finance manager, or opens it */}
        {mine && r.status === 'submitted' ? <button type="button" className="j-out" disabled={busy} onClick={onWithdraw}>{tr('Withdraw')}</button> : null}
        {/* F3.26: an invoice's lines are changed on the invoice (F4.12) */}
        {mine && r.status !== 'submitted' && r.invoice_id !== null ? <Link className="j-outv" to="/invoices" state={{ invoice: r.invoice_id } satisfies ToInvoice}>{tr('Edit')}</Link>
          : mine && r.status !== 'submitted' ? <button type="button" className="j-outv" autoFocus={focusEdit} disabled={busy} onClick={onEdit}>{tr('Edit')}</button> : null}
        {asking === null && reversible && !waiting
          ? <button type="button" className="j-out" onClick={() => { onAsk('reverse'); }}><ReverseIcon />{tr('Reverse')}</button> : null}
        {reversible && waiting ? <span className="reversed-by mono">{tr('reversal waiting')}</span> : null}
        {struck ? <span className="reversed-by mono">{tr`reversed by ${r.reversed_by ?? ''}`}</span> : null}
      </div>
    </article>
  );
}
