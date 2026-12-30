import { useState } from 'react';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { monthName, monthYear, shortMonth } from '../../core/format';
import { EqualsIcon, NotEqualsIcon } from '../../core/icons';
import { useRun } from '../../core/page/parts';
import { useKept } from '../../core/settings/core';
import { Changes, useHeadline, Why } from '../../core/settings/frame';
import { headline, synced, syncRows, ticked, waiting, yearly, type Cell, type Grid, type Item } from './checklist';
import { msg, sayDb, tr } from '../../core/lang';

const SET = 'close-item';
const SCOPES = [{ value: 'month', label: msg('Every month') }, { value: 'year', label: msg('Every year') }] as const;
/** F8.2: a code made once from the name, in letters; the ticks keep it. A name in other letters is an item all the same. */
export function codeOf(label: string, taken: string[]): string {
  const base = label.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z]+/g, '_').replace(/^_+|_+$/g, '').slice(0, 36);
  let code = base.length > 1 ? base : 'item';
  while (taken.includes(code)) code += '_b';
  return code;
}

const SAID: Record<Cell, string> = { yes: 'held', no: 'missing', open: msg('not yet'), none: msg('not asked') };
function Box({ is, when }: { is: Cell; when: string }) {
  return <td><span className={`st-box ${is}`} role="img" aria-label={`${when}: ${tr(SAID[is])}`}>{is === 'yes' ? <EqualsIcon size={18} stroke="3" /> : is === 'no' ? <NotEqualsIcon size={18} /> : null}</span></td>;
}

/** F1.15, F8.32: what is checked before a month or the year closes, over its months: by Sync, then by someone who ticks. */
export function CloseItems() {
  const items = useKept(useRpc<Item[]>('close', 'settings'));
  const grid = useKept(useRpc<Grid>('close', 'checklist'));
  const { busy, run, refused } = useRun([SET]);
  const [t, setT] = useState<{ label: string; scope: Item['scope'] }>({ label: '', scope: 'month' });
  useHeadline(grid && items ? headline(grid, items) : '');
  if (!items || !grid) return null;
  const name = t.label.trim();
  const taken = items.some((i) => i.label.toLowerCase() === name.toLowerCase());
  const now = waiting(grid);
  return (
    <section className="st-card st-list" aria-label={tr('Close checklist')}>
      <Changes types={['checklist_item']} />
      <Why refused={refused(SET)} />
      <div className="st-list-body">
        <table>
          <thead><tr><td></td>{grid.months.map((m) => <th key={m.starts_on} scope="col" className={m === now ? 'now' : undefined}><abbr title={monthYear(m.starts_on)}>{shortMonth(m.starts_on)}</abbr></th>)}<th scope="col" className="year">{grid.year?.label}</th><td></td></tr></thead>
          <tbody>{syncRows(grid).map((r) => <tr key={r.code}><th scope="row">{tr(r.label)}<small>{tr('Sync checks it')}</small></th>{grid.months.map((m) => <Box key={m.starts_on} is={synced(m, r.code)} when={monthName(m.starts_on)} />)}<td></td><td></td></tr>)}</tbody>
          <tbody><tr className="rule" aria-hidden="true"><td colSpan={grid.months.length + 3}><i></i></td></tr>{items.map((i) => (
            <tr key={i.code} className={i.active ? undefined : 'off'}>
              <th scope="row">{sayDb(i.label)}</th>
              {i.scope === 'month' ? grid.months.map((m) => { const is = ticked(m, i.code); return <Box key={m.starts_on} is={i.active || is === 'yes' ? is : 'none'} when={monthName(m.starts_on)} />; }) : grid.months.length ? <td colSpan={grid.months.length}></td> : null}
              {i.scope === 'year' && grid.year ? <Box is={i.active || yearly(grid, i.code) === 'yes' ? yearly(grid, i.code) : 'none'} when={grid.year.label} /> : <td></td>}
              <td><button type="button" role="switch" className="st-switch" aria-checked={i.active} aria-label={tr`Ask for ${sayDb(i.label)}`} disabled={busy} onClick={() => { run(SET, [() => rpc('close', 'item_set', { ...i, active: !i.active })]); }}><i></i></button></td>
            </tr>
          ))}</tbody>
        </table>
      </div>
      <form className="st-tick" aria-label={tr('New item')} onSubmit={(e) => {
        e.preventDefault();
        if (name !== '' && !taken) run(SET, [() => rpc('close', 'item_set', { code: codeOf(name, items.map((i) => i.code)), label: name, scope: t.scope, active: true })], () => { setT({ ...t, label: '' }); });
      }}>
        <input aria-label={tr('What to tick')} placeholder={tr('Rent paid')} value={t.label} aria-invalid={taken} onChange={(e) => { setT({ ...t, label: e.target.value }); }} />
        {taken ? <small>{tr('There is one by that name')}</small> : null}
        {SCOPES.map((s) => <button key={s.value} type="button" aria-pressed={t.scope === s.value} onClick={() => { setT({ ...t, scope: s.value }); }}>{tr(s.label)}</button>)}
        <button type="submit" className="st-v" disabled={name === '' || taken || busy}>{tr('Add')}</button>
      </form>
    </section>
  );
}
