import { createContext, useContext, useEffect, useState, type ReactNode } from 'react';
import { createPortal } from 'react-dom';
import { changes } from '../admin/AuditScreen';
import { words } from '../admin/words';
import type { Said } from '../api/action';
import { useRpc } from '../api/useRpc';
import { formatAmount, formatStamp, type Amount } from '../format';
import { ClockIcon } from '../icons';
import { Refusal } from '../Pages';
import { Pop } from '../page/Pop';
import { firstName, initials } from '../session/session';
import { msg, tr } from '../lang';

// Settings is one frame, the same for its parts: the headline, the end of the bar of tabs, the line under it and the tools
// are the part's to fill, from wherever in it its form is.
export type Slots = { say: (headline: string) => void; bar: HTMLElement | null; under: HTMLElement | null; tools: HTMLElement | null };
export const Slot = createContext<Slots>({ say: () => undefined, bar: null, under: null, tools: null });

export function useHeadline(text: string): void {
  const { say } = useContext(Slot);
  useEffect(() => { say(text); }, [say, text]);
}

/** At the end of the bar: a search, a button. */
export function Bar({ children }: { children: ReactNode }) {
  const { bar } = useContext(Slot);
  return bar ? createPortal(children, bar) : null;
}

/** The violet button of the bar, which sends the form of that id. */
export function Save({ form, busy, ready, children }: { form: string; busy: boolean; ready: boolean; children: ReactNode }) {
  return <Bar><button type="submit" form={form} className="st-v" disabled={!ready || busy}>{children}</button></Bar>;
}

/** Why something was refused, under the bar. */
export function Why({ refused }: { refused: Said | null }) {
  const { under } = useContext(Slot);
  return refused && under ? createPortal(<Refusal sentence={refused.sentence} code={refused.code} />, under) : null;
}

const SHORT: Record<string, string> = { ice: 'ICE', if_number: 'IF', rc_number: 'RC', tp_number: 'TP', cnss_number: 'CNSS', rib: 'RIB', payment_terms_days: msg('Pays after (days)'), sector_decree_ref: msg('Sector decree') };
const FIRST = ['name', 'label', 'city', 'ice', 'if_number', 'capital'];
const HIDDEN = new Set(['id', 'created_at', 'created_by', 'class', 'version', 'mode', 'demo_today']);
export type Change = { id: number; at: string; user: string | null; action: string; object_type: string; object_id: string; before: Record<string, unknown> | null; after: Record<string, unknown> | null };

const value = (field: string, v: string) => (field === 'capital' && /^\d+(\.\d+)?$/.test(v) ? formatAmount(v as unknown as Amount) : v);

/** One change: what is said of it, and each field that moved. */
export function told(c: Change, alone: boolean): { said: string; rows: { field: string; was: string; is: string }[] } {
  const moved = changes(c.before, c.after).filter((x) => !HIDDEN.has(x.field));
  const rows = moved.sort((a, b) => (FIRST.indexOf(a.field) + 1 || 99) - (FIRST.indexOf(b.field) + 1 || 99)).map((x) => ({ field: tr(SHORT[x.field] ?? '') || words(x.field), was: value(x.field, x.was), is: value(x.field, x.is) }));
  const name = (c.after?.name ?? c.after?.label ?? c.before?.name ?? c.before?.label ?? c.object_id) as string;
  const added = c.before === null || c.action.endsWith('_add') || c.action.endsWith('_insert');
  if (added) return { said: alone ? tr('added it') : tr`added ${name}`, rows: c.before === null ? [] : rows };
  if (c.action.endsWith('_retire')) return { said: alone ? tr('retired it') : tr`retired ${name}`, rows };
  return { said: !alone ? tr`changed ${name}` : moved.filter((x) => x.was === '').length > 3 ? tr('filled it in') : tr('changed it'), rows };
}

/** F1.16, F1.31: who changed what, and when. `id`: of one thing alone. */
export function ChangeList({ types, id = null, alone = id !== null }: { types: string[]; id?: string | null; alone?: boolean }) {
  const list = useRpc<Change[]>('core', 'setting_changes', { object_types: types, object_id: id });
  if (list?.length === 0) return <p className="pg-soft">{tr('Nothing was changed yet.')}</p>;
  return (
    <ul className="st-changes" aria-busy={list === undefined}>{(list ?? []).map((c) => {
      const { said, rows } = told(c, alone);
      return (
        <li key={c.id}>
          <div className="st-who"><span className="st-face" aria-hidden="true">{initials(c.user ?? '')}</span><div><b>{`${firstName(c.user ?? '')} ${said}`}</b><span data-mask>{formatStamp(c.at)}</span></div></div>
          {rows.length ? <dl>{rows.map((r) => <div key={r.field}><dt>{r.field}</dt><dd>{r.was === '' ? r.is : `${r.was} → ${r.is === '' ? tr('nothing') : r.is}`}</dd></div>)}</dl> : null}
        </li>
      );
    })}</ul>
  );
}

/** The same list, behind a button beside Search, on the parts whose drawing keeps it for later. */
export function Changes({ types, id = null }: { types: string[]; id?: string | null }) {
  const { tools } = useContext(Slot);
  const [open, setOpen] = useState(false);
  if (!tools) return null;
  return createPortal(
    <>
      <button type="button" className="period st-clock" data-pops aria-expanded={open} onClick={() => { setOpen(!open); }}><ClockIcon />{tr('Changes')}</button>
      {open ? <Pop label={tr('Changes')} className="st-at-tools" title={tr('Changes')} onClose={() => { setOpen(false); }}><ChangeList types={types} id={id} /></Pop> : null}
    </>, tools);
}
