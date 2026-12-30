// F3.14 to F3.19: the Journal's rows, and the parts of the screen that draw them.
import { useEffect, useState } from 'react';
import { currentEpoch } from '../api/client';
import { centsForDrawing, formatAmount, isZero, type Amount, type IsoDate } from '../format';
import { initials } from '../session/session';
import { msg } from '../lang';

// F3.1, F3.14 to F3.19: core.journal_month(), as the caller reads it.
export type Line = { account_no: string; account: string; label: string | null; tax_code: string | null; debit: Amount; credit: Amount };
export type Row = {
  key: string; kind: 'entry' | 'draft'; journal: string; date: IsoDate; number: string | null; piece_ref: string | null;
  document_id?: string | null;
  label: string; party: string | null; status: string; receipt: boolean; document: string | null; debit: Amount;
  credit: Amount; balanced: boolean; amount: Amount; difference: Amount; maker: string | null; checker: string | null; validated_at: string | null;
  checkers: string[] | null; reversed_by: string | null; reverses: string | null; reverses_id: number | string | null; maker_id: string | null; draft_id: string | null;
  version: number | null; entry_id: number | string | null; reason: string | null; lines: Line[];
  // F3.26: the invoice a draft is of
  invoice_id: string | null;
  // core.journal_entry() only: its reversal waits as a draft, in any month
  reversal_waiting?: boolean;
};
export type Month = {
  as_of: IsoDate; from: IsoDate; to: IsoDate; journals: { code: string; label: string; count: number }[]; count: number;
  drafts: number; debit: Amount; credit: Amount; balanced: boolean; rows: Row[];
  // F3.23: the live drafts of other months, by date
  others: Row[];
};

/** F3.26: the invoice another screen opens Invoices on, a credit note too. */
export type ToInvoice = { invoice: string };

export const WEEKDAYS = [msg('Mon'), msg('Tue'), msg('Wed'), msg('Thu'), msg('Fri'), msg('Sat'), msg('Sun')] as const;

// F3.14, P9.6: the entries whose reversal this session validated, until each first shows; kept across screens, dropped
// with the session (F1.5)
let strikes: { epoch: number; keys: Set<string> } = { epoch: -1, keys: new Set() };
export function pendingStrikes(): Set<string> {
  if (strikes.epoch !== currentEpoch()) strikes = { epoch: currentEpoch(), keys: new Set() };
  return strikes.keys;
}

/** F3.14, P9.6: the strike of a reversed entry; it plays the first time the entry shows after its reversal was validated,
 * and only then: shown again, or under reduced motion, it is drawn at once. */
function Strike({ entry }: { entry: string }) {
  const [play] = useState(() => pendingStrikes().has(entry));
  useEffect(() => { pendingStrikes().delete(entry); }, [entry]);
  return <i className={play ? 'strike play' : 'strike'} aria-hidden="true"></i>;
}

export function dayOf(d: IsoDate): number {
  return Number(d.slice(8, 10));
}

/** 0 for Monday … 6 for Sunday, of a day of the month that starts on `from`. */
export function weekday(from: IsoDate, day: number): number {
  const [y, m] = from.split('-').map(Number) as [number, number];
  return (new Date(Date.UTC(y, m - 1, day)).getUTCDay() + 6) % 7;
}

/** F3.18: an entry shows its number; a draft has none yet, so its piece reference. */
export const piece = (r: Row) => (r.kind === 'entry' ? r.number : r.piece_ref) ?? '';

/** F3.14: a bar of the strip, its height drawn from the row's larger side, as the mockup draws it (P8.3: for drawing only). */
export function barHeight(a: Amount): string {
  return `${Math.max(8, Math.round(Math.sqrt(Number(centsForDrawing(a)) / 100) / 1.6))}px`;
}

/** F3.19: the opening entries carry every party, so they show none and need no receipt. */
export const isOpening = (r: Row) => r.journal === 'AN';

/** F3.14: a row as the week lists it, picked by its button; `stamp`: its place among the stamps of a validation (P9.6). */
export function Item({ r, picked, stamp, onPick }: { r: Row; picked: boolean; stamp: number | null; onPick: () => void }) {
  const struck = r.reversed_by !== null;
  return (
    <button type="button" className={r.kind === 'draft' ? 'item draft' : 'item'} aria-pressed={picked} onClick={onPick}>
      <b className={struck ? 'item-piece struck' : 'item-piece'}>{piece(r)}</b>
      <span className="item-text"><span className="item-party">{isOpening(r) ? '' : r.party ?? ''}</span> <span className="item-label">{r.label}</span></span>
      {struck ? <Strike entry={r.key} /> : null}
      <span className={struck ? 'item-amt struck' : 'item-amt'}>
        {stamp !== null ? (
          <span className="mini" ref={(el) => { el?.style.setProperty('--delay', `${stamp * 0.22}s`); }}>{r.checker ? initials(r.checker) : ''}</span>
        ) : null}{formatAmount(r.amount)}
      </span>
    </button>
  );
}

/** The line that takes the focus after a T: the one it was opened from, or (`line` null) the first on the account. */
export type Back = { no: string; line: number | null } | null;

/** The lines of a row, debits first, as the panel lists them; with `onAccount`, a line's account opens its T (F3.6). */
export function LineRows({ lines, back = null, onAccount }: { lines: Line[]; back?: Back; onAccount?: (no: string, line: number) => void }) {
  const all = lines.map((l, i) => ({ l, i }));
  const debits = all.filter(({ l }) => !isZero(l.debit));
  const credits = all.filter(({ l }) => !isZero(l.credit));
  const focus = back === null ? undefined : back.line ?? [...debits, ...credits].find(({ l }) => l.account_no === back.no)?.i;
  const name = (l: Line, i: number) => {
    const text = <>{`${l.account_no} `}<span className="line-account">{l.account}</span></>;
    return onAccount
      ? <button type="button" className="line-name" autoFocus={focus === i} onClick={() => { onAccount(l.account_no, i); }}>{text}</button>
      : <span className="line-name">{text}</span>;
  };
  return (
    <>
      {debits.map(({ l, i }) => (
        <div key={`d${i}`} className="line">
          {name(l, i)}
          <span className="line-amt">{formatAmount(l.debit)}</span><span></span>
        </div>
      ))}
      {credits.map(({ l, i }) => (
        <div key={`c${i}`} className="line">
          {name(l, i)}
          <span></span><span className="line-amt">{formatAmount(l.credit)}</span>
        </div>
      ))}
    </>
  );
}
