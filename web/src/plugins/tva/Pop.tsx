import { useEffect, useRef, type ReactNode } from 'react';
import { CrossIcon } from '../../core/icons';

/** A small card over the climb: Escape, its cross or a click beside it closes it. */
export function Pop({ label, place, title, onClose, children }: { label: string; place: 'ask' | 'step' | 'wide' | 'stage'; title: ReactNode; onClose: () => void; children: ReactNode }) {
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
    <div className={`tv-pop tv-at-${place}`} role="dialog" aria-label={label} tabIndex={-1} ref={box}>
      <div className="tv-pop-head"><h3>{title}</h3><button type="button" className="tv-x" aria-label="Close" onClick={onClose}><CrossIcon /></button></div>
      {children}
    </div>
  );
}
