import { useState } from 'react';
import { useRpc } from '../../core/api/useRpc';
import { centsForDrawing, formatAmount, formatDate, isZero, monthName, type Amount, type IsoDate } from '../../core/format';
import { vars } from '../../core/page/stage';
import { tr } from '../../core/lang';

/** F7.34: rep.ledger_months(). */
type Months = { debit: Amount; credit: Amount; months: { starts_on: IsoDate; day: IsoDate; debit: Amount; credit: Amount; balance: Amount; lines: number }[] };
type Line = { entry_id: number | string | null; ref: string | null; entry_date: IsoDate; label: string; party_name: string | null; line_no: number; debit: Amount | null; credit: Amount | null; balance: Amount };
const MOST = 500;
const WIDE = 280;

const cents = (a: Amount) => Number(centsForDrawing(a));
/** How long a bar is, the longest month taking all the room there is; for drawing only (P8.3). */
export const wide = (a: Amount, top: number) => (isZero(a) ? 0 : Math.max(3, Math.round((Math.abs(cents(a)) / Math.max(top, 1)) * WIDE)));
const shown = (a: Amount | null) => (a === null || isZero(a) ? '' : formatAmount(a));
/** A balance on the credit side says so. */
const left = (a: Amount) => { const t = formatAmount(a); return t.startsWith('−') ? <>{t.slice(1)}<small>C</small></> : t; };

/** What moved on one side: its amount, and a bar from the balance outwards. */
function Moved({ a, top }: { a: Amount | null; top: number }) {
  return <><span>{shown(a)}</span><i aria-hidden="true" ref={vars({ '--w': `${a === null ? 0 : wide(a, top)}px` })}></i></>;
}

/** F7.4: the lines of a month, asked for as it opens. */
function Lines({ no, from, day, top }: { no: string; from: IsoDate; day: IsoDate; top: number }) {
  // F7.4 gives the sub-accounts too: each has its own page (F7.33)
  const all = useRpc<{ count: number; rows: Line[] }>('rep', 'ledger_lines', { account_from: no, account_to: no, date_from: from, date_to: day, exact: true, most: MOST });
  if (!all) return <div className="rp-line" aria-busy="true"></div>;
  return (
    <>
      {all.rows.filter((l) => l.entry_id !== null).map((l) => {
        const said = <span className="rp-said" title={`${l.ref ?? ''} ${l.label}`}>{`${formatDate(l.entry_date).slice(0, 5)}  ${l.ref ?? ''}  ${l.party_name ?? l.label}`}</span>;
        const out = l.credit !== null && !isZero(l.credit);
        return (
          <div key={`${l.entry_id ?? ''}-${l.line_no}`} className="rp-line">
            <span>{out ? null : said}<Moved a={l.debit} top={top} /></span><span>{left(l.balance)}</span><span><Moved a={l.credit} top={top} />{out ? said : null}</span>
          </div>
        );
      })}
      {all.count > MOST ? <p className="rp-more">{tr`The first ${MOST} of ${all.count} lines: the file holds them all.`}</p> : null}
    </>
  );
}

/** F7.34: one account from the year's start to a day: what went in on one side, out on the other, and what was left between them, month by month. */
export function Ledger({ no, from, day }: { no: string; from: IsoDate; day: IsoDate }) {
  const answer = useRpc<Months>('rep', 'ledger_months', { account_no: no, date_from: from, date_to: day });
  const [last, setLast] = useState(answer);
  if (answer && answer !== last) setLast(answer);
  const all = answer ?? last;
  // the last month that moved is open at first
  const [open, setOpen] = useState<IsoDate | null | undefined>(undefined);
  if (!all) return <section className="st-card rp-ledger" aria-busy="true" aria-label={tr`Ledger of ${no}`}></section>;
  const top = Math.max(1, ...all.months.flatMap((m) => [cents(m.debit), cents(m.credit)]));
  const on = open === undefined ? all.months.findLast((m) => m.lines > 0)?.starts_on ?? null : open;
  // money goes in and out of a bank or a cash account; any other is debited and credited
  const names = no.startsWith('5') ? [tr('In'), tr('Out')] : [tr('Debit'), tr('Credit')];
  return (
    <section className="st-card rp-ledger" aria-label={tr`Ledger of ${no}`}>
      <i className="rp-spine" aria-hidden="true"></i>
      <div className="rp-ends">
        <span>{names[0]}<b>{formatAmount(all.debit)}</b></span><span>{tr('Balance')}</span><span><b>{formatAmount(all.credit)}</b>{names[1]}</span>
      </div>
      {all.months.map((m) => (
        <div key={m.starts_on}>
          <button type="button" className="rp-month" aria-expanded={m.starts_on === on} disabled={m.lines === 0} onClick={() => { setOpen(m.starts_on === on ? null : m.starts_on); }}>
            <span><b>{monthName(m.starts_on)}</b><Moved a={m.debit} top={top} /></span><strong>{left(m.balance)}</strong><span><Moved a={m.credit} top={top} /></span>
          </button>
          {m.starts_on === on && m.lines > 0 ? <Lines no={no} from={m.starts_on < from ? from : m.starts_on} day={m.day} top={top} /> : null}
        </div>
      ))}
    </section>
  );
}
