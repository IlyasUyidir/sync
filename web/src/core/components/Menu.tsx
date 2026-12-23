import { useEffect, useRef, useState, type ReactNode } from 'react';
import './menu.css';

export type Item = { value: string; label: string; checked?: boolean };

/** A button and the list it opens: arrows, Enter and Escape, or the mouse. `checked` items are one choice among them. */
export function Menu({ name, className, children, items, onPick, disabled = false }: { name: string; className: string; children: ReactNode; items: Item[]; onPick: (value: string) => void; disabled?: boolean }) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return undefined;
    (box.current?.querySelector<HTMLElement>('[aria-checked="true"]') ?? box.current?.querySelector<HTMLElement>('.menu-list > button'))?.focus();
    const out = (e: MouseEvent) => { if (!box.current?.contains(e.target as Node)) setOpen(false); };
    document.addEventListener('mousedown', out);
    return () => { document.removeEventListener('mousedown', out); };
  }, [open]);
  const close = () => { setOpen(false); box.current?.querySelector<HTMLElement>(':scope > button')?.focus(); };
  const key = (e: React.KeyboardEvent) => {
    if (e.key === 'Escape') { close(); return; }
    if (e.key === 'Tab') { setOpen(false); return; }
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
    e.preventDefault();
    const all = [...(box.current?.querySelectorAll<HTMLElement>('.menu-list > button') ?? [])];
    const at = all.indexOf(document.activeElement as HTMLElement);
    all[(at + (e.key === 'ArrowDown' ? 1 : all.length - 1)) % all.length]?.focus();
  };
  return (
    <div className="menu" ref={box} onKeyDown={open ? key : undefined}>
      <button type="button" className={className} aria-haspopup="menu" aria-expanded={open} disabled={disabled} onClick={() => { setOpen(!open); }}>{children}</button>
      {open ? (
        <div className="menu-list" role="menu" aria-label={name}>{items.map((o) => (
          <button key={o.value} type="button" role={o.checked === undefined ? 'menuitem' : 'menuitemradio'} aria-checked={o.checked} tabIndex={-1} onClick={() => { close(); onPick(o.value); }}>{o.label}</button>
        ))}</div>
      ) : null}
    </div>
  );
}
