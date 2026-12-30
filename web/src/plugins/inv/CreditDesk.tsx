import { useMemo, useState } from 'react';
import { act, type Outcome } from '../../core/api/action';
import { currentEpoch, rpc, uuidOf } from '../../core/api/client';
import { peek, useRpc } from '../../core/api/useRpc';
import { formatAmount, isZero } from '../../core/format';
import { asRead } from '../../core/journal/DraftEditor';
import { amountArg, dateArg } from '../../core/journal/JournalList';
import { useCheck } from '../../core/journal/useCheck';
import { firstName } from '../../core/session/session';
import { numberArg, type Opened } from './desk';
import { changeCredit, creditAll, creditOf, dropCredit, isCreditChanged, openedCredit, useCredits, type CreditForm, type CreditTold, type TypedCredit } from './settle';
import { Attach, Books, day, DiscardCard, Head, Law, Mark, OwnLife, Problems, Stage, Sums, where } from './Sheet';
import { tr } from '../../core/lang';

export const CREDIT = 'inv-credit';
export const CREDIT_SAVE = 'inv-credit-save';
export const CREDIT_DISCARD = 'inv-credit-discard';

/** What the screen shows of inv.credit_form: of an invoice, or of a credit note by its own id. */
export const creditArgs = (invoice_id: string, id: string | null) => (id === null ? { invoice_id, id: null } : { invoice_id: null, id });

/** F4.84: a credit note, written on the lines of its invoice. `id`: the draft taken up again, null for a new one. */
export function CreditDesk({ invoiceId, id, outcome, busy, onDone }: { invoiceId: string; id: string | null; outcome: Outcome; busy: boolean; onDone: () => void }) {
  const f = useRpc<CreditForm>('inv', 'credit_form', creditArgs(invoiceId, id));
  const key = id ?? invoiceId;
  const typed = useCredits().get(key);
  const base = useMemo(() => (f ? openedCredit(f) : null), [f]);
  if (!f || !base) return <section className="nv nv-wait" aria-busy="true" aria-label={tr('Opening')}></section>;
  return <Credit key={key} id={key} f={f} base={base} typed={typed ?? base} outcome={outcome} busy={busy} onDone={onDone} />;
}

function Credit({ id: key, f, base, typed, outcome, busy, onDone }: { id: string; f: CreditForm; base: TypedCredit; typed: TypedCredit; outcome: Outcome; busy: boolean; onDone: () => void }) {
  const [discarding, setDiscarding] = useState(false);
  const { invoice: o, note } = f;
  const sale = o.kind === 'sale';
  // F1.13: what an action refused before it opened is not said again here
  const [before] = useState(outcome);
  const refusedNow = outcome === before ? null : outcome.refused;
  const sending = outcome.busy && [CREDIT, CREDIT_SAVE, CREDIT_DISCARD].includes(outcome.action);
  const read = creditOf(typed, f);
  const check = useCheck<CreditTold>('credit_check', read ? JSON.stringify({ invoice_id: o.id, note: read.note, id: note?.id ?? null }) : null, busy, 'inv');
  const told = read ? check.answer : null;
  const old = told !== null && !check.fresh;
  const change = (more: Partial<TypedCredit>) => { if (!sending) changeCredit(key, (t) => ({ ...t, ...more }), typed); };
  const row = (n: number, more: Partial<TypedCredit['rows'][number]>) => { change({ rows: typed.rows.map((r, i) => (i === n ? { ...r, ...more } : r)) }); };
  const stale = note !== null && !busy && typed.version !== note.draft.version;
  const problems = told?.problems ?? [];
  const refused = read ? check.refused : null;
  const blocked = refused !== null || problems.some((p) => p.severity === 'block');
  const changed = isCreditChanged(typed, base);
  const ready = read !== null && read.whole && !stale && !busy;
  const session = currentEpoch();
  const here = () => session === currentEpoch();
  // F4.22: what other credit notes took of it already
  const some = o.items.some((i, n) => i.ht !== f.lines[n]?.left);

  // F4.61, F4.84, P8.4: a new one is made, then submitted; one taken up again is saved when something changed, then submitted at the version shown (C7.19)
  const send = (submit: boolean) => {
    if (!ready || !read) return;
    let made = '';
    let draft = note?.draft.id ?? '';
    let version = note?.draft.version ?? 0;
    let done = false;
    const save = note === null ? async () => {
      made = uuidOf(await rpc<unknown>('inv', 'credit_note_create', { invoice_id: o.id, note: read.note }), 'credit_note_create');
      const n = await rpc<CreditForm>('inv', 'credit_form', creditArgs(o.id, made));
      draft = n.note?.draft.id ?? '';
    } : async () => {
      version = await rpc<number>('inv', 'invoice_update', { id: note.id, draft_version: typed.version, invoice: read.note });
      if (here()) changeCredit(key, (t) => ({ ...t, version }), typed);
      done = true;
    };
    void act(submit ? CREDIT : CREDIT_SAVE, [
      ...(note === null || changed ? [save] : []),
      ...(submit ? [async () => {
        if (note === null) await rpc('core', 'draft_submit', { id: draft });
        else await rpc('core', 'draft_finish', { id: draft, version, action: 'submit' });
        done = true;
      }] : []),
    ], () => (submit ? peek<Opened>('inv', 'invoice_open', { id: o.id })?.waiting.some((w) => w.draft_id === draft && w.status === 'submitted') ?? false : done || made !== ''))
      .then(() => {
        if (!here() || !(done || made)) return;
        dropCredit(key);
        // saved and not submitted, it stays open; one that was new is then on its invoice (F4.86)
        if (note === null || (submit && peek<CreditForm>('inv', 'credit_form', creditArgs(o.id, note.id))?.note?.draft.status === 'submitted')) onDone();
      });
  };
  const discard = (reason: string) => {
    if (busy || note === null) return;
    let gone = false;
    void act(CREDIT_DISCARD, [async () => { await rpc('core', 'draft_finish', { id: note.draft.id, version: note.draft.version, action: 'discard', reason }); gone = true; }], () => gone)
      .then(() => { if (gone && here()) { dropCredit(key); onDone(); } });
  };

  const from = sale ? o.company : o.party;
  const to = sale ? o.party : o.company;
  const paper = (
    <form className="nv-paper" onSubmit={(e) => { e.preventDefault(); }}>
      <Head from={from} number={tr('Credit note')} under={sale ? tr('number given once validated') : tr`on ${o.number ?? ''}`} />
      <div className="nv-who">
        <div className="nv-g"><span className="nv-l">{tr('Customer')}</span><b className="nv-to">{to.name}</b><p className="nv-sub">{to.ice ? tr`ICE ${to.ice}` : tr('No ICE')}<br />{where(to)}</p></div>
        {sale ? <div className="nv-d"><span className="nv-l">{tr('On invoice')}</span><b className="nv-to">{o.number}</b><p className="nv-sub">{day(o.date)}</p></div>
          : <div className="nv-d"><label className="nv-l" htmlFor="nv-number">{tr('Its number')}</label><input id="nv-number" className="nv-in" value={typed.number} placeholder={tr('On their paper')} onChange={(e) => { change({ number: e.target.value }); }} /></div>}
        <div className="nv-d"><label className="nv-l" htmlFor="nv-date">{tr('Date')}</label>
          <input id="nv-date" className="nv-in" value={typed.date} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} aria-invalid={typeof dateArg(typed.date) !== 'string'} onChange={(e) => { change({ date: e.target.value }); }} /></div>
      </div>
      <table className="nv-t cn">
        <thead><tr><th scope="col" className="nv-n1">{tr('What')}</th><th scope="col" className="nv-n2 r">{tr('Invoiced')}</th><th scope="col" className="nv-n3 r">{tr('Credited')}</th><th scope="col" className="nv-n4 r">{tr('Price')}</th>
          <th scope="col" className="nv-n5">TVA</th><th scope="col" className="nv-n6 r">{tr('Before TVA')}</th></tr></thead>
        <tbody>{o.items.map((i, n) => {
          const r = typed.rows[n] ?? { quantity: '', price: null };
          const on = r.quantity.trim() !== '' || r.price !== null;
          const ht = told?.items.find((x) => x.line_no === f.lines[n]?.line_no)?.ht;
          const cut = i.discount_pct === '0' ? '' : tr`${i.discount_pct.replace('.', ',')} % discount`;
          const less = f.lines[n] && f.lines[n].left !== i.ht ? tr`${formatAmount(f.lines[n].left)} left to credit` : '';
          return (
            <tr key={n} className={on ? undefined : 'off'}>
              <td className="nv-what">{i.description}{cut || less ? <small>{[cut, less].filter(Boolean).join(', ')}</small> : null}</td>
              <td className="r nv-was">{i.quantity.replace('.', ',')}</td>
              <td><input className="nv-in r" aria-label={tr`Credited, ${i.description}, line ${n + 1}`} value={r.quantity} inputMode="decimal" placeholder="0" autoFocus={n === 0 && note === null} aria-invalid={numberArg(r.quantity, 3) === undefined}
                onChange={(e) => { row(n, { quantity: e.target.value }); }} /></td>
              <td><input className="nv-in r" aria-label={tr`Price, ${i.description}, line ${n + 1}`} value={r.price ?? (on ? formatAmount(i.unit_price) : '')} inputMode="decimal" placeholder={formatAmount(i.unit_price)} aria-invalid={amountArg(r.price ?? '') === undefined}
                onChange={(e) => { row(n, { price: e.target.value }); }}
                onBlur={() => { if (r.price !== null) { const x = asRead(r.price); if (x.trim() === '') row(n, { price: null }); else if (x !== r.price) row(n, { price: x }); } }} /></td>
              <td className="nv-code">{i.tva_code}</td>
              <td className="nv-ht"><span className={old ? 'ed-old' : undefined}>{on && ht ? formatAmount(ht) : ''}</span></td>
            </tr>
          );
        })}</tbody>
      </table>
      <div className="nv-end">
        <div className="nv-adds">
          <button type="button" className="nv-add" onClick={() => { change({ rows: creditAll(f) }); }}>{some ? tr('Credit all that is left') : tr('Credit the whole invoice')}</button>
          <label className="nv-l" htmlFor="nv-why">{sale ? tr('Why, printed on it') : tr('Why')}</label>
          <textarea id="nv-why" className="nv-in nv-note-in" value={typed.notes} onChange={(e) => { change({ notes: e.target.value }); }}></textarea>
          {sale ? null : <Attach label={tr('Attach their paper')} doc={typed.document} saved={typed.document !== null && typed.document.id === note?.document_id} held={busy} onDoc={(document) => { changeCredit(key, (t) => ({ ...t, document }), typed); }} />}
        </div>
        <Sums ht={told?.ht ?? null} taxes={told?.taxes ?? []} ttc={told?.ttc ?? null} old={old} />
      </div>
      {sale ? <Law c={o.company} /> : null}
    </form>
  );

  const mark = blocked ? <Mark is="differs" label={tr('To fix')} />
    : !read ? <Mark is="waits" label={tr('Which lines?')} />
      : !read.whole ? <Mark is="waits" label={tr('Still to type')} />
        : told && !old ? <Mark is="same" label={tr('Same total')} /> : <Mark is="waits" label={tr('Checking')} />;
  const booking = (
    <article className="nv-card" aria-label={tr('What it books')}>
      <h3>{tr('What it books')}</h3>
      <p>{tr`${sale ? tr('Sales') : tr('Purchases')} journal${told ? `, ${day(told.posting_date)}` : ''}`}</p>
      <Books lines={told?.lines ?? []} old={old} />
      {told ? <div className={old ? 'nv-rest even ed-old' : 'nv-rest even'}><span>{tr('Left to pay')}<small>{tr`${formatAmount(told.open)} before`}</small></span><b>{formatAmount(told.left)}</b></div> : null}
      {/* F4.66 */}
      {told && !isZero(told.over) ? <p className="nv-over-say">{tr`${formatAmount(told.over)} stays on ${sale ? tr('their') : tr('your')} account: it is more than what is left to pay`}</p> : null}
      <Problems refused={refusedNow ?? refused} problems={problems} />
    </article>
  );
  const middle = (
    <>
      {mark}
      {stale ? <button type="button" className="nv-act" onClick={() => { dropCredit(key); }}>{tr('Show it as it is now')}</button>
        : <button type="button" className="nv-act" disabled={!ready} onClick={() => { send(true); }}>{note?.draft.status === 'rejected' ? tr('Submit again') : tr('Submit')}</button>}
      <button type="button" className="nv-gh" disabled={!ready || (note !== null && !changed)} onClick={() => { send(false); }}>{tr('Save only')}</button>
      {note === null ? <button type="button" className="nv-gh" disabled={busy} onClick={() => { dropCredit(key); onDone(); }}>{tr('Cancel')}</button>
        : <button type="button" className="nv-gh" disabled={busy} onClick={() => { setDiscarding(true); }}>{tr('Discard')}</button>}
    </>
  );
  return (
    <>
      {note?.draft.reason ? <div className="nv-note" role="note"><b>{tr`Sent back${note.draft.by === null ? '' : tr` by ${firstName(note.draft.by)}`}`}</b><span>{note.draft.reason}</span></div> : null}
      <fieldset className="nv-set" disabled={sending}>
        <Stage label={tr('Credit note')} life={<OwnLife o={o} />} left={paper} middle={middle}
          right={discarding ? <DiscardCard busy={busy} refused={refusedNow} onCancel={() => { setDiscarding(false); }} onDiscard={discard} /> : booking} />
      </fieldset>
    </>
  );
}
