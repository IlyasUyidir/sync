import { useEffect, useState } from 'react';
import { rpc, uuidOf } from '../api/client';
import { useRpc } from '../api/useRpc';
import type { Doc } from '../export/doc';
import { ExportButtons } from '../export/ExportButtons';
import { useHand } from '../hand';
import { Card, changedIn, Check, Field, Form, Mark, rebased, useRun } from '../page/parts';
import type { Session } from '../session/session';
import { History } from './SettingsScreen';

type Text = 'name' | 'ice' | 'if_number' | 'rc_number' | 'address' | 'city' | 'contact_name' | 'email' | 'phone' | 'sector_decree_ref';
type Party = Record<Exclude<Text, 'name'>, string | null> & { id: string; name: string; kind: 'customer' | 'supplier' | 'both'; is_professional: boolean; payment_terms_days: number; active: boolean };
type Typed = Record<Text, string> & { kind: string; days: string };

const KINDS = [{ value: 'customer', label: 'Customer' }, { value: 'supplier', label: 'Supplier' }, { value: 'both', label: 'Both' }];
const kindOf = (k: string) => KINDS.find((x) => x.value === k)?.label ?? k;
const TEXTS: Text[] = ['name', 'ice', 'if_number', 'rc_number', 'address', 'city', 'contact_name', 'email', 'phone', 'sector_decree_ref'];
const typedOf = (p: Party | null): Typed => ({ ...Object.fromEntries(TEXTS.map((k) => [k, p?.[k] ?? ''])) as Record<Text, string>, kind: p?.kind ?? 'customer', days: String(p?.payment_terms_days ?? 60) });
const SAVE = 'party-save';
const ACTIVE = 'party-active';
const digits = (s: string) => s.replace(/\s/g, '');

/** What is typed in a search, once typing pauses. */
export function useSettled(text: string): string {
  const [sent, setSent] = useState(text);
  useEffect(() => { const t = setTimeout(() => { setSent(text); }, 250); return () => { clearTimeout(t); }; }, [text]);
  return sent;
}

/** F1.14, C4: customers and suppliers: who they are, how they pay, and what was changed. */
export function Parties({ session }: { session: Session }) {
  const [search, setSearch] = useState('');
  const [all, setAll] = useState(false);
  const found = useRpc<{ count: number; rows: Party[] }>('core', 'party_list', { search: useSettled(search), all_of_them: all });
  const [last, setLast] = useState(found);
  if (found && found !== last) setLast(found);
  const list = found ?? last;
  const [picked, setPicked] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  // kept while another search hides it
  const [party, setParty] = useState<Party | null>(null);
  const [asked, setAsked] = useState<{ kind: 'customer' | 'supplier'; name: string; then: (id: string, name: string) => void } | null>(null);
  useHand('party', (h) => { setSearch(h.name); setAll(true); setPicked(h.id); setAdding(false); });
  useHand('new-party', (h) => { setAsked(h); setAdding(true); setPicked(null); setParty(null); });
  const fresh = list?.rows.find((p) => p.id === picked);
  if (fresh && fresh !== party) setParty(fresh);
  return (
    <div className="pg pg-two">
      <Card label="Customers and suppliers" title="Customers and suppliers" side={<button type="button" className="j-outv" onClick={() => { setAdding(true); setPicked(null); setParty(null); }}>New one</button>}>
        <div className="pg-fields"><Field label="Search" type="search" size="w" value={search} placeholder="Name, city or ICE" onChange={setSearch} /><Check label="Inactive too" checked={all} onChange={setAll} /></div>
        <div className="pg-scroll"><table className="pg-t" aria-busy={found === undefined}>
          <thead><tr><th scope="col">Name</th><th scope="col">ICE</th><th scope="col" className="r">Pays after</th></tr></thead>
          <tbody>{(list?.rows ?? []).map((p) => (
            <tr key={p.id} className={p.id === picked ? 'on' : p.active ? undefined : 'off'}>
              <td><button type="button" className="pg-open" aria-pressed={p.id === picked} onClick={() => { setPicked(p.id); setAdding(false); }}>{p.name}</button>{p.active ? null : <> <Mark>Inactive</Mark></>}<small>{[kindOf(p.kind), p.city].filter(Boolean).join(', ')}</small></td>
              {/* C4.6 */}
              <td>{p.ice ? <span className="pg-mono">{p.ice}</span> : <Mark tone={p.kind === 'customer' ? 'plain' : 'warn'}>No ICE</Mark>}</td><td className="r">{`${p.payment_terms_days} days`}</td>
            </tr>
          ))}</tbody>
        </table></div>
        {list && list.count > list.rows.length ? <p className="pg-soft">{`The first ${list.rows.length} of ${list.count}: search for the others.`}</p> : null}
        {list?.count === 0 ? <p className="pg-soft">Nobody by that name.</p> : null}
      </Card>
      <div className="pg-side">
        {adding ? <One key={`new${asked?.name ?? ''}`} p={null} asked={asked} session={session} onDone={(id, name) => { setAdding(false); setAsked(null); if (id !== undefined) asked?.then(id, name ?? ''); }} /> : party ? <One key={party.id} p={party} asked={null} session={session} onDone={null} /> : <Card label="A party" title="Pick one"><p className="pg-soft">Its details show here, to read and to correct.</p></Card>}
        {party && !adding ? <History types={['party']} id={party.id} /> : null}
      </div>
    </div>
  );
}

function One({ p, asked, session, onDone }: { p: Party | null; asked: { kind: string; name: string } | null; session: Session; onDone: ((id?: string, name?: string) => void) | null }) {
  const { busy, run, refused } = useRun([SAVE, ACTIVE]);
  // what is typed stays over what is read again
  const [t, setT] = useState(() => ({ ...typedOf(p), ...(asked ? { kind: asked.kind, name: asked.name } : {}) }));
  const [read, setRead] = useState(p);
  if (p !== read) { setRead(p); setT(rebased(t, typedOf(read), typedOf(p))); }
  const set = (more: Partial<Typed>) => { setT((x) => ({ ...x, ...more })); };
  const ice = digits(t.ice);
  const short = ice !== '' && !/^\d{15}$/.test(ice);
  const days = Number(t.days);
  const long = days > 120;
  const badDays = !/^\d{1,3}$/.test(t.days.trim()) || days > 180;
  const text = (k: Text, label: string, size: 's' | 'm' | 'w' = 'm') => <Field label={label} size={size} value={t[k]} onChange={(v) => { set({ [k]: v }); }} />;
  // C4.13: a field left as it was read is not sent: a colleague may have changed it since
  const clean = { ...Object.fromEntries(Object.entries(t).map(([k, v]) => [k, v.trim()])) as Typed, ice };
  const changed = changedIn(clean, typedOf(p));
  const party = Object.fromEntries((p ? changed : Object.keys(clean) as (keyof Typed)[]).map((k) => (k === 'days' ? ['payment_terms_days', clean.days] : [k, clean[k] || null])));
  const same = p !== null && changed.length === 0;
  const title = p?.name ?? 'New customer or supplier';
  return (
    <Card label={title} title={title} side={p ? (
      <div className="pg-side-acts">
        {/* F11.21 */}
        {session.role === 'finance_manager' ? <ExportButtons files={[{ label: 'What we hold on them', kind: 'party_data', params: { party_id: p.id }, exts: ['pdf'], of: p.name.normalize('NFD').replace(/[^\w-]+/g, '-'), read: () => Promise.resolve(sheetOf(p)) }]} /> : null}
        <button type="button" className="j-out" disabled={busy} onClick={() => { run(ACTIVE, [() => rpc('core', 'party_update', { id: p.id, party: { active: !p.active } })]); }}>{p.active ? 'Set inactive' : 'Set active'}</button>
      </div>
    ) : undefined}>
      {(() => { const r = refused(ACTIVE); return r ? <p className="refusal" role="alert">{r.sentence}<small>{r.code}</small></p> : null; })()}
      <Form label={title} submit={p ? 'Save the changes' : 'Add them'} busy={busy} ready={t.name.trim() !== '' && !short && !badDays && !same} refused={refused(SAVE)} {...(onDone ? { onCancel: () => { onDone(); } } : {})}
        onSubmit={() => {
          let made = '';
          run(SAVE, [async () => { if (p) await rpc('core', 'party_update', { id: p.id, party }); else made = uuidOf(await rpc<unknown>('core', 'party_create', { party }), 'party_create'); }], () => { if (made) onDone?.(made, t.name.trim()); });
        }}>
        {text('name', 'Name', 'w')}
        <Field label="They are" size="s" value={t.kind} options={KINDS} onChange={(kind) => { set({ kind }); }} />
        <Field label="ICE" size="w" value={t.ice} invalid={short} hint={ice === '' ? (t.kind === 'customer' ? 'None: a person, not a company' : 'None: the TVA they bill is not deducted') : `${ice.length} of 15 digits`} onChange={(v) => { set({ ice: v }); }} />
        {text('if_number', 'IF', 's')}{text('rc_number', 'RC', 's')}
        {text('address', 'Address', 'w')}{text('city', 'City', 's')}
        {text('contact_name', 'Contact', 'm')}{text('phone', 'Phone', 's')}{text('email', 'Email', 'w')}
        <Field label="Pays after (days)" size="s" numeric value={t.days} invalid={badDays} hint={badDays ? '0 to 180' : undefined} onChange={(v) => { set({ days: v }); }} />
        {/* C4.7 */}
        {long || t.sector_decree_ref ? <Field label="Sector decree" value={t.sector_decree_ref} hint={long ? 'Over 120 days, a sector decree allows it' : undefined} onChange={(v) => { set({ sector_decree_ref: v }); }} /> : null}
      </Form>
    </Card>
  );
}

/** F11.21: what is held on one party (law 09-08). */
function sheetOf(p: Party): Doc {
  const rows: [string, string | null][] = [['Name', p.name], ['Kind', kindOf(p.kind)], ['Professional', p.is_professional ? 'Yes' : 'No'], ['ICE', p.ice], ['IF', p.if_number], ['RC', p.rc_number], ['Address', p.address], ['City', p.city],
    ['Contact', p.contact_name], ['Email', p.email], ['Phone', p.phone], ['Pays after', `${p.payment_terms_days} days`], ['Sector decree', p.sector_decree_ref], ['Active', p.active ? 'Yes' : 'No']];
  return { title: 'Data held on a customer or supplier', subtitle: p.name, tables: [{ name: 'Data', columns: [{ title: 'Field', kind: 'text', share: 1 }, { title: 'Value', kind: 'text', share: 3 }], rows: rows.map((cells) => ({ cells })) }] };
}
