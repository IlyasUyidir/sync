import { useState } from 'react';
import { Link } from 'react-router';
import { formatAmount, formatDate, isZero } from '../../core/format';
import type { At } from '../../core/journal/JournalScreen';
import { firstName } from '../../core/session/session';
import { Paper } from '../../core/viewer/Paper';
import type { Coming, Opened } from './desk';
import { Papers } from './Papers';
import { Books, day, DiscardCard, Head, Law, Mark, OwnLife, Stage, Sums, where } from './Sheet';
import { msg, tr } from '../../core/lang';

/** F4.79: what the paper of a sale says, as it was sent; a purchase without its paper in the books is written the same way. */
function Written({ o }: { o: Opened }) {
  const sale = o.kind === 'sale';
  const to = sale ? o.party : o.company;
  const cut = o.items.some((i) => i.discount_pct !== '0');
  return (
    <div className="nv-paper">
      <Head from={sale ? o.company : o.party} number={o.number ?? tr('Invoice')} under={o.entry || !sale ? day(o.date) : tr('number given once validated')} />
      <div className="nv-who">
        <div className="nv-g"><span className="nv-l">{tr('Customer')}</span><b className="nv-to">{to.name}</b><p className="nv-sub">{to.ice ? tr`ICE ${to.ice}` : tr('No ICE')}<br />{where(to)}</p></div>
        <div className="nv-d"><span className="nv-l">{tr('Due')}</span><b className="nv-to">{day(o.due)}</b></div>
      </div>
      <table className="nv-t read">
        <thead><tr><th scope="col" className="nv-c1">{tr('What')}</th><th scope="col" className="nv-c2 r">{tr('Quantity')}</th><th scope="col" className="nv-c3 r">{tr('Price')}</th>{cut ? <th scope="col" className="nv-c2 r">{tr('Discount')}</th> : null}
          <th scope="col" className="nv-c4">TVA</th><th scope="col" className="nv-c5 r">{tr('Before TVA')}</th></tr></thead>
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

const WAITS: Record<string, string> = { draft: msg('Not submitted'), submitted: msg('Waits for a stamp'), rejected: msg('Sent back'), discarded: msg('Discarded') };

/** F4.86: a payment or a credit note on its way to it; its maker takes a credit note up again, the Journal shows any other. */
function Way({ w, onCredit }: { w: Coming; onCredit: ((id: string) => void) | null }) {
  const name = w.piece_ref ?? tr('Draft');
  const { credit_id } = w;
  const state = tr(WAITS[w.status] ?? '');
  return (
    <div className="nv-e way"><div>
      {credit_id !== null && onCredit && w.mine && w.status !== 'submitted' ? <button type="button" onClick={() => { onCredit(credit_id); }}>{name}</button>
        : <Link to="/journal" state={{ row: `d${w.draft_id}`, date: w.date } satisfies At}>{name}</Link>}
      <span>{formatAmount(w.amount)}</span></div>
      <small>{`${w.kind === 'credit' ? tr('Credit note, ') : ''}${w.kind === 'credit' ? state.toLowerCase() : state}`}</small></div>
  );
}

/** F4.79: one invoice opened, read only: its bar, its paper, what it booked or what is left of it. `onPay`, `onCredit`: for the accountant (F4.81, F4.84);
 * `onSubmit`, `onDiscard`: a purchase's draft, for its maker (F4.87). */
export function InvoiceView({ o, busy, pinged, onRemind, onWithdraw, onPay, onCredit, onSubmit, onDiscard }: {
  o: Opened; busy: boolean; pinged: boolean; onRemind: (() => void) | null; onWithdraw: (() => void) | null; onPay: (() => void) | null;
  onCredit: ((id: string | null) => void) | null; onSubmit: (() => void) | null; onDiscard: ((reason: string) => void) | null;
}) {
  const [discarding, setDiscarding] = useState(false);
  const sale = o.kind === 'sale';
  const left = o.document_id ? <Paper key={o.document_id} id={o.document_id} name={o.number ?? tr('Invoice')} foot="" /> : <Written o={o} />;
  const paid = o.open !== null && isZero(o.open);
  const status = o.reversed ? tr('Reversed') : tr(WAITS[o.draft.status] ?? '');
  const middle = o.entry && !o.reversed ? (
    <>
      {o.leaving ? <Mark is="waits" label={tr('Its reversal waits')} /> : <Mark is={paid ? 'same' : o.late === null ? 'open' : 'differs'} label={paid ? (isZero(o.settled) ? tr('Credited') : tr('Paid')) : tr`${formatAmount(o.open ?? o.ttc)} left`} />}
      {/* F4.35 */}
      {onPay && !paid && !o.leaving ? <button type="button" className="nv-act" disabled={busy} onClick={onPay}>{tr('Record payment')}</button> : null}
      {onRemind ? <button type="button" className={onPay ? 'nv-gh' : 'nv-act'} disabled={busy} onClick={onRemind}>{tr('Remind')}</button> : null}
      {sale && o.late !== null && o.reminded ? <span className="nv-say waits">{tr('Reminded today')}{pinged ? <span className="iv-ping" aria-hidden="true"><i className="wave"></i><i className="wave"></i><i className="wave"></i></span> : null}</span> : null}
      {onCredit && o.creditable ? <button type="button" className="nv-gh" disabled={busy} onClick={() => { onCredit(null); }}>{tr('Credit note')}</button> : null}
    </>
  ) : (
    <>
      <Mark is="waits" label={status} />
      {onSubmit ? <button type="button" className="nv-act" disabled={busy} onClick={onSubmit}>{o.draft.status === 'rejected' ? tr('Submit again') : tr('Submit')}</button> : null}
      {onDiscard ? <button type="button" className="nv-gh" disabled={busy} onClick={() => { setDiscarding(true); }}>{tr('Discard')}</button> : null}
      {onWithdraw ? <button type="button" className="nv-act" disabled={busy} onClick={onWithdraw}>{tr('Withdraw')}</button> : null}
      <Link className="nv-gh" to="/journal" state={(o.entry ? { row: `e${o.entry.id}`, date: o.entry.date } : { row: `d${o.draft.id}`, date: o.posting_date }) satisfies At}>{tr('Open in Journal')}</Link>
    </>
  );
  const right = o.entry && !o.reversed ? (
    <article className="nv-card solid" aria-label={tr('What is left')}>
      <h3>{sale ? tr`What ${o.party.name} owes on it` : tr`What you owe ${o.party.name} on it`}</h3>
      <p>{tr('A number opens it in the Journal')}</p>
      <div className="nv-t2 short" role="group" aria-label={tr('Invoiced and paid')}>
        <div><em>{tr('Invoiced')}</em><div className="nv-e"><div><Link to="/journal" state={{ row: `e${o.entry.id}`, date: o.entry.date } satisfies At}>{o.entry.ref}</Link><span>{formatAmount(o.ttc)}</span></div><small>{day(o.entry.date)}</small></div></div>
        <i aria-hidden="true"></i>
        <div><em>{tr('Paid')}</em>{o.settled_by.map((s) => (
          <div key={`${s.entry_id}`} className="nv-e"><div><Link to="/journal" state={{ row: `e${s.entry_id}`, date: s.entry_date } satisfies At}>{s.ref}</Link><span>{formatAmount(s.amount)}</span></div>
            <small>{`${formatDate(s.date)}, ${s.letter === null ? tr('credit note') : tr`letter ${s.letter}`}`}</small></div>
        ))}{o.waiting.map((w) => <Way key={w.draft_id} w={w} onCredit={onCredit} />)}</div>
      </div>
      <div className={o.late === null ? 'nv-rest even' : 'nv-rest'}><span>{tr('Left to pay')}</span><b>{formatAmount(o.open ?? o.ttc)}</b></div>
    </article>
  ) : discarding && onDiscard ? <DiscardCard busy={busy} refused={null} onCancel={() => { setDiscarding(false); }} onDiscard={onDiscard} /> : (
    <article className="nv-card" aria-label={tr('What it books')}>
      <h3>{o.reversed ? tr('What it had booked') : tr('What it books')}</h3>
      <p>{tr`${sale ? tr('Sales') : tr('Purchases')} journal, ${day(o.posting_date)}, by ${firstName(o.draft.maker)}`}</p>
      <Books lines={o.lines} />
    </article>
  );
  return <Stage label={o.number ?? o.piece_ref ?? tr('Invoice')} life={<OwnLife o={o} />} left={left} middle={middle} right={sale && o.number !== null ? <>{right}<Papers id={o.id} /></> : right} />;
}
