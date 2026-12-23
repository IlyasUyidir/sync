import { useState } from 'react';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { Card, Field, Form, Mark, useRun } from '../../core/page/parts';
import { History } from '../../core/settings/SettingsScreen';

type Item = { code: string; label: string; scope: 'month' | 'year'; active: boolean };
const SET = 'close-item';
const SCOPES = [{ value: 'month', label: 'Every month' }, { value: 'year', label: 'Every year' }];
/** F8.2: a code made once from the name, in letters; the ticks keep it. A name in other letters is an item all the same. */
export function codeOf(label: string, taken: string[]): string {
  const base = label.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z]+/g, '_').replace(/^_+|_+$/g, '').slice(0, 36);
  let code = base.length > 1 ? base : 'item';
  while (taken.includes(code)) code += '_b';
  return code;
}

/** F1.15, F8.32: what someone ticks before a month or a year closes. */
export function CloseItems() {
  const list = useRpc<Item[]>('close', 'settings');
  const [last, setLast] = useState(list);
  if (list && list !== last) setLast(list);
  const { busy, run, refused } = useRun([SET]);
  const [t, setT] = useState({ label: '', scope: 'month' });
  const items = list ?? last ?? [];
  const name = t.label.trim();
  const taken = items.some((i) => i.label.toLowerCase() === name.toLowerCase());
  const set = (i: Item) => { run(SET, [() => rpc('close', 'item_set', i)]); };
  return (
    <div className="pg pg-two">
      <Card label="Close checklist" title="Close checklist">
        <p className="pg-soft">Sync checks the drafts, the bank and the TVA by itself. These are for someone to tick.</p>
        <table className="pg-t"><tbody>{items.map((i) => (
          <tr key={i.code} className={i.active ? undefined : 'off'}><td>{i.label} {i.active ? null : <Mark>Off</Mark>}</td><td>{SCOPES.find((s) => s.value === i.scope)?.label}</td>
            <td className="r"><button type="button" className="j-out" disabled={busy} aria-label={`${i.active ? 'Stop asking' : 'Ask again'}: ${i.label}`} onClick={() => { set({ ...i, active: !i.active }); }}>{i.active ? 'Stop asking' : 'Ask again'}</button></td></tr>
        ))}</tbody></table>
        <Form label="New item" submit="Add the item" busy={busy} refused={refused(SET)} ready={name !== '' && !taken} onSubmit={() => { run(SET, [() => rpc('close', 'item_set', { code: codeOf(name, items.map((i) => i.code)), label: name, scope: t.scope, active: true })], () => { setT({ ...t, label: '' }); }); }}>
          <Field label="What is ticked" size="w" value={t.label} placeholder="Rent paid" invalid={taken} hint={taken ? 'There is one by that name' : undefined} onChange={(label) => { setT({ ...t, label }); }} />
          <Field label="When" value={t.scope} options={SCOPES} onChange={(scope) => { setT({ ...t, scope }); }} />
        </Form>
      </Card>
      <History types={['checklist_item']} />
    </div>
  );
}
