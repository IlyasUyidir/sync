import { useState } from 'react';
import { useRpc } from '../../core/api/useRpc';
import { formatAmount, isZero, type Amount, type IsoDate } from '../../core/format';
import { EqualsIcon, NotEqualsIcon } from '../../core/icons';
import { tr } from '../../core/lang';

type Row = { account_no: string | null; label: string; opening: Amount; debit: Amount; credit: Amount; closing: Amount };

/** A balance with its side: 1 200,00 D. */
export const sided = (a: Amount) => { const t = formatAmount(a); return isZero(a) ? t : t.startsWith('−') ? `${t.slice(1)} C` : `${t} D`; };

/** F7.31: the exact accounts with their movements since the year's start; one opens on its months (F7.34). */
export function Trial({ onOpen, year, from, day, drafts, title }: { onOpen: (account: { no: string; label: string }) => void; year: number; from: IsoDate; day: IsoDate; drafts: boolean; title: string }) {
  const rows = useRpc<Row[]>('rep', 'trial_balance', { year_id: year, date_from: from, date_to: day, level: 'full', with_drafts: drafts });
  const [last, setLast] = useState(rows);
  if (rows && rows !== last) setLast(rows);
  const list = rows ?? last;
  if (!list) return <section className="rp-trial" aria-busy="true" aria-label={tr('Trial balance')}></section>;
  const total = list.find((r) => r.account_no === null);
  // a draft may not balance yet: the two sums as they are written
  const even = total !== undefined && formatAmount(total.debit) === formatAmount(total.credit);
  return (
    <section className="rp-trial" aria-label={tr('Trial balance')}>
      <div className="rp-scroll">
        <table>
          <caption className="rp-hidden">{title}</caption>
          <thead><tr><th scope="col">{tr('Account')}</th><th scope="col"></th><th scope="col" className="r">{tr('Debit')}</th><th scope="col" className="r">{tr('Credit')}</th><th scope="col" className="r">{tr('Balance')}</th></tr></thead>
          <tbody>{list.filter((r) => r.account_no !== null).map((r) => (
            <tr key={r.account_no}><td><button type="button" aria-label={tr`Open the ledger of ${r.account_no ?? ''} ${r.label}`} onClick={() => { onOpen({ no: r.account_no ?? '', label: r.label }); }}>{r.account_no}</button></td>
              <td>{r.label}</td><td className="r">{formatAmount(r.debit)}</td><td className="r">{formatAmount(r.credit)}</td><td className="r">{sided(r.closing)}</td></tr>
          ))}</tbody>
        </table>
      </div>
      {total ? <div className="rp-sum"><span>{formatAmount(total.debit)}</span>{even ? <span role="img" aria-label={tr('Debit equals credit')}><EqualsIcon size={18} stroke="2.4" /></span> : <span className="ne" role="img" aria-label={tr('Debit differs from credit')}><NotEqualsIcon size={18} /></span>}<span>{formatAmount(total.credit)}</span></div> : null}
    </section>
  );
}
