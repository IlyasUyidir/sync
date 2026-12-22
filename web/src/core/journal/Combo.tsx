import { useId, useRef, useState } from 'react';
import { PlusIcon } from '../icons';
import type { Chosen, Option } from './draft';

const plain = (s: string) => s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().trim();

/** The options a text names: those that start with it (an account's number), then those whose name does, then any that hold it. */
export function matching(options: Option[], text: string): Option[] {
  const t = plain(text);
  if (t === '') return options;
  const rank = (o: Option) => (plain(o.text).startsWith(t) ? 0 : plain(o.text.replace(/^\d+ /, '')).startsWith(t) ? 1 : plain(`${o.text} ${o.hint ?? ''} ${o.find ?? ''}`).includes(t) ? 2 : 3);
  return [0, 1, 2].flatMap((n) => options.filter((o) => rank(o) === n));
}

/** The option a text is, in full: its id or its name, and no other. */
export function named(options: Option[], text: string): Option | undefined {
  const t = plain(text);
  const same = options.filter((o) => plain(o.id) === t || plain(o.text) === t);
  return same.length === 1 ? same[0] : undefined;
}

const SHOWN = 50;
/** The line after the choices, which makes a new one (F2.8). */
const NEW = '\u0000new';

/** F3.7: a field that chooses from a list as it is typed: arrows and Enter, or the mouse; Escape closes the list. What it
 * holds that no option is stays as typed, marked, and the database says why. */
export function Combo({ id, label, value, options, className, placeholder, invalid = false, autoFocus = false, add, onChange }: {
  id?: string; label?: string; value: Chosen; options: Option[]; className: string; placeholder?: string; invalid?: boolean;
  autoFocus?: boolean; add?: { label: string; onAdd: (typed: string) => void }; onChange: (c: Chosen) => void;
}) {
  const list = useId();
  const [open, setOpen] = useState(false);
  const [at, setAt] = useState(0);
  // the text typed since the list opened filters it; opened on a choice, it shows them all
  const [typed, setTyped] = useState('');
  const input = useRef<HTMLInputElement>(null);
  const found = open ? [...matching(options, typed).slice(0, SHOWN), ...(add ? [{ id: NEW, text: add.label }] : [])] : [];
  const show = (text: string) => { setTyped(text); setAt(0); setOpen(true); };
  const take = (o: Option) => {
    setOpen(false);
    if (o.id === NEW) add?.onAdd(value.id === null ? value.text.trim() : '');
    else onChange({ id: o.id, text: o.text });
  };
  const leave = () => {
    setOpen(false);
    const o = value.id === null ? named(options, value.text) : options.find((x) => x.id === value.id);
    if (o && (o.id !== value.id || o.text !== value.text)) onChange({ id: o.id, text: o.text });
  };
  const key = (e: React.KeyboardEvent) => {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault();
      if (!open) show('');
      else if (found.length) setAt((at + (e.key === 'ArrowDown' ? 1 : found.length - 1)) % found.length);
    } else if (e.key === 'Enter' && open && found[at]) {
      e.preventDefault();
      take(found[at]);
    } else if (e.key === 'Escape' && open) {
      e.preventDefault();
      setOpen(false);
    } else if (e.key === 'Tab' && open && typed.trim() !== '' && found[at] && found[at].id !== NEW && value.id === null) take(found[at]);
  };
  return (
    <span className="combo">
      <input ref={input} id={id} className={className} role="combobox" aria-label={label} aria-expanded={open && found.length > 0} aria-controls={list}
        aria-autocomplete="list" aria-activedescendant={open && found[at] ? `${list}-${at}` : undefined} aria-invalid={invalid || (value.id === null && value.text.trim() !== '' && !open)}
        autoComplete="off" value={value.text} placeholder={placeholder} autoFocus={autoFocus} onClick={() => { if (!open) show(''); }} onBlur={leave} onKeyDown={key}
        onChange={(e) => {
          const text = e.target.value;
          onChange({ text, id: named(options, text)?.id ?? null });
          show(text);
        }} />
      {open && found.length > 0 ? (
        <ul id={list} role="listbox" aria-label={label} className="combo-list">
          {found.map((o, i) => (
            <li key={o.id} id={`${list}-${i}`} role="option" aria-selected={i === at} className={o.id === NEW ? 'combo-new' : undefined} ref={(el) => { if (i === at) el?.scrollIntoView?.({ block: 'nearest' }); }}
              onMouseDown={(e) => { e.preventDefault(); }} onClick={() => { take(o); }}>
              {o.id === NEW ? <PlusIcon /> : null}{o.text}{o.hint === undefined ? null : <small className={o.late ? 'late' : undefined}>{o.hint}</small>}
            </li>
          ))}
        </ul>
      ) : null}
    </span>
  );
}
