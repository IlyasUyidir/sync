import { useEffect, useState } from 'react';
import { rpc, uuidOf } from '../api/client';
import { useRpc } from '../api/useRpc';
import type { Doc } from '../export/doc';
import { useExport } from '../export/exportFile';
import { formatAmount, plural, type Amount } from '../format';
import { useHand } from '../hand';
import { keep } from '../kept';
import { changedIn, rebased, useRun } from '../page/parts';
import type { Session } from '../session/session';
import { useKept } from './core';
import { Line, Round } from '../page/stage';
import { Bar, Changes, Save, useHeadline, Why } from './frame';
import { inWords, msg, tr } from '../lang';

type Text = 'name' | 'ice' | 'if_number' | 'rc_number' | 'address' | 'city' | 'contact_name' | 'email' | 'phone' | 'sector_decree_ref';
type Party = Record<Exclude<Text, 'name'>, string | null> & { id: string; name: string; kind: 'customer' | 'supplier' | 'both'; is_professional: boolean; payment_terms_days: number; active: boolean };
type Typed = Record<Text, string> & { kind: string; days: string };
type Side = 'customer' | 'supplier';

const KINDS = [{ value: 'customer', label: msg('Customer') }, { value: 'supplier', label: msg('Supplier') }, { value: 'both', label: msg('Both') }];
const kindOf = (k: string) => KINDS.find((x) => x.value === k)?.label ?? k;
const TEXTS: Text[] = ['name', 'ice', 'if_number', 'rc_number', 'address', 'city', 'contact_name', 'email', 'phone', 'sector_decree_ref'];
const typedOf = (p: Party | null): Typed => ({ ...Object.fromEntries(TEXTS.map((k) => [k, p?.[k] ?? ''])) as Record<Text, string>, kind: p?.kind ?? 'customer', days: String(p?.payment_terms_days ?? 60) });
/** What is typed on a card, by the party it is of, with what was read when it was typed. */
const started = keep<{ typed: Typed; over: Party | null }>();
const SAVE = 'party-save';
const ACTIVE = 'party-active';
const digits = (s: string) => s.replace(/\s/g, '');
// past two rows the dashed card goes first, so a long list never hides it
const FEW = 5;

/** What is typed in a search, once typing pauses. */
export function useSettled(text: string): string {
  const [sent, setSent] = useState(text);
  useEffect(() => { const t = setTimeout(() => { setSent(text); }, 250); return () => { clearTimeout(t); }; }, [text]);
  return sent;
}

type New = { kind: Side; name: string; then?: (id: string, name: string) => void };

/** F1.14, C4: a card for each customer and supplier, on the side the money goes; the one picked is read and corrected below. */
export function Parties({ session }: { session: Session }) {
  const [search, setSearch] = useState('');
  const [all, setAll] = useState(false);
  const found = useRpc<{ count: number; rows: Party[] }>('core', 'party_list', { search: useSettled(search), all_of_them: all });
  const list = useKept(found);
  const [picked, setPicked] = useState<string | null>(null);
  // kept while another search hides it
  const [party, setParty] = useState<Party | null>(null);
  const [adding, setAdding] = useState<New | null>(null);
  useHand('party', (h) => { setSearch(h.name); setAll(true); setPicked(h.id); setAdding(null); });
  useHand('new-party', (h) => { setAdding(h); });
  const rows = list?.rows ?? [];
  const sides = { customer: rows.filter((p) => p.kind !== 'supplier'), supplier: rows.filter((p) => p.kind !== 'customer') };
  const fresh = picked === null ? sides.customer[0] ?? sides.supplier[0] : rows.find((p) => p.id === picked);
  if (fresh && fresh !== party) setParty(fresh);
  useHeadline(list ? (search.trim() === '' ? plural(list.count, 'card', 'cards') : tr`${list.count} found`) : '');
  const pick = (p: Party) => { setPicked(p.id); setParty(p); setAdding(null); };
  const side = (of: Side) => {
    const add = <button key="new" type="button" className="st-new" aria-pressed={adding?.kind === of} onClick={() => { setAdding({ kind: of, name: '' }); }}>{of === 'customer' ? tr('New customer') : tr('New supplier')}</button>;
    const cards = sides[of].map((p) => (
      <button key={p.id} type="button" className={`st-party${p.active ? '' : ' off'}`} aria-pressed={adding === null && p.id === party?.id} onClick={() => { pick(p); }}>
        <b title={p.name}>{p.name}</b><span>{p.active ? p.city ?? '\u00a0' : tr('Inactive')}</span>
        {/* C4.6: a supplier with none gives no deduction */}
        <span className="st-party-foot">{p.ice ? <span className="pg-mono">{p.ice}</span> : <span className={of === 'supplier' ? 'wrong' : undefined}>{tr('No ICE')}</span>}<small>{tr`${p.payment_terms_days} days`}</small></span>
      </button>
    ));
    return <div className="st-cards">{cards.length > FEW ? [add, ...cards] : [...cards, add]}</div>;
  };
  return (
    <>
      <Bar><div className="st-line st-search"><div className="st-write"><input type="search" aria-label={tr('Name, city or ICE')} placeholder={tr('Name, city or ICE')} value={search} onChange={(e) => { setSearch(e.target.value); }} /></div></div></Bar>
      <Changes types={['party']} id={adding ? null : party?.id ?? null} />
      <section className="st-card st-parties" aria-label={tr('Customers and suppliers')} aria-busy={found === undefined}>
        <h2>{tr('They pay you')}</h2>
        <h2 className="right">{tr('You pay them')}<label><input type="checkbox" checked={all} onChange={(e) => { setAll(e.target.checked); }} />{tr('Inactive too')}</label></h2>
        {side('customer')}
        <div className="st-spine" aria-hidden="true"><span>{sides.customer.length}</span><span>{sides.supplier.length}</span></div>
        {side('supplier')}
        {list && list.count > rows.length ? <p className="st-rest">{tr`The first ${rows.length} of ${list.count}: search for the others.`}</p> : null}
      </section>
      {adding ? <One key={`new-${adding.kind}-${adding.name}`} p={null} asked={adding} session={session} onDone={(id, name) => { setAdding(null); if (id !== undefined) { setPicked(id); adding.then?.(id, name ?? ''); } }} />
        : party ? <One key={party.id} p={party} asked={null} session={session} onDone={null} /> : null}
    </>
  );
}

function One({ p, asked, session, onDone }: { p: Party | null; asked: New | null; session: Session; onDone: ((id?: string, name?: string) => void) | null }) {
  const { busy, run, refused } = useRun([SAVE, ACTIVE]);
  const sides = useRpc<{ they_owe: Amount; you_owe: Amount }>('core', 'party_sides', p ? { party_id: p.id } : null);
  // what is typed stays over what is read again
  const key = p?.id ?? `new ${asked?.kind ?? ''}`;
  const was = started.use().get(key);
  const [t, setT] = useState((): Typed => ({ ...(was ? rebased(was.typed, typedOf(was.over), typedOf(p)) : typedOf(p)), ...(asked ? { kind: asked.kind, ...(asked.name || !was ? { name: asked.name } : {}) } : {}) }));
  const [read, setRead] = useState(p);
  if (p !== read) { setRead(p); setT(rebased(t, typedOf(read), typedOf(p))); }
  const set = (more: Partial<Typed>) => {
    const typed = { ...t, ...more };
    setT(typed);
    if (changedIn(typed, typedOf(p)).some((k) => p !== null || k !== 'kind')) started.change(key, () => ({ typed, over: p }), { typed, over: p }); else started.drop(key);
  };
  const ice = digits(t.ice);
  const short = ice !== '' && !/^\d{15}$/.test(ice);
  const days = Number(t.days);
  const long = days > 120;
  const badDays = !/^\d{1,3}$/.test(t.days.trim()) || days > 180;
  const text = (k: Text, label: string) => <Line label={label} value={t[k]} onChange={(v) => { set({ [k]: v }); }} />;
  // C4.13: a field left as it was read is not sent: a colleague may have changed it since
  const clean = { ...Object.fromEntries(Object.entries(t).map(([k, v]) => [k, v.trim()])) as Typed, ice };
  const changed = changedIn(clean, typedOf(p));
  const party = Object.fromEntries((p ? changed : Object.keys(clean) as (keyof Typed)[]).map((k) => (k === 'days' ? ['payment_terms_days', clean.days] : [k, clean[k] || null])));
  const ready = t.name.trim() !== '' && !short && !badDays && (p === null || changed.length > 0);
  const title = p?.name ?? (asked?.kind === 'supplier' ? tr('New supplier') : tr('New customer'));
  return (
    <form id="party" className="st-card st-one" aria-label={title} onSubmit={(e) => {
      e.preventDefault();
      if (!ready || busy) return;
      let made = '';
      run(SAVE, [async () => { if (p) await rpc('core', 'party_update', { id: p.id, party }); else made = uuidOf(await rpc<unknown>('core', 'party_create', { party }), 'party_create'); }], () => { started.drop(key); if (made) onDone?.(made, t.name.trim()); });
    }}>
      <Save form="party" busy={busy} ready={ready}>{p ? tr('Save') : tr('Add')}</Save>
      <Why refused={refused(SAVE) ?? refused(ACTIVE)} />
      <div className="st-one-id">
        <Line label={tr('Name')} hidden look={`name${t.name.length > 26 ? ' longer' : t.name.length > 15 ? ' long' : ''}`} value={t.name} placeholder={title} autoFocus={p === null} onChange={(name) => { set({ name }); }} />
        {sides ? <div className="st-owed"><span title={tr('They owe you')}>{formatAmount(sides.they_owe)}</span><Round even={String(sides.they_owe) === String(sides.you_owe)} look="s" /><span title={tr('You owe them')}>{formatAmount(sides.you_owe)}</span></div> : p ? <div className="st-owed">&nbsp;</div> : null}
      </div>
      <div className="st-one-lines">
        {text('address', tr('Address'))}{text('city', tr('City'))}
        <Line label="ICE" value={t.ice} invalid={short} hint={short ? tr`${ice.length} of 15 digits` : undefined} onChange={(v) => { set({ ice: v }); }} />
        <Line label={tr('Pays after')} numeric look="days" after={tr('days')} value={t.days} invalid={badDays} hint={badDays ? tr('0 to 180') : undefined} onChange={(v) => { set({ days: v }); }} />
        <Line label={tr('They are')} value={t.kind} options={inWords(KINDS)} onChange={(kind) => { set({ kind }); }} />
        {text('contact_name', tr('Contact'))}{text('email', tr('Email'))}{text('phone', tr('Phone'))}{text('if_number', 'IF')}{text('rc_number', 'RC')}
        {/* C4.7 */}
        {long || t.sector_decree_ref ? <Line label={tr('Sector decree')} look="whole" value={t.sector_decree_ref} hint={long ? tr('Over 120 days, a sector decree allows it') : undefined} onChange={(v) => { set({ sector_decree_ref: v }); }} /> : null}
      </div>
      <div className="st-one-acts">
        {p ? (
          <>
            <button type="button" className="st-o" disabled={busy} onClick={() => { run(ACTIVE, [() => rpc('core', 'party_update', { id: p.id, party: { active: !p.active } })]); }}>{p.active ? tr('Set inactive') : tr('Set active')}</button>
            {/* F11.21 */}
            {session.role === 'finance_manager' ? <DataSheet p={p} /> : null}
          </>
        ) : <button type="button" className="st-o" onClick={() => { started.drop(key); onDone?.(); }}>{tr('Cancel')}</button>}
      </div>
    </form>
  );
}

function DataSheet({ p }: { p: Party }) {
  const { busy, refused, run } = useExport();
  return (
    <>
      <Why refused={refused} />
      <button type="button" className="st-o" disabled={busy !== null} onClick={() => { run({ label: tr('What we hold on them'), kind: 'party_data', params: { party_id: p.id }, exts: ['pdf'], of: p.name.normalize('NFD').replace(/[^\w-]+/g, '-'), read: () => Promise.resolve(sheetOf(p)) }, 'pdf'); }}>{busy === null ? tr('Data sheet') : tr('Making it')}</button>
    </>
  );
}

/** F11.21: what is held on one party (law 09-08). */
function sheetOf(p: Party): Doc {
  const rows: [string, string | null][] = [[tr('Name'), p.name], [tr('Kind'), kindOf(p.kind)], [tr('Professional'), p.is_professional ? tr('Yes') : tr('No')], ['ICE', p.ice], ['IF', p.if_number], ['RC', p.rc_number], [tr('Address'), p.address], [tr('City'), p.city],
    [tr('Contact'), p.contact_name], [tr('Email'), p.email], [tr('Phone'), p.phone], [tr('Pays after'), tr`${p.payment_terms_days} days`], [tr('Sector decree'), p.sector_decree_ref], [tr('Active'), p.active ? tr('Yes') : tr('No')]];
  return { title: tr('Data held on a customer or supplier'), subtitle: p.name, tables: [{ name: tr('Data'), columns: [{ title: tr('Field'), kind: 'text', share: 1 }, { title: tr('Value'), kind: 'text', share: 3 }], rows: rows.map((cells) => ({ cells })) }] };
}
