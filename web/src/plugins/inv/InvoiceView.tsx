import { Link } from 'react-router';
import { formatAmount, formatDate, isZero, plural } from '../../core/format';
import type { At } from '../../core/journal/JournalScreen';
import { firstName } from '../../core/session/session';
import { Paper } from '../../core/viewer/Paper';
import type { Opened } from './desk';
import { Books, day, Head, Law, Life, Mark, Stage, Sums, where } from './Sheet';
import { lifeOf, share } from './timeline';

/** F4.79: what the paper of a sale says, as it was sent; a purchase without its paper in the books is written the same way. */
function Written({ o }: { o: Opened }) {
  const sale = o.kind === 'sale';
  const to = sale ? o.party : o.company;
  const cut = o.items.some((i) => i.discount_pct !== '0');
  return (
    <div className="nv-paper">
      <Head from={sale ? o.company : o.party} number={o.number ?? 'Invoice'} under={o.entry || !sale ? day(o.date) : 'number given once validated'} />
      <div className="nv-who">
        <div className="nv-g"><span className="nv-l">Customer</span><b className="nv-to">{to.name}</b><p className="nv-sub">{to.ice ? `ICE ${to.ice}` : 'No ICE'}<br />{where(to)}</p></div>
        <div className="nv-d"><span className="nv-l">Due</span><b className="nv-to">{day(o.due)}</b></div>
      </div>
      <table className="nv-t read">
        <thead><tr><th scope="col" className="nv-c1">What</th><th scope="col" className="nv-c2 r">Quantity</th><th scope="col" className="nv-c3 r">Price</th>{cut ? <th scope="col" className="nv-c2 r">Discount</th> : null}
          <th scope="col" className="nv-c4">TVA</th><th scope="col" className="nv-c5 r">Before TVA</th></tr></thead>
        <tbody>{o.items.map((i, n) => (
          <tr key={n}><td>{i.description}</td><td className="r">{i.quantity.replace('.', ',')}</td><td className="r">{formatAmount(i.unit_price)}</td>
            {cut ? <td className="r">{i.discount_pct === '0' ? '' : `${i.discount_pct.replace('.', ',')} %`}</td> : null}<td>{i.tva_code}</td><td className="r">{formatAmount(i.ht)}</td></tr>
        ))}</tbody>
      </table>
      <div className="nv-end"><p className="nv-words">{o.notes}</p><Sums ht={o.ht} taxes={o.taxes} ttc={o.ttc} /></div>
      {sale ? <Law c={o.company} /> : null}
    </div>
  );
}

const WAITS: Record<string, string> = { draft: 'Not submitted', submitted: 'Waits for a stamp', rejected: 'Sent back', discarded: 'Discarded' };

/** F4.79: one invoice opened, read only: its bar, its paper, what it booked or what is left of it. */
export function InvoiceView({ o, busy, pinged, onRemind, onWithdraw }: { o: Opened; busy: boolean; pinged: boolean; onRemind: (() => void) | null; onWithdraw: (() => void) | null }) {
  const sale = o.kind === 'sale';
  const letters = o.settled_by.flatMap((s) => (s.letter === null ? [] : [{ letter: s.letter, date: s.date, amount: s.amount }]));
  const l = lifeOf({ date: o.date, due: o.due, as_of: o.as_of, late: o.late, dots: letters.map((d) => d.date) });
  const life = (
    <Life made={day(o.date)} dueOn={day(o.due)} dueNote={o.entry ? ' due' : o.days === o.terms ? ` due, their ${o.terms} days` : ` due, in ${o.days} days`}
      bar={o.entry ? { due: l.due, end: l.end, paid: o.total ? share(o.settled, o.total) : 0, late: o.late === null ? null : `${plural(o.late, 'day', 'days')} late`, dots: letters.map((d) => ({ ...d, x: l.at(d.date) })) } : null} />
  );
  const left = o.document_id ? <Paper key={o.document_id} id={o.document_id} name={o.number ?? 'Invoice'} foot="" /> : <Written o={o} />;
  const paid = o.open !== null && isZero(o.open);
  const status = o.reversed ? 'Reversed' : WAITS[o.draft.status] ?? '';
  const middle = o.entry && !o.reversed ? (
    <>
      <Mark is={paid ? 'same' : o.late === null ? 'open' : 'differs'} label={paid ? (isZero(o.settled) ? 'Credited' : 'Paid') : `${formatAmount(o.open ?? o.ttc)} left`} />
      {onRemind ? <button type="button" className="nv-act" disabled={busy} onClick={onRemind}>Remind</button> : null}
      {sale && o.late !== null && o.reminded ? <span className="nv-say waits">Reminded today{pinged ? <span className="iv-ping" aria-hidden="true"><i className="wave"></i><i className="wave"></i><i className="wave"></i></span> : null}</span> : null}
    </>
  ) : (
    <>
      <Mark is="waits" label={status} />
      {onWithdraw ? <button type="button" className="nv-act" disabled={busy} onClick={onWithdraw}>Withdraw</button> : null}
      <Link className="nv-gh" to="/journal" state={(o.entry ? { row: `e${o.entry.id}`, date: o.entry.date } : { row: `d${o.draft.id}`, date: o.posting_date }) satisfies At}>Open in Journal</Link>
    </>
  );
  const right = o.entry && !o.reversed ? (
    <article className="nv-card solid" aria-label="What is left">
      <h3>{sale ? `What ${o.party.name} owes on it` : `What you owe ${o.party.name} on it`}</h3>
      <p>A number opens it in the Journal</p>
      <div className="nv-t2 short" role="group" aria-label="Invoiced and paid">
        <div><em>Invoiced</em><div className="nv-e"><div><Link to="/journal" state={{ row: `e${o.entry.id}`, date: o.entry.date } satisfies At}>{o.entry.ref}</Link><span>{formatAmount(o.ttc)}</span></div><small>{day(o.entry.date)}</small></div></div>
        <i aria-hidden="true"></i>
        <div><em>Paid</em>{o.settled_by.map((s) => (
          <div key={`${s.entry_id}`} className="nv-e"><div><Link to="/journal" state={{ row: `e${s.entry_id}`, date: s.entry_date } satisfies At}>{s.ref}</Link><span>{formatAmount(s.amount)}</span></div>
            <small>{`${formatDate(s.date)}, ${s.letter === null ? 'credit note' : `letter ${s.letter}`}`}</small></div>
        ))}</div>
      </div>
      <div className={o.late === null ? 'nv-rest even' : 'nv-rest'}><span>Left to pay</span><b>{formatAmount(o.open ?? o.ttc)}</b></div>
    </article>
  ) : (
    <article className="nv-card" aria-label="What it books">
      <h3>{o.reversed ? 'What it had booked' : 'What it books'}</h3>
      <p>{`${sale ? 'Sales' : 'Purchases'} journal, ${day(o.posting_date)}, by ${firstName(o.draft.maker)}`}</p>
      <Books lines={o.lines} />
    </article>
  );
  return <Stage label={o.number ?? o.piece_ref ?? 'Invoice'} life={life} left={left} middle={middle} right={right} />;
}
