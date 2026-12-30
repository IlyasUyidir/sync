import { useEffect, useRef, type ReactNode } from 'react';
import { CrossIcon } from '../icons';
import { tr } from '../lang';

/** A small card over a screen: Escape, its cross or a click beside it closes it. `className` gives its look and its place; what opens it is marked data-pops. */
export function Pop({ label, className, title, onClose, children }: { label: string; className: string; title: ReactNode; onClose: () => void; children: ReactNode }) {
  const box = useRef<HTMLDivElement>(null);
  const close = useRef(onClose);
  useEffect(() => { close.current = onClose; });
  useEffect(() => {
    const before = document.activeElement;
    const inside = box.current;
    if (!inside?.contains(before)) (inside?.querySelector<HTMLElement>('input, select') ?? inside)?.focus();
    const out = (e: MouseEvent) => { if (e.target instanceof Element && !inside?.contains(e.target) && !e.target.closest('[data-pops]')) close.current(); };
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') close.current(); };
    document.addEventListener('mousedown', out);
    document.addEventListener('keydown', key);
    return () => {
      document.removeEventListener('mousedown', out);
      document.removeEventListener('keydown', key);
      if (before instanceof HTMLElement && before.isConnected) before.focus();
    };
  }, []);
  return (
    <div className={`pg-pop ${className}`} role="dialog" aria-label={label} tabIndex={-1} ref={box}>
      <div className="pg-pop-head"><h3>{title}</h3><button type="button" className="pg-x" aria-label={tr('Close#window')} onClick={onClose}><CrossIcon /></button></div>
      {children}
    </div>
  );
}
