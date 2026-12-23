import { useState } from 'react';
import { useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, isZero, type Amount, type IsoDate } from '../../core/format';
import { BackIcon, EqualsIcon } from '../../core/icons';

type Row = { account_no: string | null; label: string; opening: Amount; debit: Amount; credit: Amount; closing: Amount };
type Line = { account_no: string; entry_id: number | string | null; ref: string | null; entry_date: IsoDate; label: string; party_name: string | null; line_no: number; debit: Amount | null; credit: Amount | null; balance: Amount };

/** A balance with its side: 1 200,00 D. */
export const sided = (a: Amount) => { const t = formatAmount(a); return isZero(a) ? t : t.startsWith('−') ? `${t.slice(1)} C` : `${t} D`; };
const shown = (a: Amount | null) => (a === null || isZero(a) ? '' : formatAmount(a));

/** F7.31: the exact accounts with their movements since the year's start; one opens on its lines (F7.4). */
export function Trial({ open, onLeave, year, from, day, drafts, title }: { open: { no: string; label: string } | null; onLeave: () => void; year: number; from: IsoDate; day: IsoDate; drafts: boolean; title: string }) {
  const rows = useRpc<Row[]>('rep', 'trial_balance', { year_id: year, date_from: from, date_to: day, level: 'full', with_drafts: drafts });
  const [last, setLast] = useState(rows);
  if (rows && rows !== last) setLast(rows);
  const [account, setAccount] = useState(open);
  const list = rows ?? last;
  if (!list) return <section className="rp-trial" aria-busy="true" aria-label="Trial balance"></section>;
  if (account) return <Ledger no={account.no} label={account.label} from={from} day={day} drafts={drafts} onBack={() => { setAccount(null); onLeave(); }} />;
  const total = list.find((r) => r.account_no === null);
  return (
    <section className="rp-trial" aria-label="Trial balance">
      <div className="rp-scroll">
        <table>
          <caption className="rp-hidden">{title}</caption>
          <thead><tr><th scope="col">Account</th><th scope="col"></th><th scope="col" className="r">Debit</th><th scope="col" className="r">Credit</th><th scope="col" className="r">Balance</th></tr></thead>
          <tbody>{list.filter((r) => r.account_no !== null).map((r) => (
            <tr key={r.account_no}><td><button type="button" aria-label={`Open the ledger of ${r.account_no ?? ''} ${r.label}`} onClick={() => { setAccount({ no: r.account_no ?? '', label: r.label }); }}>{r.account_no}</button></td>
              <td>{r.label}</td><td className="r">{formatAmount(r.debit)}</td><td className="r">{formatAmount(r.credit)}</td><td className="r">{sided(r.closing)}</td></tr>
          ))}</tbody>
        </table>
      </div>
      {total ? <div className="rp-sum"><span>{formatAmount(total.debit)}</span><span role="img" aria-label="Debit equals credit"><EqualsIcon size={18} stroke="2.4" /></span><span>{formatAmount(total.credit)}</span></div> : null}
    </section>
  );
}

const MOST = 500;

function Ledger({ no, label, from, day, drafts, onBack }: { no: string; label: string; from: IsoDate; day: IsoDate; drafts: boolean; onBack: () => void }) {
  // F7.4 gives the sub-accounts too: each has its own row here (F7.33)
  const all = useRpc<{ count: number; rows: Line[] }>('rep', 'ledger_lines', { account_from: no, account_to: no, date_from: from, date_to: day, exact: true, most: MOST });
  const lines = all?.rows.filter((l) => l.entry_id !== null || !isZero(l.balance));
  return (
    <section className="rp-trial" aria-label={`Ledger of ${no}`} aria-busy={lines === undefined}>
      <div className="rp-back"><button type="button" className="j-out" onClick={onBack}><BackIcon />Trial balance</button><h2>{`${no} ${label}`}</h2>{drafts ? <span className="rp-preview" role="note">Validated entries only</span> : null}</div>
      <div className="rp-scroll">
        <table>
          <thead><tr><th scope="col">Date</th><th scope="col">Entry</th><th scope="col">Label</th><th scope="col" className="r">Debit</th><th scope="col" className="r">Credit</th><th scope="col" className="r">Balance</th></tr></thead>
          <tbody>{(lines ?? []).map((l) => (
            <tr key={`${l.entry_id ?? 'opening'}-${l.line_no}`}><td className="soft">{formatDate(l.entry_date)}</td><td>{l.ref ?? ''}</td><td>{l.party_name === null ? l.label : `${l.label}, ${l.party_name}`}</td><td className="r">{shown(l.debit)}</td><td className="r">{shown(l.credit)}</td><td className="r">{sided(l.balance)}</td></tr>
          ))}</tbody>
        </table>
      </div>
      {all && all.count > MOST ? <p className="rp-more">{`The first ${MOST} of ${all.count} lines: the file holds them all.`}</p> : null}
    </section>
  );
}
