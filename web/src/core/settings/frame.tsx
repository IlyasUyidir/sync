import { createContext, useContext, useEffect, useId, useState, type ReactNode } from 'react';
import { createPortal } from 'react-dom';
import { changes } from '../admin/AuditScreen';
import { words } from '../admin/words';
import type { Said } from '../api/action';
import { useRpc } from '../api/useRpc';
import { formatAmount, formatStamp, type Amount } from '../format';
import { ClockIcon, EqualsIcon, NotEqualsIcon } from '../icons';
import { Refusal } from '../Pages';
import { Pop } from '../page/Pop';
import { firstName, initials } from '../session/session';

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

const SHORT: Record<string, string> = { ice: 'ICE', if_number: 'IF', rc_number: 'RC', tp_number: 'TP', cnss_number: 'CNSS', rib: 'RIB', payment_terms_days: 'Pays after (days)', sector_decree_ref: 'Sector decree' };
const FIRST = ['name', 'label', 'city', 'ice', 'if_number', 'capital'];
const HIDDEN = new Set(['id', 'created_at', 'created_by', 'class', 'version', 'mode', 'demo_today']);
export type Change = { id: number; at: string; user: string | null; action: string; object_type: string; object_id: string; before: Record<string, unknown> | null; after: Record<string, unknown> | null };

const value = (field: string, v: string) => (field === 'capital' && /^\d+(\.\d+)?$/.test(v) ? formatAmount(v as unknown as Amount) : v);

/** One change: what is said of it, and each field that moved. */
export function told(c: Change, alone: boolean): { said: string; rows: { field: string; was: string; is: string }[] } {
  const moved = changes(c.before, c.after).filter((x) => !HIDDEN.has(x.field));
  const rows = moved.sort((a, b) => (FIRST.indexOf(a.field) + 1 || 99) - (FIRST.indexOf(b.field) + 1 || 99)).map((x) => ({ field: SHORT[x.field] ?? words(x.field), was: value(x.field, x.was), is: value(x.field, x.is) }));
  const name = (c.after?.name ?? c.after?.label ?? c.before?.name ?? c.before?.label ?? c.object_id) as string;
  const what = alone ? 'it' : name;
  const verb = c.before === null || c.action.endsWith('_add') || c.action.endsWith('_insert') ? 'added' : c.action.endsWith('_retire') ? 'retired' : null;
  if (verb) return { said: `${verb} ${what}`, rows: c.before === null ? [] : rows };
  return { said: alone && moved.filter((x) => x.was === '').length > 3 ? 'filled it in' : `changed ${what}`, rows };
}

/** F1.16, F1.31: who changed what, and when. `id`: of one thing alone. */
export function ChangeList({ types, id = null, alone = id !== null }: { types: string[]; id?: string | null; alone?: boolean }) {
  const list = useRpc<Change[]>('core', 'setting_changes', { object_types: types, object_id: id });
  if (list?.length === 0) return <p className="pg-soft">Nothing was changed yet.</p>;
  return (
    <ul className="st-changes" aria-busy={list === undefined}>{(list ?? []).map((c) => {
      const { said, rows } = told(c, alone);
      return (
        <li key={c.id}>
          <div className="st-who"><span className="st-face" aria-hidden="true">{initials(c.user ?? '')}</span><div><b>{`${firstName(c.user ?? '')} ${said}`}</b><span data-mask>{formatStamp(c.at)}</span></div></div>
          {rows.length ? <dl>{rows.map((r) => <div key={r.field}><dt>{r.field}</dt><dd>{r.was === '' ? r.is : `${r.was} → ${r.is === '' ? 'nothing' : r.is}`}</dd></div>)}</dl> : null}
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
      <button type="button" className="period st-clock" data-pops aria-expanded={open} onClick={() => { setOpen(!open); }}><ClockIcon />Changes</button>
      {open ? <Pop label="Changes" className="st-at-tools" title="Changes" onClose={() => { setOpen(false); }}><ChangeList types={types} id={id} /></Pop> : null}
    </>, tools);
}

export function Round({ even, look = '' }: { even: boolean; look?: string }) {
  return <span className={`st-round${even ? '' : ' differs'} ${look}`} role="img" aria-label={even ? 'Equal' : 'Not equal'}>{even ? <EqualsIcon size={24} stroke="3" /> : <NotEqualsIcon size={24} />}</span>;
}

type LineProps = {
  label: string; value: string; onChange: (value: string) => void; look?: string; invalid?: boolean; hint?: string | undefined; placeholder?: string | undefined; numeric?: boolean; disabled?: boolean; autoFocus?: boolean; onBlur?: () => void;
  after?: string; options?: { value: string; label: string }[]; hidden?: boolean;
};

/** What a paper is filled with: a name, and a dashed line to write on. `hidden`: the name is for screen readers alone; `after`: a word that follows what is typed. */
export function Line({ label, value, onChange, look = '', invalid = false, hint, placeholder, numeric = false, disabled = false, autoFocus = false, onBlur, after, options, hidden = false }: LineProps) {
  const id = useId();
  const more = hint ? { 'aria-describedby': `${id}-h` } : {};
  return (
    <div className={`st-line ${look}`}>
      {hidden ? null : <label htmlFor={id}>{label}</label>}
      <div className={`st-write${invalid ? ' wrong' : ''}`} ref={after ? vars({ '--n': String(Math.max(1, value.length)) }) : undefined}>
        {options ? <select id={id} aria-label={hidden ? label : undefined} value={value} disabled={disabled} {...more} onChange={(e) => { onChange(e.target.value); }}>{options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select>
          : <input id={id} aria-label={hidden ? label : undefined} value={value} disabled={disabled} autoFocus={autoFocus} placeholder={placeholder} inputMode={numeric ? 'decimal' : undefined} autoComplete="off" spellCheck={false} aria-invalid={invalid} {...more}
            onChange={(e) => { onChange(e.target.value); }} onBlur={onBlur} />}
        {after ? <span>{after}</span> : null}
      </div>
      {hint ? <small id={`${id}-h`} className={invalid ? 'wrong' : undefined}>{hint}</small> : null}
    </div>
  );
}

/** A size on the drawing that its data gives, set at run time (P8.10). */
export const vars = (set: Record<string, string>) => (el: HTMLElement | SVGElement | null) => { if (el) for (const [k, v] of Object.entries(set)) el.style.setProperty(k, v); };
