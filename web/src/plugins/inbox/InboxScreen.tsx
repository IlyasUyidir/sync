import { useEffect, useMemo, useRef, useState } from 'react';
import { Link } from 'react-router';
import { act, said, useOutcome } from '../../core/api/action';
import { ApiError, currentEpoch, rpc, uuidOf } from '../../core/api/client';
import { peek, refetch, useReading, useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, monthYear, plural, type Amount, type IsoDate } from '../../core/format';
import { Header, Pair } from '../../core/header/Header';
import { EqualsIcon, NotEqualsIcon, PlusIcon, ReverseIcon, TrayIcon } from '../../core/icons';
import { Cell } from '../../core/journal/DraftEditor';
import type { Form } from '../../core/journal/draft';
import type { At } from '../../core/journal/JournalScreen';
import { NewPartyCard } from '../../core/journal/NewParty';
import { FILES, upload } from '../../core/journal/upload';
import { useCheck } from '../../core/journal/useCheck';
import { Refusal } from '../../core/Pages';
import { firstName, initials, type Session } from '../../core/session/session';
import { Paper } from '../../core/viewer/Paper';
import { applyLike, blankPaper, changePaper, clearPaper, isStarted, kindsOf, makeCall, putPaper, usePapers, type Suggestion, type Typed } from './desk';
import { Mark, PaperForm, Seam, type Preview } from './PaperForm';
import '../../core/journal/journal.css';
import '../../core/journal/editor.css';
import './inbox.css';
import { msg, sayDb, tr } from '../../core/lang';

const STATES = ['new', 'drafted', 'posted', 'dismissed'] as const;
type State = (typeof STATES)[number];
const TITLES: Record<State, string> = { new: msg('New'), drafted: msg('Drafted'), posted: msg('Posted'), dismissed: msg('Dismissed') };

/** F2.24: a draft or an entry that carries the paper; `key`: the Journal's row (F3.25). */
type LinkRow = { key: string; ref: string | null; status: string; date: IsoDate; label: string; piece_ref: string | null; maker: string | null };
export type Item = {
  document_id: string; filename: string; mime: string; received_at: string; received_by: string | null; received_by_name: string | null;
  state: State; mine: boolean; dismiss_reason: string | null; dismissed_by_name: string | null; links: LinkRow[];
};
/** F2.23: inbox.screen(). */
export type Page = { as_of: IsoDate; read_at: string; state: State; counts: Record<State, number>; rows: Item[]; next: string | null };

// the actions the Inbox runs: their outcome shows here (F1.13)
const MAKE = 'inbox-make';
const PARTY = 'inbox-party';
const ACTIONS = [MAKE, PARTY, 'inbox-dismiss', 'inbox-restore'] as const;
const REASONS = [msg('A quote'), msg('Not ours'), msg('Already booked')];
const STATUS: Record<string, string> = { draft: msg('not submitted'), submitted: msg('waits for a stamp'), rejected: msg('sent back'), posted: msg('validated') };
/** P9.6: how long the two halves take to meet. */
const MEET = 520;

/** F2.6: the reason as inbox.dismiss counts it. */
const reasonLength = (r: string) => [...r.trim()].length;
const still = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;
const from = (i: Item) => (i.received_by_name === null ? '' : tr`from ${firstName(i.received_by_name)}#maker`);

/** F2.27: what became of a file that made no new paper. */
type News = { key: number; name: string; text: string; code: string; bad: boolean; id: string | null };
/** F2.30: a draft made here, listed until the screen is left. */
type Made = { key: string; piece: string; file: string; amount: Amount | null; date: IsoDate };
let made = 0;

/** F2.27: files dropped anywhere on the page while the Inbox shows. */
function useDrop(onFiles: ((files: File[]) => void) | null): boolean {
  const [over, setOver] = useState(false);
  useEffect(() => {
    if (!onFiles) return undefined;
    const files = (e: DragEvent) => e.dataTransfer?.types.includes('Files') ?? false;
    const drag = (e: DragEvent) => { if (files(e)) { e.preventDefault(); setOver(true); } };
    const leave = (e: DragEvent) => { if (e.relatedTarget === null) setOver(false); };
    const drop = (e: DragEvent) => {
      if (!files(e)) return;
      e.preventDefault();
      setOver(false);
      onFiles([...e.dataTransfer?.files ?? []]);
    };
    window.addEventListener('dragover', drag);
    window.addEventListener('dragleave', leave);
    window.addEventListener('drop', drop);
    return () => { window.removeEventListener('dragover', drag); window.removeEventListener('dragleave', leave); window.removeEventListener('drop', drop); };
  }, [onFiles]);
  return over;
}

function AddButton({ className, sending, onFiles }: { className: string; sending: string | null; onFiles: (files: File[]) => void }) {
  return (
    <label className={sending === null ? className : `${className} held`}><PlusIcon />{sending ?? tr('Add papers')}
      <input type="file" accept={FILES} multiple disabled={sending !== null} onChange={(e) => { onFiles([...e.target.files ?? []]); e.target.value = ''; }} /></label>
  );
}

function Slip({ item, started, selected, onPick }: { item: Item; started: boolean; selected: boolean; onPick: () => void }) {
  const small = started ? tr('Started') : item.state === 'drafted' ? plural(item.links.length, 'draft', 'drafts') : tr(TITLES[item.state]);
  return (
    <button type="button" className="ib-slip" role="tab" aria-selected={selected} onClick={onPick}>
      <span className="ib-mini" aria-hidden="true"><i></i><i></i><i></i></span>
      <span><b>{item.filename}</b><small className={started ? 'started' : undefined}>{small}</small></span>
    </button>
  );
}

/** F2.13: the drafts and entries that carry the paper. */
function Links({ item, onAgain }: { item: Item; onAgain: (() => void) | null }) {
  return (
    <article className="ib-card solid" aria-label={tr('Made from this paper')}>
      <h2 className="ib-h">{tr('Made from this paper')}</h2>
      <div className="ib-links">
        {item.links.map((l) => (
          <div key={l.key} className="ib-link">
            <span className="maker" title={l.maker === null ? undefined : tr`Made by ${firstName(l.maker)}`}>{l.maker === null ? '' : initials(l.maker)}</span>
            <span><b>{l.ref ?? l.piece_ref ?? tr('No number')}</b><small>{l.label}</small><small>{`${formatDate(l.date)}, ${tr(STATUS[l.status] ?? l.status)}`}</small></span>
            <Link to="/journal" state={{ row: l.key, date: l.date } satisfies At}>{tr('Open in Journal')}</Link>
          </div>
        ))}
      </div>
      {onAgain ? <button type="button" className="t-link ib-more" onClick={onAgain}><PlusIcon />{tr('Another draft from this paper')}</button> : null}
    </article>
  );
}

export function InboxScreen({ session }: { session: Session }) {
  const writes = session.role === 'accountant';
  // F1.5: the session this screen shows; an answer that comes in a later one touches nothing typed there
  const session0 = currentEpoch();
  const here = () => session0 === currentEpoch();
  const [tab, setTab] = useState<State>('new');
  // F2.23: the keys of the pages gone through
  const [pages, setPages] = useState<string[]>([]);
  const [picked, setPicked] = useState<string | null>(null);
  const answer = useRpc<Page>('inbox', 'screen', { state: tab, after: pages.at(-1) ?? null });
  // the tab before stays in view until the next one has come
  const [last, setLast] = useState<Page | undefined>(answer);
  if (answer && answer !== last) setLast(answer);
  // the last papers of a page went elsewhere: back to the first page
  if (answer && answer.rows.length === 0 && pages.length) setPages([]);
  const d = answer ?? last;
  const form = useRpc<Form>('core', 'draft_form', writes ? undefined : null);
  const codes = useRpc<string[]>('inbox', 'templates', writes ? undefined : null);
  const papers = usePapers();
  const reading = useReading();
  const outcome = useOutcome(ACTIONS);
  const [asking, setAsking] = useState<{ id: string; reason: string } | null>(null);
  const [sending, setSending] = useState<string | null>(null);
  // F2.27: the files being sent, one after the other; those dropped meanwhile join them
  const queue = useRef<File[] | null>(null);
  const [news, setNews] = useState<News[]>([]);
  const [log, setLog] = useState<Made[]>([]);
  // F2.30, P9.6: the paper just drafted, shown while its two halves meet
  const [meeting, setMeeting] = useState<{ item: Item; typed: Typed; preview: Preview | null } | null>(null);
  const [shaken, setShaken] = useState(0);
  // the paper the last action was about: its refusal shows on it, or above another
  const [tried, setTried] = useState<string | null>(null);

  const elsewhere = d !== undefined && picked !== null && !d.rows.some((r) => r.document_id === picked);
  const one = useRpc<Item>('inbox', 'item', elsewhere ? { document_id: picked } : null);
  const item = meeting?.item ?? d?.rows.find((r) => r.document_id === picked) ?? (one && d && one.state === d.state ? one : undefined) ?? d?.rows[0];
  const id = item?.document_id ?? '';
  // F2.28: a new paper opens on its fields, the same ones until something is typed
  const { kinds, blank } = useMemo(() => {
    const all = form && codes ? kindsOf(form, codes) : [];
    return { kinds: all, blank: form && all[0] ? blankPaper(all[0], form) : undefined };
  }, [form, codes]);
  const kept = papers.get(id);
  // another draft of a drafted paper is asked for
  const typed = meeting?.typed ?? kept ?? (writes && item?.state === 'new' ? blank ?? null : null);
  const kind = typed ? kinds.find((k) => k.code === typed.step.code) : undefined;
  const call = typed && kind && form && item ? makeCall(kind, typed, form, item.document_id) : null;
  const adding = typed?.adding ?? null;
  const busy = outcome.busy || reading || meeting !== null;
  // what is typed while its draft is made would go with the paper, unsaid: nothing is typed until the answer
  const making = meeting !== null || (outcome.busy && outcome.action === MAKE);
  // F2.10: what the draft would book; nothing is written
  const check = useCheck<Preview>('template_check', call && kind ? JSON.stringify({ code: kind.code, params: call.params }) : null, busy);
  const preview = meeting ? meeting.preview : call ? check.answer : null;
  const fresh = meeting !== null || check.fresh;

  const add = (files: File[]) => {
    if (!files.length || !d) return;
    if (queue.current) { queue.current.push(...files); return; }
    const all = [...files];
    queue.current = all;
    const epoch = currentEpoch();
    const readAt = Date.parse(d.read_at);
    void (async () => {
      const told: News[] = [];
      const ids: string[] = [];
      let lost = false;
      setNews([]);
      for (const [n, file] of all.entries()) {
        setSending(all.length === 1 ? tr('Sending') : tr`Sending ${n + 1} of ${all.length}`);
        const tell = (more: Partial<News>) => { made += 1; told.push({ key: made, name: file.name, text: '', code: '', bad: true, id: null, ...more }); };
        try {
          const doc = await upload(file);
          // C17.3, F2.2: what was in the books before this page read them, came from someone else, or came twice in one go, is
          // not new
          const was = await rpc<Item>('inbox', 'item', { document_id: doc });
          if (ids.includes(doc)) tell({ bad: false, id: doc, text: tr('came twice, it is one paper') });
          else if (was.received_by !== session.userId || Date.parse(was.received_at) <= readAt) tell({ bad: false, id: doc, text: tr`is already here, ${was.state === 'new' ? from(was) : tr(TITLES[was.state]).toLowerCase()}` });
          else ids.push(doc);
        } catch (e) {
          const why = said(e, tr('did not arrive: add it again'));
          if (!(e instanceof ApiError)) lost = true;
          tell({ text: sayDb(why.sentence), code: why.code });
        }
        if (epoch !== currentEpoch()) { queue.current = null; return; }
      }
      queue.current = null;
      setSending(null);
      setNews(told);
      if (ids.length || lost) await refetch();
      if (ids[0] !== undefined && epoch === currentEpoch()) { setTab('new'); setPages([]); setPicked(ids[0]); }
    })();
  };
  const over = useDrop(writes ? add : null);

  if (!d) return <Header title={tr('Inbox')} headline="" period={monthYear(session.today)} />;
  const { counts } = d;
  const open = (state: State, doc: string | null) => { setTab(state); setPages([]); setPicked(doc); setAsking(null); };
  const pick = (doc: string) => { if (!meeting) { setPicked(doc); setAsking(null); } };
  const change = (f: (t: Typed) => Typed) => { if (!making) changePaper(id, f, blank); };
  // F2.9: the suggestion comes for the party just picked, and only if it is still the one of this paper
  const suggest = (party: string) => {
    const epoch = currentEpoch();
    rpc<Suggestion>('inbox', 'suggest', { party_id: party }).then((s) => {
      if (form && epoch === currentEpoch()) changePaper(id, (t) => (t.step.party.id === party ? applyLike(t, s, kinds, form) : t));
    }, () => undefined); // without it, the account is typed
  };
  const show = (n: News) => {
    if (n.id === null) return;
    const doc = n.id;
    rpc<Item>('inbox', 'item', { document_id: doc }).then((i) => { open(i.state, doc); setNews((x) => x.filter((y) => y.key !== n.key)); }, () => undefined);
  };
  // F2.30: one call; accepted, the two halves meet and the next paper opens; refused, all stays as typed
  const make = () => {
    if (!call || !typed || !item || busy) return;
    let draft = '';
    let since = 0;
    const done = { item, typed, preview: check.fresh ? check.answer : null };
    const { date } = call;
    setTried(id);
    void act(MAKE, [async () => {
      const a = await rpc<unknown>('inbox', call.name, call.args);
      draft = uuidOf(call.name === 'make_invoice' ? (a as { draft_id?: unknown } | null)?.draft_id : a, call.name);
      if (!here()) return;
      clearPaper(id);
      since = performance.now();
      if (!still()) setMeeting(done);
    }], () => draft !== '').then(() => {
      if (draft === '') { setShaken((n) => n + 1); return; }
      const finish = () => {
        setMeeting(null);
        setPicked(null);
        // made before its lines had come, it shows no total
        setLog((l) => [{ key: `d${draft}`, piece: typed.step.piece.trim() || item.filename, file: item.filename, amount: done.preview?.credit ?? null, date }, ...l]);
      };
      if (still()) finish(); else setTimeout(finish, Math.max(0, MEET - (performance.now() - since)));
    });
  };
  const dismiss = (i: Item, reason: string) => {
    if (busy || reasonLength(reason) < 3) return;
    let gone = false;
    setTried(i.document_id);
    void act('inbox-dismiss', [async () => { await rpc('inbox', 'dismiss', { document_id: i.document_id, reason }); gone = true; }],
      () => gone).then(() => { if (gone && here()) { clearPaper(i.document_id); setAsking(null); setPicked(null); } });
  };
  const restore = (i: Item) => {
    if (busy) return;
    let now: State | null = null;
    setTried(i.document_id);
    void act('inbox-restore', [async () => { now = await rpc<State>('inbox', 'restore', { document_id: i.document_id }); }], () => now !== null)
      .then(() => { if (now) open(now, i.document_id); });
  };
  const addParty = (party: Record<string, unknown>, name: string) => {
    if (busy) return;
    let party_id = '';
    setTried(id);
    void act(PARTY, [async () => {
      party_id = uuidOf(await rpc<unknown>('core', 'party_create', { party }), 'party_create');
      if (here()) change((t) => ({ ...t, step: { ...t.step, party: { id: party_id, text: name } } }));
    }], () => peek<Form>('core', 'draft_form')?.parties.some((p) => p.id === party_id) ?? false).then(() => { if (party_id && here()) changePaper(id, (t) => ({ ...t, adding: null })); });
  };
  const again = () => { if (blank && !busy) putPaper(id, blank); };

  const why = outcome.refused && outcome.action !== PARTY ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null;
  const refused = tried === id ? why : null;
  const who = kind?.party === 'customer' ? 'customer' : 'supplier';
  const middle = () => {
    if (!item) return null;
    if (asking?.id === id || item.state === 'dismissed') return <Mark is="waits" label={tr('Not booked')} />;
    if (typed && kind) {
      return (
        <Seam typed={typed} kind={kind} preview={preview} fresh={fresh} ready={call !== null && adding === null} busy={busy} onTyped={change}>
          {item.state !== 'new' ? <button type="button" className="ib-ghost" disabled={busy} onClick={() => { clearPaper(id); }}>{tr('Cancel')}</button>
            : item.mine ? <button type="button" className="ib-ghost" disabled={busy} onClick={() => { setAsking({ id, reason: '' }); }}>{tr('Dismiss')}</button> : null}
        </Seam>
      );
    }
    if (item.state === 'new') return <Mark is="waits" label={writes ? tr('Opening') : tr('Waits for a draft')} />;
    return <Mark is="same" label={tr(TITLES[item.state])} />;
  };
  const right = () => {
    if (!item) return null;
    if (asking?.id === id) {
      return (
        <article className="ib-card" aria-label={tr('Dismiss')}>
          <form onSubmit={(e) => { e.preventDefault(); dismiss(item, asking.reason); }}>
            <h2 className="ib-h">{tr('Why is it not booked?')}</h2>
            <div className="ib-why">{REASONS.map((r) => (
              <button key={r} type="button" aria-pressed={asking.reason === tr(r)} onClick={() => { setAsking({ id, reason: tr(r) }); }}>{tr(r)}</button>
            ))}</div>
            <div className="ib-row"><Cell label={tr('Reason')} size="ed-w">{(field) => <input id={field} value={asking.reason} autoFocus onChange={(e) => { setAsking({ id, reason: e.target.value }); }} />}</Cell></div>
            {refused}
            <div className="sel-actions">
              <button type="button" className="j-out" onClick={() => { setAsking(null); }}>{tr('Cancel')}</button>
              <button type="submit" className="j-outv" disabled={busy || reasonLength(asking.reason) < 3}>{tr('Dismiss')}</button>
            </div>
          </form>
        </article>
      );
    }
    if (item.state === 'dismissed') {
      return (
        <article className="ib-card solid" aria-label={tr('Dismissed')}>
          <h2 className="ib-h">{item.dismiss_reason}</h2>
          <p className="ib-sub">{item.dismissed_by_name === null ? tr('Dismissed') : tr`Dismissed by ${firstName(item.dismissed_by_name)}`}</p>
          {refused}
          {item.mine ? <div className="sel-actions ib-start"><button type="button" className="j-outv" disabled={busy} onClick={() => { restore(item); }}><ReverseIcon />{tr('Restore')}</button></div> : null}
        </article>
      );
    }
    if (typed && form && kind) {
      if (adding) {
        return (
          <NewPartyCard key={id} typed={adding} what={who} busy={busy} refused={outcome.action === PARTY && tried === id ? outcome.refused : null}
            onTyped={(more) => { change((t) => ({ ...t, adding: { ...(t.adding ?? adding), ...more } })); }} onCancel={() => { change((t) => ({ ...t, adding: null })); }} onAdd={addParty} />
        );
      }
      return (
        <PaperForm key={`${id}${shaken}`} typed={typed} kinds={kinds} form={form} preview={preview} fresh={fresh} shake={shaken > 0 && outcome.refused !== null && outcome.action === MAKE && tried === id}
          onTyped={change} onSupplier={suggest} onNewSupplier={(name) => { change((t) => ({ ...t, adding: { name, ice: '', days: '60', city: '' } })); }} onMake={make}>
          {refused ?? (check.refused ? <Refusal sentence={check.refused.sentence} code={check.refused.code} /> : null)}
        </PaperForm>
      );
    }
    if (item.state === 'new') {
      return writes ? null : (
        <article className="ib-card" aria-label={tr('Not drafted')}>
          <div className="sel-head"><div className="ib-w"><h2 className="ib-h">{tr('Not drafted yet')}</h2><p className="ib-sub">{tr('An accountant books it, then you validate')}</p></div>
            {item.received_by_name === null ? null : <span className="maker" title={tr`From ${firstName(item.received_by_name)}#maker`}>{initials(item.received_by_name)}</span>}</div>
        </article>
      );
    }
    return <Links item={item} onAgain={writes ? again : null} />;
  };

  return (
    <>
      <Header title={tr('Inbox')} headline={plural(counts.new, 'document', 'documents')} period={monthYear(d.as_of)} figures={
        <Pair left={{ value: String(counts.new), label: tr('On paper') }} right={{ value: String(counts.drafted), label: tr('Drafted') }}
          mark={counts.new === 0 ? <span className="pair-mark" role="img" aria-label={tr('Every paper is drafted')}><EqualsIcon size={20} stroke="2.4" /></span>
            : <span className="pair-mark differs" role="img" aria-label={tr('Papers wait for a draft')}><NotEqualsIcon size={20} /></span>} />
      } />
      <div className="j-bar">
        <div role="tablist" aria-label={tr('State')} className="j-tabs">
          {STATES.map((s) => (
            <button key={s} type="button" className="j-tab" role="tab" aria-selected={tab === s} onClick={() => { if (!meeting) open(s, null); }}>{tr(TITLES[s])}<span className="j-tab-n">{counts[s]}</span></button>
          ))}
        </div>
        <span className="j-space"></span>
        {writes && (item || d.state !== 'new') ? <AddButton className="j-all ib-add" sending={sending} onFiles={add} /> : null}
      </div>
      {news.length ? (
        <div className="ib-news" role="status">{news.map((n) => (
          <div key={n.key} className={n.bad ? 'ib-new bad' : 'ib-new'}><span><b>{n.name}</b>{` ${n.text}`}{n.code ? <small className="mono">{n.code}</small> : null}</span>
            {n.id === null ? <button type="button" onClick={() => { setNews(news.filter((x) => x.key !== n.key)); }}>{tr('Hide')}</button> : <button type="button" onClick={() => { show(n); }}>{tr('Show it')}</button>}</div>
        ))}</div>
      ) : null}
      {refused ? null : why}
      {over || !item ? (
        <section className={over || d.state === 'new' ? 'ib-zone' : 'ib-zone plain'} aria-label={over || d.state === 'new' ? tr('Add papers') : tr(TITLES[d.state])}>
          <span className="ib-tray"><TrayIcon /></span>
          <strong>{over ? tr('Drop them here') : d.state === 'new' ? tr('Inbox is empty') : d.state === 'drafted' ? tr('Nothing drafted') : d.state === 'posted' ? tr('Nothing posted') : tr('Nothing dismissed')}</strong>
          {writes && (over || d.state === 'new') ? <span>{tr('Drop papers here: PDF, JPG or PNG, up to 5 MB')}</span> : null}
          {writes && !over && d.state === 'new' ? <AddButton className="ib-act" sending={sending} onFiles={add} /> : null}
        </section>
      ) : (
        <>
          <div className="ib-slips">
            <div role="tablist" aria-label={tr('Papers')} className="ib-queue">{[...(d.rows.some((r) => r.document_id === id) ? [] : [item]), ...d.rows].map((r) => (
              <Slip key={r.document_id} item={r} started={isStarted(papers.get(r.document_id))} selected={r.document_id === id} onPick={() => { pick(r.document_id); }} />
            ))}</div>
            {pages.length ? <button type="button" className="j-out" onClick={() => { setPages([]); setPicked(null); }}>{tr('First page')}</button> : null}
            {d.next === null ? null : <button type="button" className="j-out" onClick={() => { if (d.next !== null) setPages([...pages, d.next]); setPicked(null); }}>{tr('Next 50')}</button>}
          </div>
          <section className="ib-stage" aria-label={tr('Paper and draft')}>
            <i className="ib-seam" aria-hidden="true"></i>
            <div className="ib-grid">
              <div className={meeting ? 'ib-side left meet' : 'ib-side left'}><Paper key={id} id={id} name={item.filename} foot={from(item)} off={item.state === 'dismissed'} /></div>
              <div className="ib-mid">{middle()}</div>
              <div className={meeting ? 'ib-side right meet' : 'ib-side right'}>{right()}</div>
            </div>
          </section>
        </>
      )}
      {log.length ? (
        <div className="ib-log" aria-label={tr('Drafted here')} role="log">{log.map((g) => (
          <div key={g.key} className="ib-logged"><span className="ib-dot"><EqualsIcon size={14} stroke="2.6" /></span><span><b>{g.piece}</b>{tr` drafted from ${g.file}`}</span>
            <span className="ib-amt">{g.amount === null ? '' : formatAmount(g.amount)}</span><Link to="/journal" state={{ row: g.key, date: g.date } satisfies At}>{tr('Open in Journal')}</Link></div>
        ))}</div>
      ) : null}
    </>
  );
}
