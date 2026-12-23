import type { Doc, Stamp } from '../export/doc';
import { ExportButtons } from '../export/ExportButtons';
import { formatStamp } from '../format';
import { Header } from '../header/Header';
import { dateArg } from '../journal/JournalList';
import { Card, Check, Field, Mark } from '../page/parts';
import { everyRow, useFilters, useLog } from '../page/useLog';
import { EVENTS, words } from './words';

type Event = {
  key: string; at: string; category: string; event: string; user_email: string | null; user: string | null; role: string | null; ip: string | null; object_type: string | null; object_id: string | null;
  detail: string | null; suspicious: boolean;
};
const named = (e: Event) => EVENTS[e.event] ?? words(e.event);

/** F1.18, F1.26: sign-ins and what administrators did, newest first, the suspicious ones flagged (C2.9). */
export function SecurityScreen() {
  const { typed, set, filters } = useFilters({ email: '', ip: '', event: '', from: '', to: '', suspicious: false as boolean });
  const { rows, more, fetching } = useLog<Event>('security_page', filters);
  const read = async (s: Stamp): Promise<Doc> => {
    const all = await everyRow<Event>('security_page', { ...filters, until: s.generated_at });
    return { title: 'Security log', subtitle: '', tables: [{ name: 'Security log',
      columns: [{ title: 'Time', kind: 'text', share: 2 }, { title: 'Event', kind: 'text', share: 3 }, { title: 'Email', kind: 'text', share: 3 }, { title: 'Role', kind: 'text', share: 1.6 }, { title: 'Address', kind: 'text', share: 2 },
        { title: 'Suspicious', kind: 'text', share: 1.2 }, { title: 'About', kind: 'text', share: 3 }, { title: 'Detail', kind: 'text', share: 4 }],
      rows: all.map((e) => ({ cells: [formatStamp(e.at), named(e), e.user_email, e.role, e.ip, e.suspicious ? 'yes' : '', [e.object_type, e.object_id].filter(Boolean).join(' '), e.detail] })) }] };
  };
  const span = Object.fromEntries((['from', 'to'] as const).flatMap((k) => (typeof filters[k] === 'string' ? [[`date_${k}`, filters[k]]] : [])));
  return (
    <>
      <Header title="Security" headline="" />
      <div className="pg-bar">
        <Field label="Email" type="search" value={typed.email} onChange={(email) => { set({ email }); }} />
        <Field label="Address" size="s" value={typed.ip} onChange={(ip) => { set({ ip }); }} />
        <Field label="Event" value={typed.event} options={[{ value: '', label: 'Every event' }, ...Object.entries(EVENTS).map(([value, label]) => ({ value: value.replaceAll('_', ' '), label }))]} onChange={(event) => { set({ event }); }} />
        <Field label="From" size="s" placeholder="dd/mm/yyyy" value={typed.from} invalid={dateArg(typed.from) === undefined} onChange={(from) => { set({ from }); }} />
        <Field label="To" size="s" placeholder="dd/mm/yyyy" value={typed.to} invalid={dateArg(typed.to) === undefined} onChange={(to) => { set({ to }); }} />
        <Check label="Suspicious only" checked={typed.suspicious} onChange={(suspicious) => { set({ suspicious }); }} />
        <ExportButtons files={[{ label: 'Security log', kind: 'security_log', params: { ...span, filters }, exts: ['xlsx'], read }]} />
      </div>
      <div className="pg">
        <Card label="Security log">
          <div className="pg-scroll"><table className="pg-t" aria-busy={fetching}>
            <thead><tr><th scope="col">Time</th><th scope="col">Event</th><th scope="col">Who</th><th scope="col">Address</th><th scope="col">Detail</th></tr></thead>
            <tbody>{rows.map((e) => (
              <tr key={e.key}><td className="nw"><span data-mask>{formatStamp(e.at)}</span></td><td>{named(e)}{e.suspicious ? <> <Mark tone="warn">Suspicious</Mark></> : null}</td>
                <td>{e.user ?? e.user_email ?? (e.category === 'admin' ? 'The system' : 'Unknown')}{e.user ? <small>{e.user_email}</small> : null}</td><td className="pg-mono nw">{e.ip}</td><td>{e.detail}</td></tr>
            ))}</tbody>
          </table></div>
          {rows.length === 0 && !fetching ? <p className="pg-soft">Nothing matches.</p> : null}
          {more ? <div className="pg-more"><button type="button" className="j-out" onClick={more}>Show older ones</button></div> : null}
        </Card>
      </div>
    </>
  );
}
