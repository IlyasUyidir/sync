import { useEffect, useId, useState, type ReactNode } from 'react';
import { useRpc } from '../api/useRpc';
import { formatAmount, formatDate, isZero, type Amount, type IsoDate } from '../format';
import { tr } from '../lang';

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

/** An amount that may be below zero (P8.4), as a bank balance. */
export function signedArg(typed: string): string | null | undefined {
  const [, minus, rest = ''] = /^\s*([-\u2212])?(.*)$/.exec(typed) ?? [];
  const read = amountArg(rest);
  return minus === undefined ? read : read === null ? undefined : read === undefined || /^[0.]+$/.test(read) ? read : `-${read}`;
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

/** F3.22: the filters the list applies, as the call's text (null: one cannot be read), and the keys of the pages gone
 * through; the Journal keeps it while the month shows, so coming back finds the same page. */
export type ListAt = { query: string | null; pages: (string | null)[] };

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
export function JournalList({ journal, filters, onFilters, onClear, at, onAt, reading, picked, onPick }: {
  journal: string; filters: Filters; onFilters: (f: Filters) => void; onClear: () => void; at: ListAt | null;
  onAt: (at: ListAt) => void; reading: boolean; picked: string | null; onPick: (l: ListLine) => void;
}) {
  // the filters apply once typing pauses; a new filter, and only a new one, starts at the first page
  const asked = query(journal, filters);
  const [here, setHere] = useState<ListAt>(() => (at && at.query === asked ? at : { query: asked, pages: [null] }));
  useEffect(() => { onAt(here); }, [here, onAt]);
  useEffect(() => {
    if (asked === here.query) return undefined;
    const t = setTimeout(() => { setHere({ query: asked, pages: [null] }); }, WAIT);
    return () => { clearTimeout(t); };
  }, [asked, here.query]);
  const read = useRpc<Page>('core', 'journal_lines',
    here.query === null ? null : { ...JSON.parse(here.query) as Record<string, unknown>, after: here.pages.at(-1) ?? null });
  // until the filters apply, the lines read are not those of the filters shown: none shows
  const page = asked === here.query ? read : undefined;
  // P9.9: a page asked for by its button takes the focus on its first line, once
  const [paged, setPaged] = useState(false);
  const turn = (pages: ListAt['pages']) => { if (!reading) { setHere({ query: here.query, pages }); setPaged(true); } };
  const set = (k: keyof Filters) => (e: { target: { value: string } }) => { onFilters({ ...filters, [k]: e.target.value }); };
  const date = (label: string, k: 'from' | 'to') => {
    const bad = dateArg(filters[k]) === undefined;
    return (
      <Field label={label} size="fs" {...(bad ? { hint: tr('As 29/06/2025') } : {})}>{(id, hintId) => (
        <input id={id} value={filters[k]} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} aria-invalid={bad}
          aria-describedby={bad ? hintId : undefined} onChange={set(k)} />)}</Field>
    );
  };
  // F1.12: the amount as it was read
  const amount = (label: string, name: string, k: 'amountFrom' | 'amountTo') => {
    const read = amountArg(filters[k]);
    const hint = read === undefined ? tr('As 2 700,00') : read === null ? undefined : formatAmount(read as unknown as Amount);
    return (
      <Field label={label} size="fs" {...(hint === undefined ? {} : { hint })}>{(id, hintId) => (
        <input id={id} value={filters[k]} inputMode="decimal" placeholder="0,00" aria-label={name} aria-invalid={read === undefined}
          aria-describedby={hint === undefined ? undefined : hintId} onChange={set(k)} />)}</Field>
    );
  };

  return (
    <>
      {/* P7.12: to approve */}
      <div className="fbar" role="search" aria-label={tr('Filters')}>
        {date(tr('From'), 'from')}
        {date(tr('To'), 'to')}
        <Field label={tr('Account')} size="fs">{(id) => (
          <input id={id} value={filters.account} inputMode="numeric" placeholder="61 or 6111" onChange={set('account')} />)}</Field>
        <Field label={tr('Party')}>{(id) => <input id={id} value={filters.party} placeholder={tr('Name')} onChange={set('party')} />}</Field>
        <Field label={tr('Status')} size="fs">{(id) => (
          <select id={id} value={filters.status} onChange={set('status')}>
            <option value="">{tr('All')}</option><option value="validated">{tr('Validated')}</option><option value="reversed">{tr('Reversed')}</option>
          </select>)}</Field>
        {amount(tr('Amount from'), tr('Amount from'), 'amountFrom')}
        {amount(tr('to#amount'), tr('Amount to'), 'amountTo')}
        <Field label={tr('Text')} size="fw">{(id) => (
          <input id={id} value={filters.text} placeholder={tr('Label, piece or entry ref')} onChange={set('text')} />)}</Field>
      </div>
      <section className="cal lcard" aria-label={tr('Lines')}>
        <div className="cal-head">
          <span className="lhead">{tr('Lines')}</span>
          <button type="button" className="clear" onClick={onClear}>{tr('Clear filters')}</button>
        </div>
        <div className="lrow lth" aria-hidden="true">
          <span>{tr('Date')}</span><span>{tr('Entry')}</span><span>{tr('Account')}</span><span>{tr('Party')}</span><span>{tr('Label')}</span>
          <span className="lamt">{tr('Debit')}</span><span className="lamt">{tr('Credit')}</span>
        </div>
        {page?.lines.map((l, i) => (
          <button key={l.key} type="button" className="lrow" autoFocus={paged && i === 0} onFocus={() => { setPaged(false); }} aria-pressed={l.entry_key === picked} onClick={() => { onPick(l); }}>
            <span className="mono">{formatDate(l.date)}</span>
            <b>{l.ref ?? ''}</b>
            <span>{`${l.account_no} `}<span className="line-account">{l.account}</span></span>
            <span>{l.party ?? ''}</span>
            <span className="llabel">{l.line_label ?? l.label}</span>
            <span className="mono lamt">{isZero(l.debit) ? '' : formatAmount(l.debit)}</span>
            <span className="mono lamt">{isZero(l.credit) ? '' : formatAmount(l.credit)}</span>
          </button>
        ))}
        {asked === null ? <p className="lempty">{tr('One of the filters is not a date or an amount.')}</p> : null}
        {page && page.lines.length === 0 ? <p className="lempty">{tr('No lines match these filters.')}</p> : null}
        {page && (here.pages.length > 1 || page.next !== null) ? (
          <div className="lfoot">
            <button type="button" className="j-out" disabled={here.pages.length === 1} onClick={() => { turn([null]); }}>{tr('First page')}</button>
            <button type="button" className="j-out" disabled={page.next === null}
              onClick={() => { if (page.next !== null) turn([...here.pages, page.next]); }}>{tr('Next 50')}</button>
          </div>
        ) : null}
      </section>
    </>
  );
}
