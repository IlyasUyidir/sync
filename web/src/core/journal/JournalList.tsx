import { useEffect, useId, useState, type ReactNode } from 'react';
import { useRpc } from '../api/useRpc';
import { formatAmount, formatDate, isZero, type Amount, type IsoDate } from '../format';

// F3.20 to F3.22: core.journal_lines(), as the caller reads it.
export type ListLine = {
  key: string; entry_id: number | string; entry_key: string; ref: string | null; journal: string; date: IsoDate; label: string;
  piece_ref: string; account_no: string; account: string; party: string | null; line_label: string | null; debit: Amount;
  credit: Amount; reversed: boolean;
};
type Page = { lines: ListLine[]; next: string | null };

/** F3.2: the filters as typed (a date as dd/mm/yyyy, G3.1); empty means left out. */
export type Filters = {
  from: string; to: string; account: string; party: string; status: '' | 'validated' | 'reversed'; amountFrom: string;
  amountTo: string; text: string;
};
export const noFilters = (from: IsoDate, to: IsoDate): Filters =>
  ({ from: formatDate(from), to: formatDate(to), account: '', party: '', status: '', amountFrom: '', amountTo: '', text: '' });

/** F3.21: an amount as typed (spaces between thousands, a comma or a point), as text the database reads; null when empty,
 * undefined if it is not one (P8.3: never through a float). */
export function amountArg(typed: string): string | null | undefined {
  const t = typed.replace(/[\s\u00a0\u202f]/g, '');
  if (t === '') return null;
  return /^\d+(?:[.,]\d{1,2})?$/.test(t) ? t.replace(',', '.') : undefined;
}

/** G3.1: a date typed as dd/mm/yyyy, as the database reads it; null when empty, undefined if no calendar has it. */
export function dateArg(typed: string): string | null | undefined {
  const t = typed.trim();
  if (t === '') return null;
  const [, d, m, y] = /^(\d{2})\/(\d{2})\/(\d{4})$/.exec(t) ?? [];
  if (d === undefined || m === undefined || y === undefined) return undefined;
  const iso = `${y}-${m}-${d}`;
  const day = new Date(Date.UTC(Number(y), Number(m) - 1, Number(d)));
  return day.toISOString().startsWith(iso) ? iso : undefined;
}

const orNull = (s: string) => (s.trim() === '' ? null : s.trim());

/** F3.21: the filters of the call as text, always in the same order (the cache keys them); null while a date or an amount
 * is not one: a filter that cannot be read is never taken for one left out (F3.22). */
function query(journal: string, f: Filters): string | null {
  const q = {
    journal: journal === '' ? null : journal, date_from: dateArg(f.from), date_to: dateArg(f.to), account: orNull(f.account),
    party: orNull(f.party), status: f.status || null, amount_from: amountArg(f.amountFrom), amount_to: amountArg(f.amountTo),
    search: orNull(f.text),
  };
  return Object.values(q).includes(undefined) ? null : JSON.stringify(q);
}

const WAIT = 300;

/** One filter: its label, its field and, under it, what the field was read as or what it takes. */
function Field({ label, size, hint, children }: { label: string; size?: string; hint?: string; children: (id: string, hintId: string) => ReactNode }) {
  const id = useId();
  return (
    <div className={size ? `f ${size}` : 'f'}>
      <label htmlFor={id}>{label}</label>
      {children(id, `${id}h`)}
      {hint === undefined ? null : <span id={`${id}h`} className="fhint">{hint}</span>}
    </div>
  );
}

/** F3.2 to F3.4, F3.20 to F3.22: the filter bar and a page of lines; a line picks its entry. */
export function JournalList({ journal, filters, onFilters, onClear, picked, onPick }: {
  journal: string; filters: Filters; onFilters: (f: Filters) => void; onClear: () => void; picked: string | null;
  onPick: (l: ListLine) => void;
}) {
  // the filters apply once typing pauses; a new filter, and only a new one, starts at the first page
  const asked = query(journal, filters);
  const [applied, setApplied] = useState(asked);
  const [pages, setPages] = useState<(string | null)[]>([null]);
  useEffect(() => {
    if (asked === applied) return undefined;
    const t = setTimeout(() => { setApplied(asked); setPages([null]); }, WAIT);
    return () => { clearTimeout(t); };
  }, [asked, applied]);
  const page = useRpc<Page>('core', 'journal_lines',
    applied === null ? null : { ...JSON.parse(applied) as Record<string, unknown>, after: pages.at(-1) ?? null });
  const set = (k: keyof Filters) => (e: { target: { value: string } }) => { onFilters({ ...filters, [k]: e.target.value }); };
  const date = (label: string, k: 'from' | 'to') => {
    const bad = dateArg(filters[k]) === undefined;
    return (
      <Field label={label} size="fs" {...(bad ? { hint: 'As 29/06/2025' } : {})}>{(id, hintId) => (
        <input id={id} value={filters[k]} inputMode="numeric" placeholder="dd/mm/yyyy" aria-invalid={bad}
          aria-describedby={bad ? hintId : undefined} onChange={set(k)} />)}</Field>
    );
  };
  // F1.12: the amount as it was read
  const amount = (label: string, k: 'amountFrom' | 'amountTo') => {
    const read = amountArg(filters[k]);
    const hint = read === undefined ? 'As 2 700,00' : read === null ? undefined : formatAmount(read as unknown as Amount);
    return (
      <Field label={label} size="fs" {...(hint === undefined ? {} : { hint })}>{(id, hintId) => (
        <input id={id} value={filters[k]} inputMode="decimal" placeholder="0,00" aria-invalid={read === undefined}
          aria-describedby={hint === undefined ? undefined : hintId} onChange={set(k)} />)}</Field>
    );
  };

  return (
    <>
      {/* P7.12: to approve */}
      <div className="fbar" role="search" aria-label="Filters">
        {date('From', 'from')}
        {date('To', 'to')}
        <Field label="Account" size="fs">{(id) => (
          <input id={id} value={filters.account} inputMode="numeric" placeholder="61 or 6111" onChange={set('account')} />)}</Field>
        <Field label="Party">{(id) => <input id={id} value={filters.party} placeholder="Name" onChange={set('party')} />}</Field>
        <Field label="Status" size="fs">{(id) => (
          <select id={id} value={filters.status} onChange={set('status')}>
            <option value="">All</option><option value="validated">Validated</option><option value="reversed">Reversed</option>
          </select>)}</Field>
        {amount('Amount from', 'amountFrom')}
        {amount('to', 'amountTo')}
        <Field label="Text" size="fw">{(id) => (
          <input id={id} value={filters.text} placeholder="Label, piece or entry ref" onChange={set('text')} />)}</Field>
      </div>
      <section className="cal lcard" aria-label="Lines">
        <div className="cal-head">
          <span className="lhead">Lines</span>
          <button type="button" className="clear" onClick={onClear}>Clear filters</button>
        </div>
        <div className="lrow lth" aria-hidden="true">
          <span>Date</span><span>Entry</span><span>Account</span><span>Party</span><span>Label</span>
          <span className="lamt">Debit</span><span className="lamt">Credit</span>
        </div>
        {page?.lines.map((l) => (
          <button key={l.key} type="button" className="lrow" aria-pressed={l.entry_key === picked} onClick={() => { onPick(l); }}>
            <span className="mono">{formatDate(l.date)}</span>
            <b>{l.ref ?? ''}</b>
            <span>{`${l.account_no} `}<span className="line-account">{l.account}</span></span>
            <span>{l.party ?? ''}</span>
            <span className="llabel">{l.line_label ?? l.label}</span>
            <span className="mono lamt">{isZero(l.debit) ? '' : formatAmount(l.debit)}</span>
            <span className="mono lamt">{isZero(l.credit) ? '' : formatAmount(l.credit)}</span>
          </button>
        ))}
        {applied === null ? <p className="lempty">One of the filters is not a date or an amount.</p> : null}
        {page && page.lines.length === 0 ? <p className="lempty">No lines match these filters.</p> : null}
        {page && (pages.length > 1 || page.next !== null) ? (
          <div className="lfoot">
            <button type="button" className="j-out" disabled={pages.length === 1} onClick={() => { setPages([null]); }}>First page</button>
            <button type="button" className="j-out" disabled={page.next === null}
              onClick={() => { if (page.next !== null) setPages([...pages, page.next]); }}>Next 50</button>
          </div>
        ) : null}
      </section>
    </>
  );
}
