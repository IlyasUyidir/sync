import { useId, useState, type ReactNode } from 'react';
import { act, useBusy, useOutcome, type Said } from '../api/action';
import { Refusal } from '../Pages';
import '../journal/journal.css';
import './page.css';
import { tr } from '../lang';

// P7.12: the pages the mockup does not have are made of these: a card, a table, a field, a mark, a question.

/** One action at a time, shown by the card that started it: `run('user', [call], then)`. */
export function useRun(actions: readonly string[]) {
  const outcome = useOutcome(actions);
  const busy = useBusy();
  const run = (action: string, calls: (() => Promise<unknown>)[], then?: () => void) => {
    if (busy) return;
    let done = false;
    // refused (someone changed it meanwhile), what the page shows is read again
    void act(action, [...calls, () => { done = true; return Promise.resolve(); }], () => done, { refusalRereads: true }).then(() => { if (done) then?.(); });
  };
  return { busy, run, refused: (action: string): Said | null => (outcome.action === action ? outcome.refused : null) };
}

/** C4.13: what was typed, over what a colleague saved since: a field left as it was read takes theirs. */
export function rebased<T extends object>(typed: T, was: T, now: T): T {
  return Object.fromEntries((Object.keys(typed) as (keyof T)[]).map((k) => [k, typed[k] === was[k] ? now[k] : typed[k]])) as T;
}

/** The fields typed otherwise than they were read: what a save sends. */
export function changedIn<T extends object>(typed: T, was: T): (keyof T)[] {
  return (Object.keys(typed) as (keyof T)[]).filter((k) => typed[k] !== was[k]);
}

export function Card({ label, title, side, children, tight = false }: { label: string; title?: ReactNode; side?: ReactNode; children?: ReactNode; tight?: boolean }) {
  return (
    <section className={tight ? 'pg-card tight' : 'pg-card'} aria-label={label}>
      {title === undefined && side === undefined ? null : <div className="pg-head"><h2>{title}</h2>{side}</div>}
      {children}
    </section>
  );
}

type FieldProps = {
  label: string; value: string; onChange: (value: string) => void; size?: 's' | 'm' | 'w'; invalid?: boolean; hint?: string | undefined; placeholder?: string; type?: 'text' | 'email' | 'search';
  numeric?: boolean; disabled?: boolean; autoFocus?: boolean; options?: { value: string; label: string }[]; onBlur?: () => void;
};

/** A labelled field, or a list to choose from; its hint under it, orange when what is typed can't be sent. */
export function Field({ label, value, onChange, size = 'm', invalid = false, hint, placeholder, type = 'text', numeric = false, disabled = false, autoFocus = false, options, onBlur }: FieldProps) {
  const id = useId();
  return (
    <div className={`f pg-f ${size}`}>
      <label htmlFor={id}>{label}</label>
      {options ? <select id={id} value={value} disabled={disabled} onChange={(e) => { onChange(e.target.value); }}>{options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}</select>
        : <input id={id} type={type} value={value} disabled={disabled} autoFocus={autoFocus} placeholder={placeholder} inputMode={numeric ? 'decimal' : undefined} autoComplete="off" aria-invalid={invalid} aria-describedby={hint ? `${id}-h` : undefined}
          onChange={(e) => { onChange(e.target.value); }} onBlur={onBlur} />}
      {hint ? <small id={`${id}-h`} className={invalid ? 'wrong' : undefined}>{hint}</small> : null}
    </div>
  );
}

export function Check({ label, checked, onChange, disabled = false }: { label: string; checked: boolean; onChange: (on: boolean) => void; disabled?: boolean }) {
  return <label className="pg-check"><input type="checkbox" checked={checked} disabled={disabled} onChange={(e) => { onChange(e.target.checked); }} />{label}</label>;
}

/** A word on what a row is: plain, good, or to look at. */
export function Mark({ children, tone = 'plain' }: { children: ReactNode; tone?: 'plain' | 'good' | 'warn' }) {
  return <span className={`pg-mark ${tone}`}>{children}</span>;
}

/** A form of a card: its fields, why it was refused, its buttons. */
export function Form({ label, submit, busy, ready, refused, onSubmit, onCancel, children }: {
  label: string; submit: string; busy: boolean; ready: boolean; refused: Said | null; onSubmit: () => void; onCancel?: () => void; children: ReactNode;
}) {
  return (
    <form aria-label={label} className="pg-form" onSubmit={(e) => { e.preventDefault(); if (ready && !busy) onSubmit(); }}>
      <div className="pg-fields">{children}</div>
      {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
      <div className="pg-acts">
        {onCancel ? <button type="button" className="j-out" onClick={onCancel}>{tr('Cancel')}</button> : null}
        <button type="submit" className="j-outv" disabled={!ready || busy}>{submit}</button>
      </div>
    </form>
  );
}

/** An action that wants a reason: a button, then its question. */
export function WithReason({ label, ask, submit, busy, refused, onDone, children, optional = false }: {
  label: string; ask: string; submit: string; busy: boolean; refused: Said | null; onDone: (reason: string) => void; children?: ReactNode; optional?: boolean;
}) {
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState('');
  if (!open) return <button type="button" className="j-out" disabled={busy} onClick={() => { setOpen(true); }}>{label}</button>;
  return (
    <Form label={label} submit={submit} busy={busy} ready={optional || reason.trim() !== ''} refused={refused} onSubmit={() => { onDone(reason.trim()); }} onCancel={() => { setOpen(false); }}>
      {children}
      <Field label={ask} size="w" value={reason} autoFocus onChange={setReason} />
    </Form>
  );
}
