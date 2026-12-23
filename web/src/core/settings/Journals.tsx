import { useState } from 'react';
import { rpc } from '../api/client';
import { Card, Field, Form, Mark, useRun } from '../page/parts';
import { useCore } from './Company';
import { History } from './SettingsScreen';

const KINDS = [{ value: 'general', label: 'General' }, { value: 'purchases', label: 'Purchases' }, { value: 'sales', label: 'Sales' }, { value: 'bank', label: 'Bank' }, { value: 'cash', label: 'Cash' }];
const ADD = 'journal-add';
const SAVE = 'journal-save';

/** F1.15, C5.9, C5.10: the journals; a code never changes. */
export function Journals() {
  const core = useCore();
  const { busy, run, refused } = useRun([ADD, SAVE]);
  const [picked, setPicked] = useState<string | null>(null);
  const [t, setT] = useState({ code: '', label: '', kind: 'general', account: '' });
  if (!core) return null;
  const j = core.journals.find((x) => x.code === picked);
  const money = t.kind === 'bank' || t.kind === 'cash';
  return (
    <div className="pg pg-two">
      <Card label="Journals" title="Journals" side={<button type="button" className="j-outv" onClick={() => { setPicked(null); setT({ code: '', label: '', kind: 'general', account: '' }); }}>New journal</button>}>
        <table className="pg-t"><thead><tr><th scope="col">Code</th><th scope="col">Name</th><th scope="col">Kind</th><th scope="col">Account</th></tr></thead>
          <tbody>{core.journals.map((x) => (
            <tr key={x.code} className={x.code === picked ? 'on' : x.active ? undefined : 'off'}>
              <td>{x.system ? x.code : <button type="button" className="pg-open" aria-pressed={x.code === picked} onClick={() => { setPicked(x.code); setT({ code: x.code, label: x.label, kind: x.kind, account: x.account_no ?? '' }); }}>{x.code}</button>}</td>
              <td>{x.label} {x.active ? null : <Mark>Inactive</Mark>}</td><td>{x.system ? 'Opening, written by Sync' : KINDS.find((k) => k.value === x.kind)?.label}</td><td>{x.account_no}</td></tr>
          ))}</tbody></table>
      </Card>
      <div className="pg-side">
        <Card label="A journal" title={j ? `${j.code} ${j.label}` : 'New journal'}
          side={j ? <button type="button" className="j-out" disabled={busy} onClick={() => { run(SAVE, [() => rpc('core', 'journal_update', { code: j.code, label: j.label, active: !j.active })]); }}>{j.active ? 'Set inactive' : 'Set active'}</button> : undefined}>
          <Form label="Journal" submit={j ? 'Save the name' : 'Add the journal'} busy={busy} refused={refused(j ? SAVE : ADD)} ready={t.label.trim() !== '' && (j ? t.label.trim() !== j.label : /^[A-Z]{2,4}$/.test(t.code) && (!money || /^5\d{3,7}$/.test(t.account)))}
            onSubmit={() => {
              if (j) run(SAVE, [() => rpc('core', 'journal_update', { code: j.code, label: t.label.trim(), active: j.active })]);
              else run(ADD, [() => rpc('core', 'journal_create', { code: t.code, label: t.label.trim(), kind: t.kind, account_no: money ? t.account : null })], () => { setPicked(t.code); });
            }}>
            <Field label="Code" size="s" value={t.code} disabled={j !== undefined} hint={j ? undefined : '2 to 4 letters, for good'} onChange={(v) => { setT({ ...t, code: v.trim().toUpperCase() }); }} />
            <Field label="Name" size="w" value={t.label} onChange={(label) => { setT({ ...t, label }); }} />
            <Field label="Kind" value={t.kind} disabled={j !== undefined} options={KINDS} onChange={(kind) => { setT({ ...t, kind }); }} />
            {money ? <Field label="Its account" size="s" numeric value={t.account} disabled={j !== undefined} placeholder={t.kind === 'bank' ? '5141…' : '5161…'} onChange={(account) => { setT({ ...t, account: account.trim() }); }} /> : null}
          </Form>
        </Card>
        <History types={['journal']} />
      </div>
    </div>
  );
}
