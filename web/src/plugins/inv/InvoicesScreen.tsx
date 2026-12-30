import { useMemo, useState } from 'react';
import { Link } from 'react-router';
import { act, useOutcome } from '../../core/api/action';
import { currentEpoch, rpc, rpcId, uuidOf } from '../../core/api/client';
import { peek, useReading, useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, isZero, monthYear, plural, type Amount, type IsoDate } from '../../core/format';
import { useHand, useHanded } from '../../core/hand';
import { Header, Pair } from '../../core/header/Header';
import { BackIcon, EqualsIcon, NotEqualsIcon, PlusIcon, UnequalIcon } from '../../core/icons';
import type { At } from '../../core/journal/JournalScreen';
import type { ToInvoice } from '../../core/journal/rows';
import { Refusal } from '../../core/Pages';
import { firstName, type Session } from '../../core/session/session';
import { CREDIT, CREDIT_DISCARD, CREDIT_SAVE, CreditDesk, creditArgs } from './CreditDesk';
import { blankRow, changeInvoice, dropInvoice, isChanged, NEW, newInvoice, openedInvoice, useInvoices, withBlank, type InvoiceForm as Form, type Opened, type Typed } from './desk';
import { InvoiceForm } from './InvoiceForm';
import { InvoiceView } from './InvoiceView';
import { PAY, PAY_SAVE, PaymentDesk } from './PaymentDesk';
import { changePayment, usePayments, type CreditForm } from './settle';
import { at, pc } from './Sheet';
import { barOf, monthsOf, place, share, weight, type Invoice } from './timeline';
import '../../core/journal/journal.css';
import '../../core/journal/editor.css';
import './inv.css';
import './invoice.css';
import { msg, tr } from '../../core/lang';

type Side = 'customers' | 'suppliers';
type Party = {
  party_id: string; name: string; invoiced: Amount; settled: Amount; open: Amount; late: number | null; reminded: boolean; invoices: Invoice[]; drafts: Draft[];
};
/** F4.76: an invoice not in the books yet. */
type Draft = { id: string; piece_ref: string | null; date: IsoDate; due: IsoDate; total: Amount; status: string };
/** F4.75: a payment not used up, and the open invoice of the same amount. */
export type Waiting = {
  party_id: string; party: string; entry_id: number | string; ref: string; label: string; date: IsoDate;
  invoice_id: string; number: string; due: IsoDate; amount: Amount; debit_line_id: number | string; credit_line_id: number | string; credit: boolean; letter: string;
};
/** F4.73: inv.screen(). */
export type Page = {
  as_of: IsoDate; side: Side; from: IsoDate; to: IsoDate; invoiced: Amount; settled: Amount; even: boolean; parties: Party[]; count: number; next: string | null;
  aged: { open: Amount; not_due: Amount; d1_30: Amount; d31_60: Amount; over_60: Amount; unapplied: Amount }; waiting: Waiting | null;
};

const SIDES: { key: Side; name: string; headline: string; settled: string }[] = [
  { key: 'customers', name: msg('Customers'), headline: msg('Owed to you'), settled: msg('Collected') },
  { key: 'suppliers', name: msg('Suppliers'), headline: msg('You owe'), settled: msg('Paid') },
];
const REMIND = 'inv-remind';
const MATCH = 'inv-match';
const MAKE = 'inv-make';
const SAVE = 'inv-save';
const SUBMIT = 'inv-submit';
const DISCARD = 'inv-discard';
const PARTY = 'inv-party';
const WITHDRAW = 'inv-withdraw';
const ACTIONS = [REMIND, MATCH, MAKE, SAVE, SUBMIT, DISCARD, PARTY, WITHDRAW, PAY, PAY_SAVE, CREDIT, CREDIT_SAVE, CREDIT_DISCARD] as const;
/** P9.6: how long the payment takes to fold before its letter drops. */
const FOLD = 450;
const still = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

/** One invoice on the timeline: from its date to its due date, filled by what settled it, then the days it is late. */
function Bar({ i, page, ping, waiting, just, onOpen }: { i: Invoice; page: Page; ping: boolean; waiting: Waiting | null; just: string | null; onOpen: () => void }) {
  const b = barOf(i, page);
  const paid = isZero(i.open);
  const some = !isZero(i.settled);
  const amount = paid ? tr('paid') : some ? tr`${formatAmount(i.open)} left` : formatAmount(i.open);
  const credited = isZero(i.credited) ? '' : tr`, ${formatAmount(i.credited)} credited`;
  return (
    <div className="iv-bar" title={tr`${i.number}, ${formatAmount(i.total)}${credited}, due ${formatDate(i.due)}`} ref={at({ '--x': pc(b.x), '--w': pc(b.w) })}>
      <span className="iv-no"><b>{i.number}</b><span>{amount}</span></span>
      <div className={i.late === null ? 'iv-span' : 'iv-span late'}><i className={just === null ? 'iv-fill' : 'iv-fill fill'} ref={at({ '--paid': pc(share(i.settled, i.total)) })}></i></div>
      {i.late === null ? null : (
        <div className="iv-late" ref={at({ '--lx': pc(b.due), '--lw': pc(b.late) })}><span>{plural(i.late, 'day', 'days')}</span>
          {ping ? <span className="iv-ping" aria-hidden="true"><i className="wave"></i><i className="wave"></i><i className="wave"></i></span> : null}</div>
      )}
      {i.dots.map((d) => (
        <span key={d.letter} className={d.letter === just ? 'iv-dot drop' : 'iv-dot'} title={tr`${formatAmount(d.amount)} on ${formatDate(d.date)}, letter ${d.letter}`}
          ref={at({ '--at': pc(Math.min(place(d.date, page), b.due)) })}>{d.letter}</span>
      ))}
      {waiting ? <span className="iv-dot asks" title={waiting.credit ? tr('A credit of the same amount waits for its invoice') : tr('A payment of the same amount waits for its invoice')} ref={at({ '--at': pc(place(waiting.date, page)) })}>?</span> : null}
      <button type="button" className="iv-open" aria-label={tr`Open ${i.number}`} onClick={onOpen}></button>
    </div>
  );
}

/** F4.76: a draft, dashed: nobody owes it yet. */
function DraftBar({ d, page, typed, onOpen }: { d: Draft; page: Page; typed: boolean; onOpen: () => void }) {
  const b = barOf(d, page);
  const name = d.piece_ref ?? tr('Draft');
  const said = d.status === 'rejected' ? tr('sent back') : tr('draft');
  return (
    <div className="iv-bar" title={tr`${name}, ${tr(STATUS[d.status] ?? '') || said}, ${formatAmount(d.total)}, due ${formatDate(d.due)}`} ref={at({ '--x': pc(b.x), '--w': pc(b.w) })}>
      <span className="iv-no"><b>{name}</b><span className={d.status === 'rejected' ? 'back' : undefined}>{`${said}, ${formatAmount(d.total)}${typed ? tr(', not saved') : ''}`}</span></span>
      <div className="iv-span draft"></div>
      <button type="button" className="iv-open" aria-label={tr`Open ${name}`} onClick={onOpen}></button>
    </div>
  );
}
const STATUS: Record<string, string> = { draft: msg('draft not submitted'), submitted: msg('draft, waits for a stamp'), rejected: msg('draft sent back') };

function Lane({ p, page, pinged, matched, kept, onOpen, onRemind }: {
  p: Party; page: Page; pinged: boolean; matched: Waiting | null; kept: ReadonlyMap<string, Typed>; onOpen: (id: string) => void; onRemind: (() => void) | null;
}) {
  const even = isZero(p.open);
  const late = p.late !== null;
  const note = p.invoices.length === 0 ? tr('Not in the books yet') : even ? tr('All paid') : late ? '' : tr`${formatAmount(p.open)} not due yet`;
  return (
    <div className="iv-lane">
      <div className="iv-who">
        <div className="iv-name">{p.name}</div>
        <div className="iv-sums"><span>{formatAmount(p.invoiced)}</span>
          <span role="img" aria-label={p.invoices.length === 0 ? tr('Nothing owed yet') : even ? tr('Fully paid') : tr('Not fully paid')} className={even ? 'iv-mark even' : late ? 'iv-mark late' : 'iv-mark'}>
            {even ? <EqualsIcon size={12} stroke="3" /> : <UnequalIcon />}
          </span><span>{formatAmount(p.settled)}</span></div>
        <div className="iv-note"><span>{note}</span>
          {onRemind && !p.reminded ? <button type="button" className="iv-remind" aria-label={tr`Remind ${p.name}`} onClick={onRemind}>{tr('Remind')}</button> : null}
          {page.side === 'customers' && late && p.reminded ? <span className="iv-reminded">{tr('Reminded today')}</span> : null}
        </div>
      </div>
      <div className="iv-bars">
        {/* by place, as the lanes: the bars of one side refill into the other's (P9.6) */}
        {p.invoices.map((i, n) => (
          <Bar key={n} i={i} page={page} ping={pinged && i.late !== null} waiting={page.waiting?.invoice_id === i.id ? page.waiting : null}
            just={matched?.invoice_id === i.id ? matched.letter : null} onOpen={() => { onOpen(i.id); }} />
        ))}
        {p.drafts.map((d) => <DraftBar key={d.id} d={d} page={page} typed={kept.has(d.id)} onOpen={() => { onOpen(d.id); }} />)}
      </div>
    </div>
  );
}

function Aged({ page, name }: { page: Page; name: string }) {
  const { aged } = page;
  const parts = [
    { key: 'due', name: tr('Not due yet'), amount: aged.not_due }, { key: 'd30', name: tr('1 to 30 days late'), amount: aged.d1_30 },
    { key: 'd60', name: tr('31 to 60 days late'), amount: aged.d31_60 }, { key: 'over', name: tr('Over 60 days late'), amount: aged.over_60 },
  ];
  const of = (a: Amount) => (isZero(a) ? ' none' : '');
  return (
    <section aria-label={tr('Aged balance')} className="iv-aged">
      <div className="iv-aged-head"><h2>{tr`Aged balance, ${name.toLowerCase()}`}</h2>
        <span>{tr`${formatAmount(aged.open)} open${isZero(aged.unapplied) ? '' : tr`, ${formatAmount(aged.unapplied)} not applied yet`}`}</span></div>
      <div className="iv-scale">{parts.map((g) => <i key={g.key} className={`${g.key}${of(g.amount)}`} ref={at({ '--f': String(weight(g.amount)) })}></i>)}</div>
      <div className="iv-parts">{parts.map((g) => (
        <div key={g.key} className="iv-part"><i aria-hidden="true" className={`${g.key}${of(g.amount)}`}></i>
          <div><div className="iv-part-name">{g.name}</div><div className={`iv-part-sum ${g.key}${of(g.amount)}`}>{formatAmount(g.amount)}</div></div></div>
      ))}</div>
    </section>
  );
}

function Match({ w, side, folding, onMatch }: { w: Waiting; side: Side; folding: boolean; onMatch: (() => void) | null }) {
  return (
    <section className={folding ? 'iv-wait fold' : 'iv-wait'} aria-label={w.credit ? tr('Credit to use') : tr('Payment to match')}>
      <div className="iv-wait-head">
        <h2>{w.credit ? tr('Credit to use') : tr('Payment to match')}</h2>
        <div className="iv-wait-line"><span>{`${w.ref} → ${w.number}`}</span><span>{`${formatAmount(w.amount)} = ${formatAmount(w.amount)}`}</span></div>
        <span className="iv-same">{tr('Same amount')}</span>
      </div>
      <div className="iv-rows">
        <div className="iv-row"><span className="iv-what">{`${w.party} `}<span>{w.label}</span></span><span className="iv-when">{formatDate(w.date)}</span>
          <span className="iv-amt">{`${side === 'customers' ? '+' : '−'}${formatAmount(w.amount)}`}</span></div>
        <div className="iv-row"><span className="iv-what">{`${w.number} `}<span>{w.party}</span></span><span className="iv-when">{tr`due ${formatDate(w.due)}`}</span>
          <span className="iv-amt">{formatAmount(w.amount)}</span></div>
      </div>
      <div className="iv-wait-acts">
        <Link className="j-out" to="/journal" state={{ row: `e${w.entry_id}`, date: w.date } satisfies At}>{tr('Open in Journal')}</Link>
        {onMatch ? <button type="button" className="iv-act" onClick={onMatch}>{w.credit ? tr('Use it here') : tr`Match, letter ${w.letter}`}</button> : null}
      </div>
    </section>
  );
}

/** One side of the screen: its page, kept in view while the next one comes. */
function usePage(side: Side): { page: Page | undefined; pages: string[]; setPages: (p: string[]) => void } {
  const [pages, setPages] = useState<string[]>([]);
  const answer = useRpc<Page>('inv', 'screen', { side, after: pages.at(-1) ?? null });
  const [last, setLast] = useState<Page | undefined>(answer);
  if (answer && answer !== last) setLast(answer);
  // the last parties of a page went: back to the first one
  if (answer && answer.parties.length === 0 && pages.length) setPages([]);
  return { page: answer ?? last, pages, setPages };
}

/** F4.72: who owes what since when, on one timeline, customers or suppliers. */
export function InvoicesScreen({ session, at: to = null }: { session: Session; at?: ToInvoice | null }) {
  const customers = usePage('customers');
  const suppliers = usePage('suppliers');
  const [side, setSide] = useState<Side>('customers');
  // P9.6: a side slides in from its own end once it is picked, not when the screen opens
  const [swapped, setSwapped] = useState(false);
  const [pinged, setPinged] = useState<string | null>(null);
  // F4.75, P9.6: the payment just matched: it folds over the books as they were, then its letter drops on the new ones
  const [folding, setFolding] = useState<Page | null>(null);
  const [matched, setMatched] = useState<Waiting | null>(null);
  // F4.77, F4.79: the invoice opened in place of the timeline: `new`, or its id
  const [opened, setOpened] = useState<string | null>(null);
  // F4.81, F4.84: what is typed over the invoice opened: a payment, or a credit note, one taken up again by its id
  const [settling, setSettling] = useState<{ what: 'payment' } | { what: 'credit'; id: string | null } | null>(null);
  const writes = session.role === 'accountant';
  // F3.26: the invoice the Journal opens the screen on, or a credit note, which opens over its own invoice
  const [coming, setComing] = useState(to?.invoice ?? null);
  const note = useRpc<CreditForm | null>('inv', 'credit_form', writes && coming !== null ? creditArgs('', coming) : null);
  if (coming !== null && (note !== undefined || !writes)) {
    setComing(null);
    setOpened(note ? note.invoice.id : coming);
    if (note) setSettling({ what: 'credit', id: coming });
  }
  const kept = useInvoices();
  const form = useRpc<Form>('inv', 'invoice_form', writes && opened !== null ? undefined : null);
  // F10.12: a payment or a sale from the command bar, in the fields of their forms and no further; what was already typed there stays
  const [kept0, setKept0] = useState<string | null>(null);
  const paying = usePayments();
  useHand('payment', (h) => {
    const started = paying.has(h.invoice);
    setKept0(started ? h.invoice : null);
    if (!started) {
      const fresh = { amount: h.amount, date: h.date, method: h.cash ? 'cash' as const : 'transfer' as const, reference: '', journal: null, document: null, lines: h.lines };
      changePayment(h.invoice, () => fresh, fresh);
    }
    setComing(null); setOpened(h.invoice); setSettling({ what: 'payment' });
  }, writes);
  const selling = useHanded('sale');
  if (selling && writes && opened !== NEW) { setComing(null); setSettling(null); setOpened(NEW); }
  useHand('sale', (h) => {
    if (!form) return;
    const fresh = newInvoice(form);
    const was = kept.get(NEW);
    setKept0(was !== undefined && isChanged(was, fresh) ? NEW : null);
    if (was !== undefined && isChanged(was, fresh)) return;
    const [row = blankRow(form)] = fresh.rows;
    changeInvoice(NEW, () => ({ ...fresh, customer: h.party, rows: withBlank([{ ...row, quantity: '1', price: h.amount, tax: h.code === null ? { id: null, text: '' } : { id: h.code, text: h.code } }], form) }), fresh);
  }, writes && form !== undefined && opened === NEW);
  const o = useRpc<Opened>('inv', 'invoice_open', opened !== null && opened !== NEW ? { id: opened } : null);
  const editable = writes && o !== undefined && o.kind === 'sale' && o.draft.mine && ['draft', 'rejected'].includes(o.draft.status);
  // R.4: a credit note no longer hers to change shows on its invoice
  const again = useRpc<CreditForm | null>('inv', 'credit_form', settling?.what === 'credit' && settling.id !== null ? creditArgs('', settling.id) : null);
  if (again?.note && !(again.note.draft.mine && ['draft', 'rejected'].includes(again.note.draft.status))) setSettling(null);
  // the side of the invoice opened, whatever opened it
  if (o && (o.kind === 'sale') !== (side === 'customers')) setSide(o.kind === 'sale' ? 'customers' : 'suppliers');
  // the same fields until something is typed
  const base = useMemo(() => (!form ? null : opened === NEW ? newInvoice(form) : o && editable ? openedInvoice(o, form) : null), [form, o, opened, editable]);
  const outcome = useOutcome(ACTIONS);
  const reading = useReading();
  const busy = outcome.busy || reading || folding !== null;
  if (!customers.page || !suppliers.page) return <Header title={tr('Invoices')} headline="" period={monthYear(session.today)} />;

  const of = side === 'customers' ? customers : suppliers;
  const page = folding ?? of.page;
  const words = SIDES.find((s) => s.key === side);
  if (!page || !words) return null;
  const books = { side, after: of.pages.at(-1) ?? null };
  // F1.5: an answer that comes in a later session touches nothing typed there
  const session0 = currentEpoch();
  const here = () => session0 === currentEpoch();
  const show = (id: string | null) => {
    if (folding || outcome.busy) return;
    // submitted or gone in another session: nothing typed of it can be sent any more
    if (o && !editable) dropInvoice(o.id);
    setOpened(id);
    setSettling(null);
    setMatched(null);
    window.scrollTo({ top: 0 });
  };
  const shown = matched && page.parties.some((p) => p.invoices.some((i) => i.id === matched.invoice_id)) ? matched : null;
  const pick = (s: Side) => { if (!folding && s !== side) { setSide(s); setSwapped(true); } };
  // F4.71: one call; the waves play once the books say the customer was reminded
  const remind = (party_id: string) => {
    if (busy) return;
    setPinged(party_id);
    void act(REMIND, [() => rpcId('inv', 'remind', { party_id })],
      () => (opened === null ? peek<Page>('inv', 'screen', books)?.parties.some((x) => x.party_id === party_id && x.reminded) : peek<Opened>('inv', 'invoice_open', { id: opened })?.reminded) ?? false);
  };
  // F4.31, F4.64; refused (a colleague matched it, or asked to reverse it), the books are read again
  const match = (w: Waiting) => {
    if (busy) return;
    let since = 0;
    void act(MATCH, [async () => {
      await rpc('inv', 'allocate', { debit_line_id: w.debit_line_id, credit_line_id: w.credit_line_id, amount: w.amount });
      since = performance.now();
      if (!still()) setFolding(page);
    }], () => since > 0, { refusalRereads: true }).then(() => {
      if (since === 0) return;
      const finish = () => { setFolding(null); setMatched(w); };
      if (still()) finish(); else setTimeout(finish, Math.max(0, FOLD - (performance.now() - since)));
    });
  };

  // F4.80: what is typed of the invoice opened
  const key = opened ?? '';
  const typed = kept.get(key) ?? base;
  const making = outcome.busy && [MAKE, SAVE, SUBMIT, DISCARD].includes(outcome.action);
  const change = (f: (t: Typed) => Typed) => { if (base && !making) changeInvoice(key, f, base); };
  const make = (invoice: Record<string, unknown>) => {
    if (busy) return;
    let made = '';
    void act(MAKE, [async () => { made = uuidOf(await rpc<unknown>('inv', 'invoice_create', { invoice }), 'invoice_create'); if (here()) dropInvoice(NEW); }], () => made !== '')
      .then(() => { if (made && here()) setOpened(made); });
  };
  // F4.60: at the version it was opened at; what the desk holds is then what the books hold
  const saveCall = (invoice: Record<string, unknown>, then: (version: number) => void) => async () => {
    const version = await rpc<number>('inv', 'invoice_update', { id: key, draft_version: typed?.version, invoice });
    if (here()) changeInvoice(key, (t) => ({ ...t, version }), base ?? undefined);
    then(version);
  };
  const save = (invoice: Record<string, unknown>) => {
    if (busy) return;
    let saved = false;
    void act(SAVE, [saveCall(invoice, () => { saved = true; })], () => saved).then(() => { if (saved && here()) dropInvoice(key); });
  };
  // C7.19: what is typed is saved first; what goes is the version shown; a refused submit leaves it saved
  const submit = (invoice: Record<string, unknown>) => {
    if (busy || !o || !base) return;
    let version = o.draft.version;
    let saved = false;
    void act(SUBMIT, [
      ...(isChanged(typed ?? undefined, base) ? [saveCall(invoice, (v) => { version = v; saved = true; })] : []),
      async () => { await rpc('core', 'draft_finish', { id: o.draft.id, version, action: 'submit' }); saved = true; },
    ], () => peek<Opened>('inv', 'invoice_open', { id: key })?.draft.status === 'submitted').then(() => { if (saved && here()) dropInvoice(key); });
  };
  const discard = (reason: string) => {
    if (busy || !o) return;
    let gone = false;
    void act(DISCARD, [async () => { await rpc('core', 'draft_finish', { id: o.draft.id, version: o.draft.version, action: 'discard', reason }); gone = true; }], () => gone)
      .then(() => { if (gone && here()) { dropInvoice(key); setOpened(null); } });
  };
  const withdraw = () => {
    if (busy || !o) return;
    void act(WITHDRAW, [() => rpc('core', 'draft_withdraw', { id: o.draft.id })], () => peek<Opened>('inv', 'invoice_open', { id: key })?.draft.status === 'draft');
  };
  const addParty = (party: Record<string, unknown>, name: string) => {
    if (busy) return;
    let id = '';
    void act(PARTY, [async () => {
      id = uuidOf(await rpc<unknown>('core', 'party_create', { party }), 'party_create');
      if (here()) changeInvoice(key, (t) => ({ ...t, customer: { id, text: name } }));
    }], () => peek<Form>('inv', 'invoice_form')?.customers.some((c) => c.id === id) ?? false).then(() => { if (id && here()) changeInvoice(key, (t) => ({ ...t, adding: null })); });
  };
  // F4.87: a purchase has no fields here: its draft goes as it is, or is discarded, and its paper waits in the Inbox again (F2.4)
  const submitPurchase = () => {
    if (busy || !o) return;
    void act(SUBMIT, [() => rpc('core', 'draft_finish', { id: o.draft.id, version: o.draft.version, action: 'submit' })], () => peek<Opened>('inv', 'invoice_open', { id: key })?.draft.status === 'submitted');
  };
  const settle = (s: typeof settling) => { if (!outcome.busy) { setSettling(s); window.scrollTo({ top: 0 }); } };
  const one = () => {
    const title = opened === NEW ? tr('New invoice') : o?.number ?? o?.piece_ref ?? '';
    const who = opened === NEW ? (typed?.customer.id ? tr`for ${typed.customer.text}` : '') : o ? (o.entry ? o.party.name : o.kind === 'sale' ? tr`draft for ${o.party.name}` : tr`draft from ${o.party.name}`) : '';
    const refused = outcome.refused;
    const started = kept0 !== null && opened === kept0 && (kept0 === NEW) === (settling === null) ? (
      <div className="nv-note" role="note"><b>{kept0 === NEW ? tr('An invoice you had started is here') : tr('A payment you had started is here')}</b><span>{tr('Finish it or cancel it, then type the command again.')}</span></div>
    ) : null;
    if (settling && o) {
      const back = () => { setSettling(null); setKept0(null); };
      const name = o.number ?? '';
      return (
        <>
          <div className="j-bar"><button type="button" className="nv-back" onClick={() => { settle(null); }}><BackIcon />{name}</button>
            <span className="nv-name">{settling.what === 'payment' ? tr('Record payment') : tr('Credit note')}<span>{settling.what === 'credit' ? tr`on ${name}, ${o.party.name}` : o.kind === 'sale' ? tr`from ${o.party.name}#person` : tr`to ${o.party.name}#person`}</span></span></div>
          {settling.what === 'payment' ? started : null}
          {settling.what === 'payment' ? <PaymentDesk o={o} outcome={outcome} busy={busy} onDone={back} /> : <CreditDesk invoiceId={o.id} id={settling.id} outcome={outcome} busy={busy} onDone={back} />}
        </>
      );
    }
    const purchase = writes && o !== undefined && o.kind === 'purchase' && o.draft.mine && ['draft', 'rejected'].includes(o.draft.status);
    return (
      <>
        <div className="j-bar"><button type="button" className="nv-back" onClick={() => { show(null); }}><BackIcon />{tr('All invoices')}</button><span className="nv-name">{title}<span>{who}</span></span></div>
        {o?.draft.reason && opened !== NEW ? <div className="nv-note" role="note"><b>{tr`Sent back${o.draft.by === null ? '' : tr` by ${firstName(o.draft.by)}`}`}</b><span>{o.draft.reason}</span></div> : null}
        {started}
        {typed && form && (opened === NEW || editable) ? (
          <InvoiceForm key={key} typed={typed} o={opened === NEW ? null : o ?? null} form={form} changed={base !== null && isChanged(typed, base)} busy={busy} held={making}
            stale={!busy && opened !== NEW && o !== undefined && typed.version !== o.draft.version}
            refused={outcome.action === PARTY ? null : refused} partyRefused={outcome.action === PARTY ? refused : null}
            onTyped={change} onReload={() => { dropInvoice(key); }} onAddParty={addParty} onMake={make} onSave={save} onSubmit={submit} onDiscard={discard} onCancel={() => { dropInvoice(NEW); show(null); }} />
        ) : o && !editable ? (
          <>
            {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
            <InvoiceView key={o.id} o={o} busy={busy} pinged={outcome.moment && outcome.action === REMIND} onRemind={o.kind === 'sale' && o.late !== null && !o.reminded && session.role !== 'auditor' ? () => { remind(o.party.id); } : null}
              onWithdraw={writes && o.draft.mine && o.draft.status === 'submitted' ? withdraw : null}
              onPay={writes ? () => { settle({ what: 'payment' }); } : null} onCredit={writes ? (id) => { settle({ what: 'credit', id }); } : null}
              onSubmit={purchase ? submitPurchase : null} onDiscard={purchase ? discard : null} />
          </>
        ) : <section className="nv nv-wait" aria-busy="true" aria-label={tr('Opening')}></section>}
      </>
    );
  };

  return (
    <>
      <Header title={tr('Invoices')} headline={tr(words.headline)} period={monthYear(page.as_of)} figures={
        <Pair left={{ value: formatAmount(page.invoiced), label: tr('Invoiced') }} right={{ value: formatAmount(page.settled), label: tr(words.settled) }}
          mark={page.even ? <span className="pair-mark" role="img" aria-label={tr('In sync')}><EqualsIcon size={20} stroke="2.4" /></span>
            : <span className="pair-mark differs" role="img" aria-label={tr('Out of sync')}><NotEqualsIcon size={20} /></span>} />
      } />
      {opened !== null || coming !== null ? one() : <>
      <div className="j-bar">
        <div role="tablist" aria-label={tr('Side')} className="j-tabs iv-sides">
          {SIDES.map((s) => <button key={s.key} type="button" className="j-tab" role="tab" aria-selected={side === s.key} onClick={() => { pick(s.key); }}>{tr(s.name)}</button>)}
        </div>
        {/* F4.77; a purchase starts from its paper (F2.10) */}
        {writes ? <><span className="j-space"></span>{side === 'customers'
          ? <button type="button" className="j-all" onClick={() => { show(NEW); }}><PlusIcon />{kept.has(NEW) ? tr('Go on with the new invoice') : tr('New invoice')}</button>
          : <Link className="j-all" to="/inbox"><PlusIcon />{tr('Add a paper')}</Link>}</> : null}
      </div>
      {outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null}
      <section className={`iv-lanes${swapped ? (side === 'customers' ? ' swapC' : ' swapS') : ''}`} aria-label={tr('Invoice timeline')}>
        <div className="iv-time" ref={at({ '--today': pc(place(page.as_of, page)) })}>
          <div className="iv-months"><span></span><div>{monthsOf(page).map((m) => <span key={m.name} ref={at({ '--at': pc(m.at) })}>{m.name}</span>)}</div></div>
          <div className="iv-grid" aria-hidden="true">{monthsOf(page).map((m) => <i key={m.name} ref={at({ '--at': pc(m.at) })}></i>)}
            <span>{tr`Today, ${formatDate(page.as_of)}`}</span></div>
          {page.parties.map((p, n) => (
            <Lane key={n} p={p} page={page} pinged={pinged === p.party_id && outcome.moment && outcome.action === REMIND} matched={shown}
              kept={kept} onOpen={show} onRemind={side === 'customers' && p.late !== null && session.role !== 'auditor' ? () => { remind(p.party_id); } : null} />
          ))}
          {page.parties.length ? null : <p className="iv-empty">{side === 'customers' ? tr('No customer owes you anything this month') : tr('You owe no supplier anything this month')}</p>}
        </div>
      </section>
      {of.pages.length || page.next !== null ? (
        <div className="iv-more">
          {of.pages.length ? <button type="button" className="j-out" onClick={() => { of.setPages([]); }}>{tr('First page')}</button> : null}
          {page.next === null ? null : <button type="button" className="j-out" onClick={() => { if (page.next !== null) of.setPages([...of.pages, page.next]); }}>{tr('Next 50')}</button>}
        </div>
      ) : null}
      <Aged page={page} name={tr(words.name)} />
      {page.waiting ? <Match key={page.waiting.entry_id} w={page.waiting} side={side} folding={folding !== null} onMatch={session.role === 'accountant' ? () => { if (page.waiting) match(page.waiting); } : null} /> : null}
      {shown ? (
        <div className="iv-done" role="status"><span className="iv-letter">{shown.letter}</span><span><b>{shown.number}</b>{tr` settled by ${shown.ref} of ${formatDate(shown.date)}`}</span>
          <Link to="/journal" state={{ row: `e${shown.entry_id}`, date: shown.date } satisfies At}>{tr('See it in Journal')}</Link></div>
      ) : null}
      </>}
    </>
  );
}
