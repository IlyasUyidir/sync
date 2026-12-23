import { Fragment, useState } from 'react';
import { Link, useLocation } from 'react-router';
import { useRpc } from '../api/useRpc';
import type { Doc, Stamp } from '../export/doc';
import { ExportButtons } from '../export/ExportButtons';
import { formatStamp, type IsoDate } from '../format';
import { Header } from '../header/Header';
import { dateArg } from '../journal/JournalList';
import type { At } from '../journal/JournalScreen';
import { Card, Field, Mark } from '../page/parts';
import { everyRow, useFilters, useLog } from '../page/useLog';
import type { Session } from '../session/session';
import { words } from './words';

type Side = Record<string, unknown> | null;
type Row = {
  id: number | string; at: string; user: string | null; user_email: string | null; role: string | null; ip: string | null; category: string; action: string; object_type: string | null; object_id: string | null;
  reason: string | null; before: Side; after: Side;
};

const CATEGORIES = ['admin', 'draft', 'export', 'ledger', 'period', 'plugin', 'referential', 'refusal', 'rule', 'security'];
/** What a value was, as text: null is nothing, an object its JSON. */
const say = (v: unknown): string => (v === null || v === undefined ? '' : typeof v === 'object' ? JSON.stringify(v) : String(v));

/** F1.19: field by field, those that changed; of a new or removed row, those that hold something. */
export function changes(before: Side, after: Side): { field: string; was: string; is: string }[] {
  const keys = [...new Set([...Object.keys(before ?? {}), ...Object.keys(after ?? {})])];
  return keys.map((field) => ({ field, was: say(before?.[field]), is: say(after?.[field]) })).filter((c) => c.was !== c.is);
}

/** F1.28: where the Journal shows it. */
function Place({ args }: { args: { draft_id: string } | { entry_id: string } }) {
  const place = useRpc<{ row: string; date: IsoDate; ref: string | null } | null>('core', 'entry_place', args);
  return place ? <Link className="pg-link" to="/journal" state={{ row: place.row, date: place.date } satisfies At}>{`Open ${place.ref ?? 'it'} in the Journal`}</Link> : null;
}

/** F1.19, F1.27: what was done, by whom, and what it changed. The administrator sees the `security` and `admin` rows only. */
export function AuditScreen({ session }: { session: Session }) {
  const at = useLocation().state as { id?: string } | null;
  const { typed, set, filters } = useFilters({ user: '', category: '', action: '', object_type: '', object_id: '', from: '', to: '', id: at?.id ?? '' });
  const { rows, more, fetching } = useLog<Row>('audit_page', filters);
  const [open, setOpen] = useState<Row['id'] | null>(null);
  const read = async (s: Stamp): Promise<Doc> => {
    const all = await everyRow<Row>('audit_page', { ...filters, until: s.generated_at });
    return { title: 'Audit extract', subtitle: Object.entries(filters).map(([k, v]) => `${words(k)}: ${say(v)}`).join(', '), tables: [{ name: 'Audit extract',
      columns: [{ title: 'No.', kind: 'count', share: 0.8 }, { title: 'Time', kind: 'text', share: 1.7 }, { title: 'Who', kind: 'text', share: 2 }, { title: 'Action', kind: 'text', share: 2 }, { title: 'About', kind: 'text', share: 2.6 },
        { title: 'Reason', kind: 'text', share: 2 }, { title: 'Changes', kind: 'text', share: 5 }],
      rows: all.map((r) => ({ cells: [String(r.id), formatStamp(r.at), r.user ?? r.user_email, words(r.action), [words(r.object_type), r.object_id].filter(Boolean).join(' '), r.reason,
        changes(r.before, r.after).map((c) => `${c.field}: ${c.was === '' ? '' : `${c.was} → `}${c.is === '' ? 'nothing' : c.is}`).join('; ')] })) }] };
  };
  const span = Object.fromEntries((['from', 'to'] as const).flatMap((k) => (typeof filters[k] === 'string' ? [[`date_${k}`, filters[k]]] : [])));
  const mine = session.role === 'sysadmin' ? ['admin', 'security'] : CATEGORIES;
  return (
    <>
      <Header title="Audit" headline="" />
      <div className="pg-bar">
        <Field label="Who" type="search" value={typed.user} onChange={(user) => { set({ user }); }} />
        <Field label="Kind" size="s" value={typed.category} options={[{ value: '', label: 'Every kind' }, ...mine.map((value) => ({ value, label: words(value) }))]} onChange={(category) => { set({ category }); }} />
        <Field label="Action" value={typed.action} placeholder="validate" onChange={(action) => { set({ action }); }} />
        <Field label="About" size="s" value={typed.object_type} placeholder="party" onChange={(object_type) => { set({ object_type }); }} />
        <Field label="Its id" size="s" value={typed.object_id} onChange={(object_id) => { set({ object_id }); }} />
        <Field label="From" size="s" placeholder="dd/mm/yyyy" value={typed.from} invalid={dateArg(typed.from) === undefined} onChange={(from) => { set({ from }); }} />
        <Field label="To" size="s" placeholder="dd/mm/yyyy" value={typed.to} invalid={dateArg(typed.to) === undefined} onChange={(to) => { set({ to }); }} />
        {/* F11.21 */}
        {session.role === 'auditor' ? <ExportButtons files={[{ label: 'Audit extract', kind: 'audit_extract', params: { ...span, filters }, exts: ['pdf', 'xlsx'], read }]} /> : null}
      </div>
      {typed.id ? <div className="pg-bar"><button type="button" className="j-out" onClick={() => { set({ id: '' }); }}>{`Only row ${typed.id}: show every row`}</button></div> : null}
      <div className="pg">
        <Card label="Audit log">
          <div className="pg-scroll"><table className="pg-t" aria-busy={fetching}>
            <thead><tr><th scope="col">Time</th><th scope="col">Action</th><th scope="col">Who</th><th scope="col">About</th><th scope="col">Reason</th></tr></thead>
            <tbody>{rows.map((r) => {
              const on = open === r.id;
              return (
                <Fragment key={r.id}>
                  <tr className={on ? 'on' : undefined}><td className="nw"><span data-mask>{formatStamp(r.at)}</span></td>
                    <td><button type="button" className="pg-open" aria-expanded={on} onClick={() => { setOpen(on ? null : r.id); }}>{words(r.action)}</button><small>{words(r.category)}</small></td>
                    <td>{r.user ?? r.user_email ?? 'The system'}</td><td>{words(r.object_type)}<small className="pg-mono">{r.object_id}</small></td><td>{r.reason}</td></tr>
                  {on ? <tr className="on"><td colSpan={5}><Detail r={r} books={session.role !== 'sysadmin'} /></td></tr> : null}
                </Fragment>
              );
            })}</tbody>
          </table></div>
          {rows.length === 0 && !fetching ? <p className="pg-soft">Nothing matches.</p> : null}
          {more ? <div className="pg-more"><button type="button" className="j-out" onClick={more}>Show older ones</button></div> : null}
        </Card>
      </div>
    </>
  );
}

function Detail({ r, books }: { r: Row; books: boolean }) {
  const list = changes(r.before, r.after);
  const place = !books || r.object_id === null ? null : r.object_type === 'entry' && /^\d+$/.test(r.object_id) ? { entry_id: r.object_id } : r.object_type === 'draft_entry' ? { draft_id: r.object_id } : null;
  return (
    <div className="pg-detail">
      <p className="pg-soft">{[`Row ${r.id}`, r.role ? words(r.role) : null, r.ip].filter(Boolean).join(', ')} {place ? <Place args={place} /> : null}</p>
      {list.length ? (
        <table className="pg-t"><thead><tr><th scope="col">Field</th><th scope="col">Before</th><th scope="col">After</th></tr></thead>
          <tbody>{list.map((c) => <tr key={c.field}><td>{words(c.field)}</td><td className="pg-mono">{c.was}</td><td className="pg-mono">{c.is}</td></tr>)}</tbody></table>
      ) : <p>{r.category === 'refusal' ? <Mark tone="warn">Nothing was changed</Mark> : 'It changed no field.'}</p>}
    </div>
  );
}
