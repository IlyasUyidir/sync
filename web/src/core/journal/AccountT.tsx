import { formatAmount, formatDate, monthName, type Amount, type IsoDate } from '../format';
import { BackIcon } from '../icons';
import { tr } from '../lang';

type Side = 'debit' | 'credit';
export type Movement = {
  key: string; entry_id: number | string; entry_key: string; ref: string | null; date: IsoDate; label: string; side: Side; amount: Amount;
};
// F3.6: core.account_month(), as the caller reads it.
export type AccountMonth = {
  account_no: string; account: string; from: IsoDate; to: IsoDate; opening: Amount; opening_side: Side | null; debit: Amount;
  credit: Amount; closing: Amount; closing_side: Side | null; count: number; lines: Movement[];
};

/** F3.6: one account over a month, drawn as a T: its opening balance on its side, its movements, each opening its entry,
 * their totals and the closing balance; `from` names the row it was opened from, which Back shows again. */
export function AccountT({ a, from, onBack, onPick, onList }: {
  a: AccountMonth; from: string; onBack: () => void; onPick: (m: Movement) => void; onList: () => void;
}) {
  const month = monthName(a.from);
  const side = (s: Side) => (
    <div role="group" className="t-side" aria-label={s === 'debit' ? tr('Debit') : tr('Credit')}>
      {a.opening_side === s ? <div className="t-item t-open"><span>{tr('opening')}</span><b>{formatAmount(a.opening)}</b></div> : null}
      {a.lines.filter((l) => l.side === s).map((l) => (
        <button key={l.key} type="button" className="t-item" title={l.label} onClick={() => { onPick(l); }}>
          <span>{`${l.date.slice(8, 10)} ${l.ref ?? ''}`}</span> <b>{formatAmount(l.amount)}</b>
        </button>
      ))}
    </div>
  );
  return (
    <article className="sel-card" aria-label={tr`Account ${a.account_no}`}>
      <button type="button" className="t-link t-back" aria-label={tr`Back to ${from}`} autoFocus onClick={onBack}><BackIcon />{from}</button>
      <div className="sel-head"><h2 className="sel-party">{`${a.account_no} ${a.account}`}</h2></div>
      <div className="sel-meta mono"><span>{formatDate(a.from)}</span><span>{formatDate(a.to)}</span></div>
      <div className="t-top mono" aria-hidden="true"><span>{tr('debit')}</span><span>{tr('credit')}</span></div>
      <div className="t-body mono">{side('debit')}{side('credit')}</div>
      {a.count > a.lines.length ? (
        <button type="button" className="t-link t-more" onClick={onList}>{tr`First ${a.lines.length} of ${a.count}: all in the List`}</button>
      ) : null}
      <div className="t-sum mono">
        <span><small>{month}</small>{formatAmount(a.debit)}</span><span><small>{month}</small>{formatAmount(a.credit)}</span>
      </div>
      <div className="t-close"><span>{tr('Closing')}</span> <b>{formatAmount(a.closing)}</b>{a.closing_side ? <span>{` ${a.closing_side}`}</span> : null}</div>
    </article>
  );
}
