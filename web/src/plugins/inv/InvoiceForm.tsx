import { useState } from 'react';
import type { Said } from '../../core/api/action';
import { formatAmount, formatDate, type IsoDate } from '../../core/format';
import { CrossIcon, PlusIcon } from '../../core/icons';
import { Combo } from '../../core/journal/Combo';
import { asRead, Cell } from '../../core/journal/DraftEditor';
import { accountText, type Option } from '../../core/journal/draft';
import { amountArg, dateArg } from '../../core/journal/JournalList';
import { NewPartyCard } from '../../core/journal/NewParty';
import { useCheck } from '../../core/journal/useCheck';
import { blankRow, invoiceOf, isBlankRow, numberArg, owes, withBlank, type InvoiceForm as Form, type Opened, type Told, type Typed, type TypedRow } from './desk';
import { Books, day, DiscardCard, Head, Law, Life, Mark, Problems, Stage, Sums, where } from './Sheet';
import { sayDb, tr } from '../../core/lang';

/** F4.77, F4.80: a sale written on the invoice itself, what it books beside it. `o`: the draft it changes, null for a new one. */
export function InvoiceForm({ typed, o, form, changed, stale, busy, held, refused, partyRefused, onTyped, onReload, onAddParty, onMake, onSave, onSubmit, onDiscard, onCancel }: {
  typed: Typed; o: Opened | null; form: Form; changed: boolean; stale: boolean; busy: boolean; held: boolean; refused: Said | null; partyRefused: Said | null;
  onTyped: (f: (t: Typed) => Typed) => void; onReload: () => void; onAddParty: (party: Record<string, unknown>, name: string) => void;
  onMake: (invoice: Record<string, unknown>) => void; onSave: (invoice: Record<string, unknown>) => void; onSubmit: (invoice: Record<string, unknown>) => void;
  onDiscard: (reason: string) => void; onCancel: () => void;
}) {
  const [discarding, setDiscarding] = useState(false);
  const read = invoiceOf(typed);
  const check = useCheck<Told>('invoice_check', read ? JSON.stringify({ invoice: read.invoice, id: o?.id ?? null }) : null, busy, 'inv');
  const told = read ? check.answer : null;
  const old = !check.fresh;
  // one no longer active is not in the list, and stays on its draft
  const customer = form.customers.find((c) => c.id === typed.customer.id) ?? (o?.party.id === typed.customer.id ? o.party : undefined);
  const change = (more: Partial<Typed>) => { onTyped((t) => ({ ...t, ...more })); };
  const changeRow = (key: number, more: Partial<TypedRow>) => {
    onTyped((t) => ({ ...t, rows: withBlank(t.rows.map((r) => (r.key === key ? { ...r, ...more } : r)), form) }));
  };
  // F4.7: each line's amount, as the database rounds it
  const ht = (r: TypedRow) => { const n = read?.keys.indexOf(r.key) ?? -1; const a = n < 0 ? undefined : told?.items[n]; return a ? formatAmount(a) : ''; };
  const customers: Option[] = form.customers.map((c) => ({ id: c.id, text: c.name, find: c.ice ?? '', ...owes(c) }));
  const taxes: Option[] = form.tax_codes.map((c) => ({ id: c.code, text: c.code, hint: sayDb(c.label) }));
  const accounts: Option[] = form.accounts.map((a) => ({ id: a.number, text: accountText(a.number, a.label) }));
  const written = typed.rows.filter((r) => !isBlankRow(r));
  const blocks = told?.problems.filter((p) => p.severity === 'block').length ?? 0;
  const ready = read !== null && read.whole && !stale && !busy;
  const wrong = check.refused !== null || blocks > 0;
  const mark = customer === undefined ? <Mark is="waits" label={tr('Who is it for?')} />
    : !read?.whole ? <Mark is="waits" label={tr('Still to type')} />
      : wrong ? <Mark is="differs" label={tr('To fix')} />
        : told && !old ? <Mark is="same" label={tr('Same total')} /> : <Mark is="waits" label={tr('Checking')} />;
  const made = dateArg(typed.date);
  const dueOn = typed.due ?? (told ? formatDate(told.due) : '');
  const life = (
    <Life made={typeof made === 'string' ? formatDate(made as IsoDate) : ''} bar={null} dueOn={told ? day(told.due) : ''}
      dueNote={!told ? (customer ? tr('due') : tr('due once the customer is known')) : told.days === told.terms ? tr` due, their ${told.terms} days` : tr` due, in ${told.days} days`} />
  );

  const paper = (
    <form className="nv-paper" onSubmit={(e) => { e.preventDefault(); }}>
      <Head from={form.company} number={tr('Invoice')} under={tr('number given once validated')} />
      <div className="nv-who">
        <div className="nv-g"><label className="nv-l" htmlFor="nv-customer">{tr('Customer')}</label>
          <Combo id="nv-customer" className="nv-in" value={typed.customer} options={customers} placeholder={tr('Name or ICE')} autoFocus={typed.customer.id === null && typed.customer.text === ''}
            add={{ label: tr('New customer'), onAdd: (name) => { change({ adding: { name, ice: '', days: '60', city: '', address: '' } }); } }} onChange={(c) => { change({ customer: c }); }} />
          <p className="nv-sub">{customer ? <>{customer.ice ? tr`ICE ${customer.ice}` : tr('No ICE')}<br />{where(customer)}</> : <><br /><br /></>}</p></div>
        <div className="nv-d"><label className="nv-l" htmlFor="nv-date">{tr('Date')}</label>
          <input id="nv-date" className="nv-in" value={typed.date} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} aria-invalid={typeof made !== 'string'} onChange={(e) => { change({ date: e.target.value }); }} /></div>
        <div className="nv-d"><label className="nv-l" htmlFor="nv-due">{tr('Due')}</label>
          {/* F4.3: left empty, it is the customer's own terms */}
          <input id="nv-due" className="nv-in" value={dueOn} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} aria-invalid={typed.due !== null && typed.due !== '' && dateArg(typed.due) === undefined}
            onChange={(e) => { change({ due: e.target.value }); }} onBlur={() => { if (typed.due?.trim() === '') change({ due: null }); }} /></div>
      </div>
      <table className="nv-t">
        <thead><tr><th scope="col" className="nv-c1">{tr('What')}</th><th scope="col" className="nv-c2 r">{tr('Quantity')}</th><th scope="col" className="nv-c3 r">{tr('Price')}</th><th scope="col" className="nv-c2 r">{tr('Discount')}</th>
          <th scope="col" className="nv-c4">TVA</th><th scope="col" className="nv-c5 r">{tr('Before TVA')}</th></tr></thead>
        <tbody>{typed.rows.map((r, i) => {
          const n = i + 1;
          const last = n === typed.rows.length;
          return (
            <tr key={r.key}>
              <td><input className="nv-in" aria-label={tr`What, line ${n}`} value={r.what} placeholder={tr('What is sold')} onChange={(e) => { changeRow(r.key, { what: e.target.value }); }} /></td>
              <td><input className="nv-in r" aria-label={tr`Quantity, line ${n}`} value={r.quantity} inputMode="decimal" placeholder="1" aria-invalid={numberArg(r.quantity, 3) === undefined}
                onChange={(e) => { changeRow(r.key, { quantity: e.target.value }); }} /></td>
              <td><input className="nv-in r" aria-label={tr`Price, line ${n}`} value={r.price} inputMode="decimal" placeholder="0,00" aria-invalid={amountArg(r.price) === undefined}
                onChange={(e) => { changeRow(r.key, { price: e.target.value }); }} onBlur={() => { const x = asRead(r.price); if (x !== r.price) changeRow(r.key, { price: x }); }} /></td>
              <td><input className="nv-in r" aria-label={tr`Discount, line ${n}`} value={r.discount} inputMode="decimal" placeholder="%" aria-invalid={numberArg(r.discount, 2) === undefined}
                onChange={(e) => { changeRow(r.key, { discount: e.target.value }); }} /></td>
              <td><Combo className="nv-in c" label={tr`TVA, line ${n}`} value={r.tax} options={taxes} onChange={(t) => { changeRow(r.key, { tax: t }); }} /></td>
              <td className="nv-ht"><span className={old ? 'ed-old' : undefined}>{ht(r)}</span>
                {last ? null : <button type="button" className="nv-x" aria-label={tr`Remove line ${n}`} onClick={() => { onTyped((t) => ({ ...t, rows: withBlank(t.rows.filter((x) => x.key !== r.key), form) })); }}><CrossIcon /></button>}</td>
            </tr>
          );
        })}</tbody>
      </table>
      <div className="nv-end">
        <div className="nv-adds">
          <button type="button" className="nv-add" onClick={() => { onTyped((t) => ({ ...t, rows: [...t.rows, blankRow(form)] })); }}><PlusIcon />{tr('Another line')}</button>
          {typed.notes === null ? <button type="button" className="nv-add" onClick={() => { change({ notes: '' }); }}><PlusIcon />{tr('A note to the customer')}</button>
            : <textarea className="nv-in nv-note-in" aria-label={tr('A note to the customer')} value={typed.notes} placeholder={tr('A note to the customer')} autoFocus={typed.notes === ''} onChange={(e) => { change({ notes: e.target.value }); }}
              onBlur={() => { if (typed.notes?.trim() === '') change({ notes: null }); }}></textarea>}
        </div>
        <Sums ht={told?.ht ?? null} taxes={told?.taxes ?? []} ttc={told?.ttc ?? null} old={told !== null && old} />
      </div>
      <Law c={form.company} />
    </form>
  );

  const booking = (
    <article className="nv-card" aria-label={tr('What it books')}>
      <h3>{tr('What it books')}</h3>
      <p>{tr`Sales journal${told ? `, ${day(told.posting_date)}` : ''}`}</p>
      {typed.split ? written.map((r, i) => (
        <Cell key={r.key} label={r.what.trim() || tr`Line ${i + 1}`} size="ed-w">{(id) => <Combo id={id} className="ed-pick" value={r.account} options={accounts} placeholder={tr('Number or name')} onChange={(account) => { changeRow(r.key, { account }); }} />}</Cell>
      )) : (
        <Cell label={tr('Sales account')} size="ed-w">{(id) => <Combo id={id} className="ed-pick" value={typed.account} options={accounts} placeholder={tr('Number or name')} onChange={(account) => { change({ account }); }} />}</Cell>
      )}
      {typed.split ? <button type="button" className="nv-add" onClick={() => { onTyped((t) => ({ ...t, split: false, account: t.rows[0]?.account.id ? t.rows[0].account : t.account })); }}>{tr('One account for all')}</button>
        : <button type="button" className="nv-add" onClick={() => { onTyped((t) => ({ ...t, split: true, rows: t.rows.map((r) => ({ ...r, account: t.account })) })); }}>{tr('One account per line')}</button>}
      <Books lines={told?.lines ?? []} old={told !== null && old} />
      <Problems refused={refused ?? check.refused} problems={told?.problems ?? []} />
    </article>
  );
  const right = typed.adding ? (
    <NewPartyCard typed={typed.adding} what="customer" busy={busy} refused={partyRefused} onTyped={(more) => { onTyped((t) => (t.adding ? { ...t, adding: { ...t.adding, ...more } } : t)); }}
      onCancel={() => { change({ adding: null }); }} onAdd={onAddParty} />
  ) : discarding ? <DiscardCard busy={busy} refused={refused} onCancel={() => { setDiscarding(false); }} onDiscard={onDiscard} /> : booking;

  const send = (f: (invoice: Record<string, unknown>) => void) => () => { if (read && ready) f(read.invoice); };
  const middle = (
    <>
      {mark}
      {stale ? <button type="button" className="nv-act" onClick={onReload}>{tr('Show it as it is now')}</button>
        : o === null ? <button type="button" className="nv-act" disabled={!ready} onClick={send(onMake)}>{tr('Make the draft')}</button>
          : <button type="button" className="nv-act" disabled={!ready} onClick={send(onSubmit)}>{o.draft.status === 'rejected' ? tr('Submit again') : tr('Submit')}</button>}
      {o === null ? <button type="button" className="nv-gh" disabled={busy} onClick={onCancel}>{tr('Cancel')}</button> : (
        <>
          <button type="button" className="nv-gh" disabled={!ready || !changed} onClick={send(onSave)}>{tr('Save only')}</button>
          <button type="button" className="nv-gh" disabled={busy} onClick={() => { setDiscarding(true); }}>{tr('Discard')}</button>
        </>
      )}
    </>
  );
  return <fieldset className="nv-set" disabled={held}><Stage label={o === null ? tr('New invoice') : tr('Draft invoice')} life={life} left={paper} middle={middle} right={right} /></fieldset>;
}
