import { useId } from 'react';
import { EqualsIcon, NotEqualsIcon } from '../icons';
import './stage.css';
import { tr } from '../lang';

// What the screens drawn after the mockup share (stage.css).

/** The mark between two sides: = or ≠. */
export function Round({ even, look = '' }: { even: boolean; look?: string }) {
  return <span className={`st-round${even ? '' : ' differs'} ${look}`} role="img" aria-label={even ? tr('Equal') : tr('Not equal')}>{even ? <EqualsIcon size={24} stroke="3" /> : <NotEqualsIcon size={24} />}</span>;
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
