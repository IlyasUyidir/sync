import { useEffect, useState } from 'react';
import { useRpc } from '../api/useRpc';
import type { Doc, Stamp } from '../export/doc';
import { ExportButtons } from '../export/ExportButtons';
import { formatStamp, plural } from '../format';
import { Header, Pair } from '../header/Header';
import { EqualsIcon, LockIcon, NotEqualsIcon } from '../icons';
import { dateArg } from '../journal/JournalList';
import { Mark } from '../page/parts';
import { Line, vars } from '../page/stage';
import { everyRow, useFilters, useLog } from '../page/useLog';
import { firstName, initials } from '../session/session';
import { drawing, headline, type Box, type Flows } from './flows';
import { clock, EVENTS, words } from './words';
import { Refusal } from '../Pages';
import '../page/stage.css';
import './admin.css';
import { msg, sayDb, tr } from '../lang';

type Event = {
  key: string; at: string; category: string; event: string; user_email: string | null; user: string | null; role: string | null; ip: string | null; object_type: string | null; object_id: string | null;
  detail: string | null; suspicious: boolean;
};
const named = (e: Event) => tr(EVENTS[e.event] ?? '') || words(e.event);
const SPANS = [{ hours: 24, label: msg('24 hours') }, { hours: 168, label: msg('7 days') }, { hours: null, label: msg('All') }] as const;
const AWAY = ['login_failure', 'login_lock', 'login_locked'];
const BLANK = { email: '', ip: '', event: '', from: '', to: '' };

/** F1.18, F1.26: who came from where and who was turned away, the suspicious ones flagged (C2.9); every event behind it, as a list. */
export function SecurityScreen() {
  const [hours, setHours] = useState<number | null>(24);
  const [suspicious, setSuspicious] = useState(false);
  const [listed, setListed] = useState<Partial<typeof BLANK> | null>(null);
  const base = { ...(hours === null ? {} : { hours }), ...(suspicious ? { suspicious } : {}) };
  const now = useRpc<Flows>('core', 'security_flows', { filters: base });
  const [last, setLast] = useState(now);
  if (now && now !== last) setLast(now);
  const s = now ?? last;
  const [picked, setPicked] = useState<string | null>(null);
  // what the list is narrowed to goes into the file too (F11.21)
  const [narrow, setNarrow] = useState<Record<string, unknown>>({});
  const filters = { ...base, ...(listed ? narrow : {}) };
  const read = async (x: Stamp): Promise<Doc> => {
    const all = await everyRow<Event>('security_page', { ...filters, until: x.generated_at });
    return { title: tr('Security log'), subtitle: '', tables: [{ name: tr('Security log'),
      columns: [{ title: tr('Time'), kind: 'text', share: 2 }, { title: tr('Event'), kind: 'text', share: 3 }, { title: tr('Email'), kind: 'text', share: 3 }, { title: tr('Role'), kind: 'text', share: 1.6 }, { title: tr('Address'), kind: 'text', share: 2 },
        { title: tr('Suspicious'), kind: 'text', share: 1.2 }, { title: tr('About'), kind: 'text', share: 3 }, { title: tr('Detail'), kind: 'text', share: 4 }],
      rows: all.map((e) => ({ cells: [formatStamp(e.at), named(e), e.user_email, words(e.role), e.ip, e.suspicious ? tr('Yes') : '', [e.object_type, e.object_id].filter(Boolean).join(' '), detailed(e.detail) ?? null] })) }] };
  };
  const span = Object.fromEntries((['from', 'to'] as const).flatMap((k) => (typeof filters[k as keyof typeof filters] === 'string' ? [[`date_${k}`, filters[k as keyof typeof filters]]] : [])));
  const d = s ? drawing(s.flows) : null;
  const box = d?.boxes.find((b) => b.key === picked) ?? d?.boxes.find((b) => !b.let_in) ?? d?.boxes[0];
  return (
    <>
      <Header title={tr('Security')} headline={s ? headline(s) : ''} figures={s ? <div className="ad-pair"><Pair left={{ value: s.let_in, label: tr('Let in') }} right={{ value: s.turned_away, label: tr('Turned away') }}
        mark={<span className={s.turned_away ? 'pair-mark differs' : 'pair-mark'} aria-hidden="true">{s.turned_away ? <NotEqualsIcon size={20} /> : <EqualsIcon size={20} stroke="2.4" />}</span>} /></div> : undefined} />
      <div className="st-bar">
        <div className="st-tabs" role="group" aria-label={tr('Since when')}>{SPANS.map((x) => <button key={x.label} type="button" aria-pressed={hours === x.hours} onClick={() => { setHours(x.hours); }}>{tr(x.label)}</button>)}</div>
        <div className="st-acts ad-tools">
          <button type="button" className="st-o" aria-pressed={listed !== null} onClick={() => { setListed(listed ? null : {}); }}>{tr('Every event')}</button>
          <button type="button" className="st-o" aria-pressed={suspicious} onClick={() => { setSuspicious(!suspicious); }}>{tr('Suspicious only')}</button>
          <ExportButtons files={[{ label: tr('Security log'), kind: 'security_log', params: { ...span, filters }, exts: ['xlsx'], read }]} />
        </div>
      </div>
      {listed ? <Log key={JSON.stringify(listed)} base={base} from={listed} onNarrow={setNarrow} /> : d && s ? (
        <>
          <section className="st-card ad-flows" aria-label={tr('Who came from where')} aria-busy={now === undefined}>
            <h2>{tr('From#place')}</h2><h2 className="to">{tr('To#place')}</h2>
            <svg viewBox="0 0 1200 380" preserveAspectRatio="none" aria-hidden="true">
              {d.curves.map((c) => <path key={c.key} d={c.d} strokeWidth={c.w} />)}
              {d.boxes.map((b) => (b.let_in ? null : <path key={b.key} className="away" d={`M330 ${b.top + b.tall / 2}L470 ${b.top + b.tall / 2}`} />))}
            </svg>
            {d.boxes.map((b) => (
              <button key={b.key} type="button" className={`ad-box${b.let_in ? '' : ' away'}${b.tall < 90 ? ' small' : ''}`} aria-pressed={b === box} ref={vars({ '--y': `${b.top}px`, '--h': `${b.tall}px` })} onClick={() => { setPicked(b.key); }}>
                <b>{b.ip}</b><span>{`${b.times} ${b.let_in ? tr('let in') : tr('turned away')}`}</span>
              </button>
            ))}
            {d.boxes.map((b) => (b.let_in ? null : (
              <div key={b.key} className={d.boxes.length > 2 ? 'ad-stop beside' : 'ad-stop'} ref={vars({ '--y': `${b.top + b.tall / 2}px` })}><i>{b.locked ? <LockIcon size={26} stroke="2" /> : <NotEqualsIcon size={26} />}</i><span data-mask>{b.said}</span></div>
            )))}
            {d.people.map((p) => (
              <button key={p.key} type="button" className="ad-person" title={tr('Everything they did')} ref={vars({ '--y': `${p.y}px`, '--r': `${p.r}px` })} onClick={() => { setListed({ email: p.key }); }}>
                <i>{initials(p.name)}</i><span><b>{p.name}</b><small>{plural(p.times, 'time', 'times')}</small></span>
              </button>
            ))}
            {d.boxes.length === 0 ? <p>{hours === null ? tr('Nobody came yet.') : tr('Nobody came in that time.')}</p> : null}
            {d.more ? <button type="button" className="ad-rest" onClick={() => { setListed({}); }}>{plural(d.more, 'more address', 'more addresses')}</button> : null}
          </section>
          {box ? <Steps box={box} base={base} onAll={() => { setListed({ ip: box.ip }); }} /> : null}
        </>
      ) : null}
    </>
  );
}

/** What came from one address, step by step: the last five. */
function Steps({ box, base, onAll }: { box: Box; base: Record<string, unknown>; onAll: () => void }) {
  const page = useRpc<{ rows: Event[] }>('core', 'security_page', { filters: { ...base, ip: box.none ? '' : box.ip, event: box.let_in ? 'login success' : 'login' }, size: 1000 });
  const [kept, setKept] = useState(page);
  if (page && page !== kept) setKept(page);
  const mine = ((page ?? kept)?.rows ?? []).filter((e) => (e.ip ?? tr('No address')) === box.ip && (box.let_in ? e.event === 'login_success' : AWAY.includes(e.event)));
  const steps = mine.slice(0, 5).reverse();
  const last = mine[0] ? clock(mine[0].at) : null;
  const who = [...new Set(box.flows.map((f) => (f.user ? firstName(f.user) : f.email ?? tr('nobody known'))))];
  return (
    <section className="st-card ad-steps" aria-label={box.ip} aria-busy={page === undefined}>
      <div className="ad-steps-head"><h2>{tr`${box.ip} to ${who.slice(0, 4).join(', ')}`}</h2><span>{box.times > 5 ? <button type="button" onClick={onAll}>{tr`All ${box.times}`}</button> : null}<span data-mask>{last?.day}</span></span></div>
      <ol>{steps.map((e) => (
        <li key={e.key} className={e.suspicious ? 'bad' : undefined}><i></i><time data-mask>{`${clock(e.at).day === last?.day ? '' : `${clock(e.at).day.slice(0, 5)} `}${seconds(e.at)}`}</time><b>{tr(SHORT[e.event] ?? '') || named(e)}</b>{who.length > 1 ? <small>{e.user ?? e.user_email}</small> : null}</li>
      ))}</ol>
    </section>
  );
}
const SHORT: Record<string, string> = { login_failure: msg('Wrong password'), login_lock: msg('Locked'), login_locked: msg('Tried while locked'), login_success: msg('Signed in') };
const SECONDS = new Intl.DateTimeFormat('en-GB', { timeZone: 'Africa/Casablanca', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' });
/** SYNC-AUTH-01 Email or password is wrong: the code stays, what it says is translated. */
const detailed = (d: string | null) => d?.replace(/^(SYNC-[A-Z]+-\d+ )?([^]*)$/, (_, code: string | undefined, said: string) => `${code ?? ''}${sayDb(said)}`);
const seconds = (at: string) => SECONDS.format(new Date(at));

/** F1.26: every event, narrowed by who, where, what and when. */
function Log({ base, from, onNarrow }: { base: Record<string, unknown>; from: Partial<typeof BLANK>; onNarrow: (filters: Record<string, unknown>) => void }) {
  const { typed, set, filters } = useFilters({ ...BLANK, ...from });
  const { rows, more, fetching, refused } = useLog<Event>('security_page', { ...base, ...filters });
  useEffect(() => { onNarrow(filters); }, [filters, onNarrow]);
  return (
    <section className="st-card ad-log" aria-label={tr('Every event')}>
      <div className="ad-filters">
        <Line label={tr('Email')} value={typed.email} onChange={(email) => { set({ email }); }} />
        <Line label={tr('Address')} value={typed.ip} onChange={(ip) => { set({ ip }); }} />
        <Line label={tr('Event')} value={typed.event} options={[{ value: '', label: tr('Every event') }, ...Object.entries(EVENTS).map(([value, label]) => ({ value: value.replaceAll('_', ' '), label: tr(label) }))]} onChange={(event) => { set({ event }); }} />
        <Line label={tr('From')} placeholder={tr('dd/mm/yyyy')} value={typed.from} invalid={dateArg(typed.from) === undefined} onChange={(x) => { set({ from: x }); }} />
        <Line label={tr('To')} placeholder={tr('dd/mm/yyyy')} value={typed.to} invalid={dateArg(typed.to) === undefined} onChange={(to) => { set({ to }); }} />
      </div>
      <div className="pg-scroll"><table className="pg-t" aria-busy={fetching}>
        <thead><tr><th scope="col">{tr('Time')}</th><th scope="col">{tr('Event')}</th><th scope="col">{tr('Who')}</th><th scope="col">{tr('Address')}</th><th scope="col">{tr('Detail')}</th></tr></thead>
        <tbody>{rows.map((e) => (
          <tr key={e.key}><td className="nw"><span data-mask>{formatStamp(e.at)}</span></td><td>{named(e)}{e.suspicious ? <> <Mark tone="warn">{tr('Suspicious')}</Mark></> : null}</td>
            <td>{e.user ?? e.user_email ?? (e.category === 'admin' ? tr('The system') : tr('Unknown'))}{e.user ? <small>{e.user_email}</small> : null}</td><td className="pg-mono nw">{e.ip}</td><td>{detailed(e.detail)}</td></tr>
        ))}</tbody>
      </table></div>
      {rows.length === 0 && !fetching ? <p className="pg-soft">{tr('Nothing matches.')}</p> : null}
      {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
      {more ? <div className="pg-more"><button type="button" className="st-o" onClick={more}>{tr('Show older ones')}</button></div> : null}
    </section>
  );
}
