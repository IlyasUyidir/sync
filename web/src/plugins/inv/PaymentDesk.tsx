import { useState } from 'react';
import { act, type Outcome } from '../../core/api/action';
import { currentEpoch, rpc, uuidOf } from '../../core/api/client';
import { peek, useRpc } from '../../core/api/useRpc';
import { formatAmount, isZero, plural } from '../../core/format';
import { asRead, Cell } from '../../core/journal/DraftEditor';
import { amountArg, dateArg } from '../../core/journal/JournalList';
import { useCheck } from '../../core/journal/useCheck';
import type { Opened } from './desk';
import { changePayment, dropPayment, METHODS, newPayment, paymentOf, usePayments, type Paid, type PaymentForm, type PaymentTold, type TypedPayment } from './settle';
import { Attach, Books, day, Head, Mark, OwnLife, Problems, Stage } from './Sheet';
import { tr } from '../../core/lang';

export const PAY = 'inv-pay';
export const PAY_SAVE = 'inv-pay-save';

/** F4.81: money received or paid, typed on the paper it is, over the open invoices of the party. `onDone`: back to the invoice it was opened on. */
export function PaymentDesk({ o, outcome, busy, onDone }: { o: Opened; outcome: Outcome; busy: boolean; onDone: () => void }) {
  const form = useRpc<PaymentForm>('inv', 'payment_form', { invoice_id: o.id });
  const typed = usePayments().get(o.id);
  if (!form) return <section className="nv nv-wait" aria-busy="true" aria-label={tr('Opening')}></section>;
  return <Payment key={o.id} o={o} form={form} typed={typed ?? newPayment(form)} outcome={outcome} busy={busy} onDone={onDone} />;
}

function Payment({ o, form, typed, outcome, busy, onDone }: { o: Opened; form: PaymentForm; typed: TypedPayment; outcome: Outcome; busy: boolean; onDone: () => void }) {
  const sale = o.kind === 'sale';
  // F1.13: what an action refused before it opened is not said again here
  const [before] = useState(outcome);
  const refusedNow = outcome === before ? null : outcome.refused;
  const sending = outcome.busy && [PAY, PAY_SAVE].includes(outcome.action);
  const read = paymentOf(typed, o.id);
  const check = useCheck<PaymentTold>('payment_check', JSON.stringify({ payment: read.payment }), busy, 'inv');
  const told = check.answer;
  const old = told !== null && !check.fresh;
  const change = (more: Partial<TypedPayment>) => { if (!sending) changePayment(o.id, (t) => ({ ...t, ...more }), typed); };
  const line = (id: string, l: { pay: boolean; amount: string | null }) => { change({ lines: { ...typed.lines, [id]: l } }); };
  const method = METHODS.find((m) => m.key === typed.method);
  const proof = method?.proof ?? null;
  // F4.27: a proof not typed yet is still to type, not to fix
  const problems = (told?.problems ?? []).filter((p) => p.code !== 'SYNC-INV-13');
  const blocked = check.refused !== null || problems.some((p) => p.severity === 'block');
  const nothing = told !== null && isZero(told.placed);
  const ready = read.whole && told !== null && check.fresh && !blocked && !nothing && !busy;
  const journals = form.journals.filter((j) => (j.kind === 'cash') === (typed.method === 'cash'));
  const made = dateArg(typed.date);

  // F4.81, P8.4: one draft, of what the database told; then, submitted, its submit. A refused submit leaves the draft on its way (F4.86).
  const send = (submit: boolean) => {
    if (!ready || told === null) return;
    const session = currentEpoch();
    let id = '';
    void act(submit ? PAY : PAY_SAVE, [
      async () => {
        id = uuidOf(await rpc<unknown>('inv', 'payment_draft', {
          party_id: o.party.id, allocate: told.invoices.filter((i) => !isZero(i.pays)).map((i) => ({ invoice_id: i.id, amount: i.pays })), method: typed.method,
          reference: proof === null ? null : typed.reference.trim(), date: told.date, journal: told.journal, amount: told.amount, document_id: typed.document?.id ?? null,
        }), 'payment_draft');
      },
      ...(submit ? [() => rpc('core', 'draft_submit', { id })] : []),
    ], () => peek<Opened>('inv', 'invoice_open', { id: o.id })?.waiting.some((w) => w.draft_id === id) ?? false)
      .then(() => { if (id && session === currentEpoch()) { dropPayment(o.id); onDone(); } });
  };

  const row = (i: Paid) => {
    const l = typed.lines[i.id];
    const pays = l ? l.pay : !isZero(i.pays);
    const amount = l?.amount ?? (pays && !isZero(i.pays) ? formatAmount(i.pays) : '');
    return (
      <tr key={i.id}>
        <td><label className="nv-pick"><input type="checkbox" checked={pays} onChange={(e) => { line(i.id, { pay: e.target.checked, amount: null }); }} />
          <span>{i.number}<small>{day(i.date)}</small></span></label></td>
        <td>{day(i.due)}<small className={i.late === null ? undefined : 'late'}>{i.late === null ? tr('not due yet') : tr`${plural(i.late, 'day', 'days')} late`}</small></td>
        <td className="r">{formatAmount(i.open)}{isZero(i.waits) ? null : <small>{tr`${formatAmount(i.waits)} waits`}</small>}</td>
        <td className="r"><input className={old && l?.amount == null ? 'nv-in r ed-old' : 'nv-in r'} aria-label={tr`Paid now, ${i.number}`} value={amount} inputMode="decimal" placeholder="0,00" aria-invalid={amountArg(l?.amount ?? '') === undefined}
          onChange={(e) => { line(i.id, { pay: true, amount: e.target.value }); }}
          onBlur={() => { if (l?.amount != null) { const x = asRead(l.amount); if (x !== l.amount || x.trim() === '') line(i.id, { pay: true, amount: x.trim() === '' ? null : x }); } }} /></td>
        <td className={old ? 'r ed-old' : 'r'}>{formatAmount(i.left)}</td>
      </tr>
    );
  };

  const paper = (
    <form className="nv-paper" onSubmit={(e) => { e.preventDefault(); }}>
      <Head from={o.party} number={tr('Payment')} under={tr('number given once validated')} />
      <div className="nv-who">
        <div className="nv-g"><label className="nv-l" htmlFor="nv-amount">{sale ? tr('Received') : tr('Paid')}</label>
          <input id="nv-amount" className={old && typed.amount === null ? 'nv-in nv-big ed-old' : 'nv-in nv-big'} value={typed.amount ?? (told ? formatAmount(told.amount) : '')} inputMode="decimal" autoFocus aria-invalid={amountArg(typed.amount ?? '') === undefined}
            onChange={(e) => { change({ amount: e.target.value }); }}
            // left empty, it is what the invoices picked add up to
            onBlur={() => { if (typed.amount !== null) { const x = asRead(typed.amount); if (x.trim() === '') change({ amount: null }); else if (x !== typed.amount) change({ amount: x }); } }} /></div>
        <div className="nv-d"><label className="nv-l" htmlFor="nv-date">{tr('Date')}</label>
          <input id="nv-date" className="nv-in nv-tall" value={typed.date} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} aria-invalid={typeof made !== 'string'} onChange={(e) => { change({ date: e.target.value }); }} /></div>
      </div>
      <div className="nv-who nv-by">
        <div><span className="nv-l" id="nv-how">{tr('Paid by')}</span>
          <div className="nv-how" role="group" aria-labelledby="nv-how">{METHODS.map((m) => (
            <button key={m.key} type="button" aria-pressed={m.key === typed.method} onClick={() => { change({ method: m.key, journal: null }); }}>{tr(m.name)}</button>
          ))}</div></div>
        {proof === null ? null : <div className="nv-g"><label className="nv-l" htmlFor="nv-proof">{tr(proof)}</label>
          <input id="nv-proof" className="nv-in nv-tall" value={typed.reference} onChange={(e) => { change({ reference: e.target.value }); }} /></div>}
      </div>
      <div className="nv-cap"><b>{tr('What it pays')}</b><span>{tr('This one first, then the oldest. Change any amount.')}</span></div>
      <table className="nv-t pay">
        <thead><tr><th scope="col" className="nv-p1">{tr('Invoice')}</th><th scope="col" className="nv-p2">{tr('Due')}</th><th scope="col" className="nv-p3 r">{tr('Left')}</th><th scope="col" className="nv-p4 r">{tr('Paid now')}</th><th scope="col" className="nv-p3 r">{tr('Left after')}</th></tr></thead>
        <tbody>{(told?.invoices ?? []).map(row)}</tbody>
        {told ? <tfoot className={old ? 'ed-old' : undefined}><tr><td>{tr('Total')}</td><td>{told.more ? tr`${told.more} more, due later` : ''}</td><td className="r">{formatAmount(told.open)}</td><td className="r nv-in4">{formatAmount(told.placed)}</td><td className="r">{formatAmount(told.left)}</td></tr></tfoot> : null}
      </table>
      <Attach label={typed.method === 'cash' ? tr('Attach the receipt') : tr('Attach the bank\'s paper')} doc={typed.document} saved={false} held={busy} onDoc={(document) => { changePayment(o.id, (t) => ({ ...t, document }), typed); }} />
    </form>
  );

  const mark = blocked ? <Mark is="differs" label={tr('To fix')} />
    : !read.whole || nothing ? <Mark is="waits" label={tr('Still to type')} />
      : !told || old ? <Mark is="waits" label={tr('Checking')} />
        : isZero(told.over) ? <Mark is="same" label={tr('Same total')} /> : <Mark is="open" label={tr`${formatAmount(told.over)} more`} />;
  const here = told?.invoices.find((i) => i.id === o.id);
  const booking = (
    <article className="nv-card" aria-label={tr('What it books')}>
      <h3>{tr('What it books')}</h3>
      <p>{tr`${typed.method === 'cash' ? tr('Cash') : tr('Bank')} journal${told ? `, ${day(told.date)}` : ''}`}</p>
      <Cell label={typed.method === 'cash' ? tr('Cash account') : tr('Bank account')} size="ed-w">{(id) => (
        <select id={id} value={typed.journal ?? told?.journal ?? ''} onChange={(e) => { change({ journal: e.target.value }); }}>
          {journals.map((j) => <option key={j.code} value={j.code}>{`${j.account_no} ${j.account}`}</option>)}
        </select>)}</Cell>
      <Books lines={told?.lines ?? []} old={old} short />
      {told ? <div className={old ? 'nv-rest even ed-old' : 'nv-rest even'}><span>{sale ? tr`${o.party.name} still owes` : tr`You still owe ${o.party.name}`}</span><b>{formatAmount(told.left)}</b></div> : null}
      {/* F4.40 */}
      {told && !isZero(told.over) ? <p className="nv-over-say">{tr`${formatAmount(told.over)} stays on ${sale ? tr('their') : tr('your')} account, for a later invoice`}</p> : null}
      <Problems refused={refusedNow ?? check.refused} problems={problems} />
    </article>
  );
  const middle = (
    <>
      {mark}
      <button type="button" className="nv-act" disabled={!ready} onClick={() => { send(true); }}>{tr('Submit')}</button>
      <button type="button" className="nv-gh" disabled={!ready} onClick={() => { send(false); }}>{tr('Save only')}</button>
      <button type="button" className="nv-gh" disabled={busy} onClick={() => { dropPayment(o.id); onDone(); }}>{tr('Cancel')}</button>
    </>
  );
  return (
    <fieldset className="nv-set" disabled={sending}>
      <Stage label={tr('Record payment')} life={<OwnLife o={o} {...(here && told && !isZero(here.pays) ? { next: { letter: form.letter, date: told.date, left: here.left } } : {})} />} left={paper} middle={middle} right={booking} />
    </fieldset>
  );
}
