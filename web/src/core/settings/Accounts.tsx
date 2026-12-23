import { useState } from 'react';
import { rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import { Card, Field, Form, Mark, useRun } from '../page/parts';
import { History } from './SettingsScreen';

type Account = { number: string; label: string; parent: string | null; active: boolean; needs_party: boolean; postable: boolean };
const ADD = 'account-add';
const SAVE = 'account-save';
const ACTIVE = 'account-active';
const plain = (s: string) => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
const MOST = 100;

/** F1.14, C3: the chart of accounts, searched; a sub-account added under one, a name corrected. */
export function Accounts() {
  const list = useRpc<Account[]>('core', 'account_list');
  const [last, setLast] = useState(list);
  if (list && list !== last) setLast(list);
  const all = list ?? last ?? [];
  const [search, setSearch] = useState('');
  const [picked, setPicked] = useState<string | null>(null);
  const [number, setNumber] = useState('');
  const [label, setLabel] = useState('');
  const { busy, run, refused } = useRun([ADD, SAVE, ACTIVE]);
  const t = plain(search.trim());
  const rows = all.filter((a) => t === '' || a.number.startsWith(t) || plain(a.label).includes(t));
  const a = all.find((x) => x.number === picked);
  const pick = (x: Account) => { setPicked(x.number); setNumber(x.number); setLabel(x.label); };
  // C3.5: where it would go
  const above = all.filter((x) => number !== x.number && number.startsWith(x.number)).at(-1);
  const isNew = a === undefined || number !== a.number;
  return (
    <div className="pg pg-two">
      <Card label="Accounts" title="Accounts">
        <div className="pg-fields"><Field label="Search" type="search" size="w" value={search} placeholder="Number or name" onChange={setSearch} /></div>
        <div className="pg-scroll"><table className="pg-t" aria-busy={list === undefined}><tbody>{rows.slice(0, MOST).map((x) => (
          <tr key={x.number} className={x.number === picked ? 'on' : x.active ? undefined : 'off'}>
            <td><button type="button" className="pg-open" aria-pressed={x.number === picked} onClick={() => { pick(x); }}>{x.number}</button></td><td>{x.label}</td>
            <td>{x.active ? (x.postable ? null : <Mark>Has sub-accounts</Mark>) : <Mark>Inactive</Mark>}</td></tr>
        ))}</tbody></table></div>
        {rows.length > MOST ? <p className="pg-soft">{`The first ${MOST} of ${rows.length}: search for the others.`}</p> : null}
      </Card>
      <div className="pg-side">
        <Card label="An account" title={isNew ? 'New sub-account' : `${a.number} ${a.label}`} side={a && !isNew ? <button type="button" className="j-out" disabled={busy} onClick={() => { run(ACTIVE, [() => rpc('core', 'account_update', { number: a.number, active: !a.active })]); }}>{a.active ? 'Set inactive' : 'Set active'}</button> : undefined}>
          {(() => { const r = refused(ACTIVE); return r ? <p className="refusal" role="alert">{r.sentence}<small>{r.code}</small></p> : null; })()}
          <p className="pg-soft">{isNew ? 'Its number starts with the one of the account it goes under.' : 'Type more digits to add an account under this one.'}</p>
          <Form label="Account" submit={isNew ? 'Add the account' : 'Save the name'} busy={busy} ready={label.trim() !== '' && (isNew ? /^[1-8]\d{3,7}$/.test(number) : label.trim() !== a.label)} refused={isNew ? refused(ADD) : refused(SAVE)}
            onSubmit={() => { if (isNew) run(ADD, [() => rpc('core', 'account_create', { number, label: label.trim() })], () => { setPicked(number); setSearch(number); }); else run(SAVE, [() => rpc('core', 'account_update', { number, label: label.trim() })]); }}>
            <Field label="Number" size="s" numeric value={number} hint={isNew && above ? `Under ${above.number} ${above.label}` : undefined} onChange={(v) => { setNumber(v.trim()); }} />
            <Field label="Name" size="w" value={label} onChange={setLabel} />
          </Form>
        </Card>
        <History types={['account']} id={isNew ? null : a.number} />
      </div>
    </div>
  );
}
