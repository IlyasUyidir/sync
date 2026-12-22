import { useState } from 'react';
import { Link } from 'react-router';
import { act, useOutcome } from '../../core/api/action';
import { rpc, rpcId } from '../../core/api/client';
import { peek, useReading, useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, isZero, monthYear, plural, type Amount, type IsoDate } from '../../core/format';
import { Header, Pair } from '../../core/header/Header';
import { EqualsIcon, NotEqualsIcon, UnequalIcon } from '../../core/icons';
import type { At } from '../../core/journal/JournalScreen';
import { Refusal } from '../../core/Pages';
import type { Session } from '../../core/session/session';
import { barOf, monthsOf, place, share, weight, type Invoice } from './timeline';
import '../../core/journal/journal.css';
import './inv.css';

type Side = 'customers' | 'suppliers';
type Party = {
  party_id: string; name: string; invoiced: Amount; settled: Amount; open: Amount; late: number | null; reminded: boolean; invoices: Invoice[];
};
/** F4.75: a payment not used up, and the open invoice of the same amount. */
export type Waiting = {
  party_id: string; party: string; entry_id: number | string; ref: string; label: string; date: IsoDate;
  invoice_id: string; number: string; due: IsoDate; amount: Amount; debit_line_id: number | string; credit_line_id: number | string; letter: string;
};
/** F4.73: inv.screen(). */
export type Page = {
  as_of: IsoDate; side: Side; from: IsoDate; to: IsoDate; invoiced: Amount; settled: Amount; even: boolean; parties: Party[]; count: number; next: string | null;
  aged: { open: Amount; not_due: Amount; d1_30: Amount; d31_60: Amount; over_60: Amount; unapplied: Amount }; waiting: Waiting | null;
};

const SIDES: { key: Side; name: string; headline: string; settled: string }[] = [
  { key: 'customers', name: 'Customers', headline: 'Owed to you', settled: 'Collected' },
  { key: 'suppliers', name: 'Suppliers', headline: 'You owe', settled: 'Paid' },
];
const REMIND = 'inv-remind';
const MATCH = 'inv-match';
const ACTIONS = [REMIND, MATCH] as const;
/** P9.6: how long the payment takes to fold before its letter drops. */
const FOLD = 450;
const still = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

/** P8.10: positions only known at run time, as custom properties. */
const at = (vars: Record<string, string>) => (el: HTMLElement | null) => {
  if (el) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v);
};
const pc = (n: number) => `${n}%`;

/** One invoice on the timeline: from its date to its due date, filled by what settled it, then the days it is late. */
function Bar({ i, page, ping, waiting, just }: { i: Invoice; page: Page; ping: boolean; waiting: Waiting | null; just: string | null }) {
  const b = barOf(i, page);
  const paid = isZero(i.open);
  const some = !isZero(i.settled);
  const amount = paid ? 'paid' : `${formatAmount(i.open)}${some ? ' left' : ''}`;
  const credited = isZero(i.credited) ? '' : `, ${formatAmount(i.credited)} credited`;
  return (
    <div className="iv-bar" title={`${i.number}, ${formatAmount(i.total)}${credited}, due ${formatDate(i.due)}`} ref={at({ '--x': pc(b.x), '--w': pc(b.w) })}>
      <span className="iv-no"><b>{i.number}</b><span>{amount}</span></span>
      <div className={i.late === null ? 'iv-span' : 'iv-span late'}><i className={just === null ? 'iv-fill' : 'iv-fill fill'} ref={at({ '--paid': pc(share(i.settled, i.total)) })}></i></div>
      {i.late === null ? null : (
        <div className="iv-late" ref={at({ '--lx': pc(b.due), '--lw': pc(b.late) })}><span>{plural(i.late, 'day', 'days')}</span>
          {ping ? <span className="iv-ping" aria-hidden="true"><i className="wave"></i><i className="wave"></i><i className="wave"></i></span> : null}</div>
      )}
      {i.dots.map((d) => (
        <span key={d.letter} className={d.letter === just ? 'iv-dot drop' : 'iv-dot'} title={`${formatAmount(d.amount)} on ${formatDate(d.date)}, letter ${d.letter}`}
          ref={at({ '--at': pc(Math.min(place(d.date, page), b.due)) })}>{d.letter}</span>
      ))}
      {waiting ? <span className="iv-dot asks" title="A payment of the same amount waits for its invoice" ref={at({ '--at': pc(place(waiting.date, page)) })}>?</span> : null}
    </div>
  );
}

function Lane({ p, page, pinged, matched, onRemind }: { p: Party; page: Page; pinged: boolean; matched: Waiting | null; onRemind: (() => void) | null }) {
  const even = isZero(p.open);
  const late = p.late !== null;
  const note = even ? 'All paid' : late ? '' : `${formatAmount(p.open)} not due yet`;
  return (
    <div className="iv-lane">
      <div className="iv-who">
        <div className="iv-name">{p.name}</div>
        <div className="iv-sums"><span>{formatAmount(p.invoiced)}</span>
          <span role="img" aria-label={even ? 'Fully paid' : 'Not fully paid'} className={even ? 'iv-mark even' : late ? 'iv-mark late' : 'iv-mark'}>
            {even ? <EqualsIcon size={12} stroke="3" /> : <UnequalIcon />}
          </span><span>{formatAmount(p.settled)}</span></div>
        <div className="iv-note"><span>{note}</span>
          {onRemind && !p.reminded ? <button type="button" className="iv-remind" aria-label={`Remind ${p.name}`} onClick={onRemind}>Remind</button> : null}
          {page.side === 'customers' && late && p.reminded ? <span className="iv-reminded">Reminded today</span> : null}
        </div>
      </div>
      <div className="iv-bars">
        {/* by place, as the lanes: the bars of one side refill into the other's (P9.6) */}
        {p.invoices.map((i, n) => (
          <Bar key={n} i={i} page={page} ping={pinged && i.late !== null} waiting={page.waiting?.invoice_id === i.id ? page.waiting : null}
            just={matched?.invoice_id === i.id ? matched.letter : null} />
        ))}
      </div>
    </div>
  );
}

function Aged({ page, name }: { page: Page; name: string }) {
  const { aged } = page;
  const parts = [
    { key: 'due', name: 'Not due yet', amount: aged.not_due }, { key: 'd30', name: '1 to 30 days late', amount: aged.d1_30 },
    { key: 'd60', name: '31 to 60 days late', amount: aged.d31_60 }, { key: 'over', name: 'Over 60 days late', amount: aged.over_60 },
  ];
  const of = (a: Amount) => (isZero(a) ? ' none' : '');
  return (
    <section aria-label="Aged balance" className="iv-aged">
      <div className="iv-aged-head"><h2>{`Aged balance, ${name.toLowerCase()}`}</h2>
        <span>{`${formatAmount(aged.open)} open${isZero(aged.unapplied) ? '' : `, ${formatAmount(aged.unapplied)} not applied yet`}`}</span></div>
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
    <section className={folding ? 'iv-wait fold' : 'iv-wait'} aria-label="Payment to match">
      <div className="iv-wait-head">
        <h2>Payment to match</h2>
        <div className="iv-wait-line"><span>{`${w.ref} → ${w.number}`}</span><span>{`${formatAmount(w.amount)} = ${formatAmount(w.amount)}`}</span></div>
        <span className="iv-same">Same amount</span>
      </div>
      <div className="iv-rows">
        <div className="iv-row"><span className="iv-what">{`${w.party} `}<span>{w.label}</span></span><span className="iv-when">{formatDate(w.date)}</span>
          <span className="iv-amt">{`${side === 'customers' ? '+' : '−'}${formatAmount(w.amount)}`}</span></div>
        <div className="iv-row"><span className="iv-what">{`${w.number} `}<span>{w.party}</span></span><span className="iv-when">{`due ${formatDate(w.due)}`}</span>
          <span className="iv-amt">{formatAmount(w.amount)}</span></div>
      </div>
      <div className="iv-wait-acts">
        <Link className="j-out" to="/journal" state={{ row: `e${w.entry_id}`, date: w.date } satisfies At}>Open in Journal</Link>
        {onMatch ? <button type="button" className="iv-act" onClick={onMatch}>{`Match, letter ${w.letter}`}</button> : null}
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
export function InvoicesScreen({ session }: { session: Session }) {
  const customers = usePage('customers');
  const suppliers = usePage('suppliers');
  const [side, setSide] = useState<Side>('customers');
  // P9.6: a side slides in from its own end once it is picked, not when the screen opens
  const [swapped, setSwapped] = useState(false);
  const [pinged, setPinged] = useState<string | null>(null);
  // F4.75, P9.6: the payment just matched: it folds over the books as they were, then its letter drops on the new ones
  const [folding, setFolding] = useState<Page | null>(null);
  const [matched, setMatched] = useState<Waiting | null>(null);
  const outcome = useOutcome(ACTIONS);
  const reading = useReading();
  const busy = outcome.busy || reading || folding !== null;
  if (!customers.page || !suppliers.page) return <Header title="Invoices" headline="" period={monthYear(session.today)} />;

  const of = side === 'customers' ? customers : suppliers;
  const page = folding ?? of.page;
  const words = SIDES.find((s) => s.key === side);
  if (!page || !words) return null;
  const books = { side, after: of.pages.at(-1) ?? null };
  const shown = matched && page.parties.some((p) => p.invoices.some((i) => i.id === matched.invoice_id)) ? matched : null;
  const pick = (s: Side) => { if (!folding && s !== side) { setSide(s); setSwapped(true); } };
  // F4.71: one call; the waves play once the books say the customer was reminded
  const remind = (p: Party) => {
    if (busy) return;
    setPinged(p.party_id);
    void act(REMIND, [() => rpcId('inv', 'remind', { party_id: p.party_id })],
      () => peek<Page>('inv', 'screen', books)?.parties.some((x) => x.party_id === p.party_id && x.reminded) ?? false);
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

  return (
    <>
      <Header title="Invoices" headline={words.headline} period={monthYear(page.as_of)} figures={
        <Pair left={{ value: formatAmount(page.invoiced), label: 'Invoiced' }} right={{ value: formatAmount(page.settled), label: words.settled }}
          mark={page.even ? <span className="pair-mark" role="img" aria-label="In sync"><EqualsIcon size={20} stroke="2.4" /></span>
            : <span className="pair-mark differs" role="img" aria-label="Out of sync"><NotEqualsIcon size={20} /></span>} />
      } />
      <div className="j-bar">
        <div role="tablist" aria-label="Side" className="j-tabs iv-sides">
          {SIDES.map((s) => <button key={s.key} type="button" className="j-tab" role="tab" aria-selected={side === s.key} onClick={() => { pick(s.key); }}>{s.name}</button>)}
        </div>
      </div>
      {outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null}
      <section className={`iv-lanes${swapped ? (side === 'customers' ? ' swapC' : ' swapS') : ''}`} aria-label="Invoice timeline">
        <div className="iv-time" ref={at({ '--today': pc(place(page.as_of, page)) })}>
          <div className="iv-months"><span></span><div>{monthsOf(page).map((m) => <span key={m.name} ref={at({ '--at': pc(m.at) })}>{m.name}</span>)}</div></div>
          <div className="iv-grid" aria-hidden="true">{monthsOf(page).map((m) => <i key={m.name} ref={at({ '--at': pc(m.at) })}></i>)}
            <span>{`Today, ${formatDate(page.as_of)}`}</span></div>
          {page.parties.map((p, n) => (
            <Lane key={n} p={p} page={page} pinged={pinged === p.party_id && outcome.moment && outcome.action === REMIND} matched={shown}
              onRemind={side === 'customers' && p.late !== null && session.role !== 'auditor' ? () => { remind(p); } : null} />
          ))}
          {page.parties.length ? null : <p className="iv-empty">{side === 'customers' ? 'No customer owes you anything this month' : 'You owe no supplier anything this month'}</p>}
        </div>
      </section>
      {of.pages.length || page.next !== null ? (
        <div className="iv-more">
          {of.pages.length ? <button type="button" className="j-out" onClick={() => { of.setPages([]); }}>First page</button> : null}
          {page.next === null ? null : <button type="button" className="j-out" onClick={() => { if (page.next !== null) of.setPages([...of.pages, page.next]); }}>Next 50</button>}
        </div>
      ) : null}
      <Aged page={page} name={words.name} />
      {page.waiting ? <Match key={page.waiting.entry_id} w={page.waiting} side={side} folding={folding !== null} onMatch={session.role === 'accountant' ? () => { if (page.waiting) match(page.waiting); } : null} /> : null}
      {shown ? (
        <div className="iv-done" role="status"><span className="iv-letter">{shown.letter}</span><span><b>{shown.number}</b>{` settled by ${shown.ref} of ${formatDate(shown.date)}`}</span>
          <Link to="/journal" state={{ row: `e${shown.entry_id}`, date: shown.date } satisfies At}>See it in Journal</Link></div>
      ) : null}
    </>
  );
}
