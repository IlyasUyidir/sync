import { useEffect, useState } from 'react';
import { useRpc } from '../api/useRpc';
import { formatAmount, formatDate, isZero, type Amount, type IsoDate } from '../format';

// F3.20 to F3.22: core.journal_lines(), as the caller reads it.
export type ListLine = {
  key: string; entry_id: number | string; entry_key: string; ref: string | null; journal: string; date: IsoDate; label: string;
  piece_ref: string; account_no: string; account: string; party: string | null; line_label: string | null; debit: Amount;
  credit: Amount; reversed: boolean;
};
type Page = { lines: ListLine[]; next: string | null };

/** F3.2: the filters as typed; empty means left out. */
export type Filters = {
  from: string; to: string; account: string; party: string; status: '' | 'validated' | 'reversed'; amountFrom: string;
  amountTo: string; text: string;
};
export const noFilters = (from: IsoDate, to: IsoDate): Filters =>
  ({ from, to, account: '', party: '', status: '', amountFrom: '', amountTo: '', text: '' });

/** F3.21: an amount as typed (spaces between thousands, a comma or a point), as text the database reads; null if it is
 * not one (P8.3: never through a float). */
export function amountArg(typed: string): string | null | undefined {
  const t = typed.replace(/[\s\u00a0\u202f]/g, '');
  if (t === '') return null;
  return /^\d+(?:[.,]\d{1,2})?$/.test(t) ? t.replace(',', '.') : undefined;
}

const orNull = (s: string) => (s.trim() === '' ? null : s.trim());

/** F3.21: the call's arguments, always in the same order (the cache keys them). */
function argsOf(journal: string, f: Filters, after: string | null): Record<string, unknown> {
  return {
    journal: journal === '' ? null : journal, date_from: f.from || null, date_to: f.to || null, account: orNull(f.account),
    party: orNull(f.party), status: f.status || null, amount_from: amountArg(f.amountFrom) ?? null,
    amount_to: amountArg(f.amountTo) ?? null, search: orNull(f.text), after,
  };
}

const WAIT = 300;

/** F3.2 to F3.4, F3.20 to F3.22: the filter bar and a page of lines; a line picks its entry. */
export function JournalList({ journal, filters, onFilters, onClear, picked, onPick }: {
  journal: string; filters: Filters; onFilters: (f: Filters) => void; onClear: () => void; picked: string | null;
  onPick: (l: ListLine) => void;
}) {
  // the filters apply once typing pauses; a new filter starts at the first page
  const [applied, setApplied] = useState({ journal, filters });
  const [pages, setPages] = useState<(string | null)[]>([null]);
  useEffect(() => {
    const t = setTimeout(() => { setApplied({ journal, filters }); setPages([null]); }, WAIT);
    return () => { clearTimeout(t); };
  }, [journal, filters]);
  const page = useRpc<Page>('core', 'journal_lines', argsOf(applied.journal, applied.filters, pages.at(-1) ?? null));
  const set = (k: keyof Filters) => (e: { target: { value: string } }) => { onFilters({ ...filters, [k]: e.target.value }); };
  const bad = (typed: string) => amountArg(typed) === undefined;

  return (
    <>
      {/* P7.12: to approve */}
      <div className="fbar" role="search" aria-label="Filters">
        <label className="f"><span>From</span><input type="date" value={filters.from} onChange={set('from')} /></label>
        <label className="f"><span>To</span><input type="date" value={filters.to} onChange={set('to')} /></label>
        <label className="f fs"><span>Account</span>
          <input value={filters.account} inputMode="numeric" placeholder="61 or 6111" onChange={set('account')} /></label>
        <label className="f"><span>Party</span><input value={filters.party} placeholder="Name" onChange={set('party')} /></label>
        <label className="f fs"><span>Status</span>
          <select value={filters.status} onChange={set('status')}>
            <option value="">All</option><option value="validated">Validated</option><option value="reversed">Reversed</option>
          </select></label>
        <label className="f fs"><span>Amount from</span>
          <input value={filters.amountFrom} inputMode="decimal" placeholder="0,00" aria-invalid={bad(filters.amountFrom)}
            onChange={set('amountFrom')} /></label>
        <label className="f fs"><span>to</span>
          <input value={filters.amountTo} inputMode="decimal" placeholder="0,00" aria-invalid={bad(filters.amountTo)}
            onChange={set('amountTo')} /></label>
        <label className="f fw"><span>Text</span>
          <input value={filters.text} placeholder="Label, piece or entry ref" onChange={set('text')} /></label>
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
