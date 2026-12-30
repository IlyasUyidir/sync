import { useRef, useState } from 'react';
import { Link, useLocation } from 'react-router';
import { useRpc } from '../api/useRpc';
import type { Doc, Stamp } from '../export/doc';
import { ExportButtons } from '../export/ExportButtons';
import { formatAmount, formatStamp, plural, type Amount, type IsoDate } from '../format';
import { Header } from '../header/Header';
import { BackIcon, ForwardIcon, NotEqualsIcon } from '../icons';
import { dateArg } from '../journal/JournalList';
import type { At } from '../journal/JournalScreen';
import { Field } from '../page/parts';
import { Pop } from '../page/Pop';
import { everyRow, useFilters } from '../page/useLog';
import { firstName, initials, type Session } from '../session/session';
import { barAt, look, slots, GROUPS, type Bar, type Strip } from './strip';
import { clock, done, words } from './words';
import '../page/stage.css';
import './admin.css';
import { tr } from '../lang';

type Side = Record<string, unknown> | null;
type Row = {
  id: number | string; at: string; user: string | null; user_email: string | null; role: string | null; ip: string | null; category: string; action: string; object_type: string | null; object_id: string | null;
  reason: string | null; before: Side; after: Side;
};

/** What a value was, as text: null is nothing, an object its JSON. */
const say = (v: unknown): string => (v === null || v === undefined ? '' : typeof v === 'object' ? JSON.stringify(v) : String(v));

/** F1.19: field by field, those that changed; of a new or removed row, those that hold something. */
export function changes(before: Side, after: Side): { field: string; was: string; is: string }[] {
  const keys = [...new Set([...Object.keys(before ?? {}), ...Object.keys(after ?? {})])];
  return keys.map((field) => ({ field, was: say(before?.[field]), is: say(after?.[field]) })).filter((c) => c.was !== c.is);
}

const SHORT: Record<string, string> = { ice: 'ICE', if_number: 'IF', rc_number: 'RC', tp_number: 'TP', cnss_number: 'CNSS', rib: 'RIB' };
// what a reader looks for first
const FIRST = ['name', 'full_name', 'ref', 'label', 'status', 'city', 'address', 'ice', 'capital'];
/** The changes of a row in the order they are read, amounts as amounts. */
export function moved(before: Side, after: Side): { field: string; was: string; is: string }[] {
  const value = (field: string, v: string) => (field === 'capital' && /^\d+(\.\d+)?$/.test(v) ? formatAmount(v as unknown as Amount) : v);
  const place = (f: string) => (FIRST.includes(f) ? FIRST.indexOf(f) : FIRST.length);
  return changes(before, after).sort((a, b) => place(a.field) - place(b.field)).map((c) => ({ field: SHORT[c.field] ?? words(c.field), was: value(c.field, c.was), is: value(c.field, c.is) }));
}

/** F1.28: where the Journal shows it. */
function Place({ args }: { args: { draft_id: string } | { entry_id: string } }) {
  const place = useRpc<{ row: string; date: IsoDate; ref: string | null } | null>('core', 'entry_place', args);
  return place ? <Link className="pg-link" to="/journal" state={{ row: place.row, date: place.date } satisfies At}>{place.ref ? tr`Open ${place.ref}` : tr('Open it')}</Link> : null;
}

const BLANK = { user: '', action: '', object_type: '', object_id: '', from: '', to: '', id: '' };

/** F1.19, F1.27: every action since the first, a bar each in their order; the one under the mark is opened below. The administrator sees the `security` and `admin` rows only. */
export function AuditScreen({ session }: { session: Session }) {
  const asked = (useLocation().state as { id?: string } | null)?.id ?? '';
  const { typed, set, filters } = useFilters({ ...BLANK, id: asked });
  const [group, setGroup] = useState('all');
  const [open, setOpen] = useState<'who' | 'when' | null>(null);
  const [upto, setUpto] = useState<number | null>(null);
  const [picked, setPicked] = useState<number | null>(null);
  const groups = GROUPS.filter((g) => session.role !== 'sysadmin' || g.admin);
  const categories = groups.find((g) => g.key === group)?.categories.join(',') ?? '';
  const sent = { ...filters, ...(categories ? { categories } : {}) };
  const answer = useRpc<Strip>('core', 'audit_strip', { filters: sent, upto });
  const [last, setLast] = useState(answer);
  if (answer && answer !== last) setLast(answer);
  const strip = answer ?? last;
  const count = (g: (typeof GROUPS)[number]) => (g.key === 'all' ? Object.values(strip?.counts ?? {}).reduce((a, b) => a + b, 0) : g.categories.reduce((n, c) => n + (strip?.counts[c] ?? 0), 0));
  const read = async (s: Stamp): Promise<Doc> => {
    const all = await everyRow<Row>('audit_page', { ...sent, until: s.generated_at });
    return { title: tr('Audit extract'), subtitle: Object.entries(sent).map(([k, v]) => `${words(k)}: ${say(v)}`).join(', '), tables: [{ name: tr('Audit extract'),
      columns: [{ title: tr('No.'), kind: 'count', share: 0.8 }, { title: tr('Time'), kind: 'text', share: 1.7 }, { title: tr('Who'), kind: 'text', share: 2 }, { title: tr('Action'), kind: 'text', share: 2 }, { title: tr('About'), kind: 'text', share: 2.6 },
        { title: tr('Reason'), kind: 'text', share: 2 }, { title: tr('Changes'), kind: 'text', share: 5 }],
      rows: all.map((r) => ({ cells: [String(r.id), formatStamp(r.at), r.user ?? r.user_email, words(r.action), [words(r.object_type), r.object_id].filter(Boolean).join(' '), r.reason,
        changes(r.before, r.after).map((c) => `${c.field}: ${c.was === '' ? '' : `${c.was} → `}${c.is === '' ? 'nothing' : c.is}`).join('; ')] })) }] };
  };
  const span = Object.fromEntries((['from', 'to'] as const).flatMap((k) => (typeof filters[k] === 'string' ? [[`date_${k}`, filters[k]]] : [])));
  const bars = strip?.bars ?? [];
  // the one picked, else the last that changed something
  const at = bars.find((b) => b[0] === picked) ?? bars.findLast((b) => b[3] && b[1] !== 'security') ?? bars.at(-1);
  const total = groups[0] ? count(groups[0]) : 0;
  const start = () => { setUpto(null); setPicked(null); };
  const change = (more: Partial<typeof BLANK>) => { set(more); start(); };
  const on = { who: [typed.user, typed.action, typed.object_type, typed.object_id].filter(Boolean).join(' '), when: [typed.from, typed.to].filter(Boolean).join(tr(' to ')) };
  const button = (k: keyof typeof on, name: string) => <button type="button" className="st-o" data-pops aria-pressed={on[k] !== ''} title={on[k] || undefined} onClick={() => { setOpen(open === k ? null : k); }}>{name}</button>;
  return (
    <>
      <Header title={tr('Audit')} headline={strip ? plural(total, 'action', 'actions') : ''} />
      <div className="st-bar">
        <div className="st-tabs" role="group" aria-label={tr('Which actions')}>{groups.map((g) => <button key={g.key} type="button" aria-pressed={group === g.key} onClick={() => { setGroup(g.key); start(); }}>{`${tr(g.name)} ${count(g)}`}</button>)}</div>
        <div className="st-acts ad-tools">
          {typed.id ? <button type="button" className="st-o" aria-pressed="true" title={tr('Show every row')} onClick={() => { change({ id: '' }); }}>{tr`Only row ${typed.id} ×`}</button> : <>{button('who', tr('Who'))}{button('when', tr('When'))}</>}
          {/* F11.21 */}
          {session.role === 'auditor' ? <ExportButtons files={[{ label: tr('Audit extract'), kind: 'audit_extract', params: { ...span, filters: sent }, exts: ['pdf', 'xlsx'], read }]} /> : null}
          {open ? (
            <Pop label={open === 'who' ? tr('Who') : tr('When')} className="ad-ask" title={open === 'who' ? tr('Who did what') : tr('When')} onClose={() => { setOpen(null); }}>
              <div className="pg-fields">
                {open === 'who' ? (
                  <>
                    <Field label={tr('Name or email')} type="search" size="w" value={typed.user} onChange={(user) => { change({ user }); }} />
                    <Field label={tr('Action')} size="w" value={typed.action} placeholder="validate" onChange={(action) => { change({ action }); }} />
                    <Field label={tr('About')} size="s" value={typed.object_type} placeholder="party" onChange={(object_type) => { change({ object_type }); }} />
                    <Field label={tr('Its id')} size="s" value={typed.object_id} onChange={(object_id) => { change({ object_id }); }} />
                  </>
                ) : (
                  <>
                    <Field label={tr('From')} size="s" placeholder={tr('dd/mm/yyyy')} value={typed.from} invalid={dateArg(typed.from) === undefined} onChange={(from) => { change({ from }); }} />
                    <Field label={tr('To')} size="s" placeholder={tr('dd/mm/yyyy')} value={typed.to} invalid={dateArg(typed.to) === undefined} onChange={(to) => { change({ to }); }} />
                  </>
                )}
              </div>
              {on[open] ? <div className="pg-acts"><button type="button" className="j-out" onClick={() => { change(open === 'who' ? { user: '', action: '', object_type: '', object_id: '' } : { from: '', to: '' }); }}>{tr('Clear')}</button></div> : null}
            </Pop>
          ) : null}
        </div>
      </div>
      <section className="st-card ad-strip" aria-label={tr('Every action')} aria-busy={answer === undefined}>
        {bars.length && at ? <Bars bars={bars} at={at} onPick={(b) => { setPicked(b[0]); }} /> : strip ? <p className="pg-soft">{tr('Nothing matches.')}</p> : null}
        {strip?.before ? <button type="button" className="ad-turn" aria-label={tr('Older actions')} onClick={() => { setUpto(strip.before); setPicked(strip.before); }}><BackIcon /></button> : null}
        {strip?.after && upto !== null ? <button type="button" className="ad-turn next" aria-label={tr('Newer actions')} onClick={() => { setUpto(strip.after); setPicked(null); }}><ForwardIcon /></button> : null}
      </section>
      {at ? <Opened id={at[0]} books={session.role !== 'sysadmin'} /> : null}
    </>
  );
}

const [WIDE, TALL] = [1128, 152];

/** The strip: click it, drag along it, or use the arrows. */
function Bars({ bars, at, onPick }: { bars: Bar[]; at: Bar; onPick: (b: Bar) => void }) {
  const drag = useRef(false);
  const n = bars.indexOf(at);
  const { pitch, wide } = slots(bars.length, WIDE);
  const near = (e: React.PointerEvent<SVGSVGElement>) => {
    const box = e.currentTarget.getBoundingClientRect();
    const b = bars[barAt(((e.clientX - box.left) / box.width) * WIDE, bars.length, WIDE)];
    if (b && b !== at) onPick(b);
  };
  const go = (k: number) => { const b = bars[Math.min(bars.length - 1, Math.max(0, k))]; if (b) onPick(b); };
  const mark = Math.max(8.1, wide + 4);
  const x = n * pitch + wide / 2;
  return (
    <svg viewBox={`0 0 ${WIDE} ${TALL}`} preserveAspectRatio="none" tabIndex={0} role="slider" aria-label={tr('Actions, in their order')} aria-valuemin={1} aria-valuemax={bars.length} aria-valuenow={n + 1} aria-valuetext={tr`Row ${at[0]}, ${done(at[2])}`}
      onPointerDown={(e) => { drag.current = true; e.currentTarget.setPointerCapture(e.pointerId); near(e); }} onPointerMove={(e) => { if (drag.current) near(e); }} onPointerUp={() => { drag.current = false; }} onPointerCancel={() => { drag.current = false; }}
      onKeyDown={(e) => {
        const to = { ArrowLeft: n - 1, ArrowRight: n + 1, Home: 0, End: bars.length - 1, PageUp: n - 10, PageDown: n + 10 }[e.key];
        if (to !== undefined) { e.preventDefault(); go(to); }
      }}>
      {bars.map((b, i) => { const { tall, tone } = look(b); return <rect key={b[0]} className={tone} x={i * pitch} y={118 - tall} width={wide} height={tall} />; })}
      <rect className="mark" x={Math.min(WIDE - mark, Math.max(0, x - mark / 2))} y="2" width={mark} height="120" rx="3" />
      <path className="mark" d={`M${Math.min(WIDE - 1, Math.max(1, x))} 122V150`} />
    </svg>
  );
}

/** The two sides stay on the same field. */
function follow(other: HTMLElement | null, one: HTMLElement): void {
  if (other && other.scrollTop !== one.scrollTop) other.scrollTop = one.scrollTop;
}

function Opened({ id, books }: { id: number; books: boolean }) {
  const page = useRpc<{ rows: Row[] }>('core', 'audit_page', { filters: { id: String(id) } });
  const [last, setLast] = useState(page);
  if (page && page !== last) setLast(page);
  const r = (page ?? last)?.rows[0];
  const [was, is] = [useRef<HTMLDivElement>(null), useRef<HTMLDivElement>(null)];
  if (!r) return <section className="st-card ad-open" aria-busy={page === undefined}></section>;
  const list = moved(r.before, r.after);
  const place = !books || r.object_id === null ? null : r.object_type === 'entry' && /^\d+$/.test(r.object_id) ? { entry_id: r.object_id } : r.object_type === 'draft_entry' ? { draft_id: r.object_id } : null;
  const { day, time } = clock(r.at);
  const who = r.user ?? r.user_email;
  const side = (k: 'was' | 'is') => list.map((c) => <div key={c.field}><dt>{c.field}</dt><dd className={c[k].length > 26 ? 'long' : undefined}>{c[k] === '' ? tr('Nothing') : c[k]}</dd></div>);
  return (
    <section className="st-card ad-open" aria-label={tr`Row ${r.id}`} aria-busy={page === undefined}>
      <div className="ad-side before"><h2>{tr('Before')}</h2><div className="ad-fields" ref={was} tabIndex={list.length > 5 ? 0 : undefined} onScroll={(e) => { follow(is.current, e.currentTarget); }}><dl>{side('was')}</dl>{list.length ? null : <p>{r.category === 'refusal' ? tr('It was refused') : tr('No field changed')}</p>}</div></div>
      <div className="ad-between">
        <i className={r.category === 'refusal' ? 'ad-node bad' : 'ad-node'}><NotEqualsIcon size={30} /></i><b>{done(r.action)}</b>
        <span className="ad-by" aria-hidden="true">{who ? initials(who) : 'S'}</span><strong>{r.user ? firstName(r.user) : who ?? tr('The system')}</strong>
        <span data-mask>{tr`${day.slice(0, 5)} at ${time}`}</span><span className="pg-mono">{tr`Row ${r.id}`}</span>
        {r.reason ? <q>{r.reason}</q> : null}{place ? <Place args={place} /> : null}
      </div>
      <div className="ad-side after"><h2>{tr('After')}</h2><div className="ad-fields" ref={is} onScroll={(e) => { follow(was.current, e.currentTarget); }}><dl>{list.length ? side('is') : ([[tr('As'), words(r.role)], [tr('From#place'), r.ip], [tr('About'), words(r.object_type)], [tr('Its id'), r.object_id]] as const).map(([k, v]) => (v ? <div key={k}><dt>{k}</dt><dd className={v.length > 26 ? 'long' : undefined}>{v}</dd></div> : null))}</dl></div>
        {list.length ? <p className="ad-about">{[words(r.role), r.ip, [words(r.object_type), r.object_id].filter(Boolean).join(' ')].filter(Boolean).join(', ')}</p> : null}</div>
    </section>
  );
}
