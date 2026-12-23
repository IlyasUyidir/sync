import { useState } from 'react';
import { act, useOutcome } from '../../core/api/action';
import { ApiError, currentEpoch, rpc, uuidOf } from '../../core/api/client';
import { useReading, useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, monthYear, plural, type IsoDate } from '../../core/format';
import { Header } from '../../core/header/Header';
import { BankHead, BooksHead, EqualsIcon, NotEqualsIcon, PlusIcon } from '../../core/icons';
import { useCheck } from '../../core/journal/useCheck';
import { Refusal } from '../../core/Pages';
import type { Session } from '../../core/session/session';
import { ImportDesk } from './ImportDesk';
import { Line, type Acts, type Pick } from './Line';
import type { Group, Page, Row, StatementRow } from './types';
import { Waterfall } from './Waterfall';
import '../../core/journal/journal.css';
import '../../core/journal/editor.css';
import './bank.css';

const MATCH = 'bank-match';
const TIE = 'bank-tie';
const PAY = 'bank-pay';
export const ADD = 'bank-add';
const HAND = 'bank-hand';
const UNDO = 'bank-undo';
export const IMPORT = 'bank-import';
export const VOID = 'bank-void';
const ACTIONS = [MATCH, TIE, PAY, ADD, HAND, UNDO, IMPORT, VOID] as const;
/** P9.6: how long a matched line takes to fold, as the mockup. */
const FOLD = 620;
const still = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;
const keyOf = (r: Row) => `${r.side}${r.id}`;
const flip = (s: ReadonlySet<number>, id: number) => { const n = new Set(s); if (!n.delete(id)) n.add(id); return n; };

type Picked = { statement: ReadonlySet<number>; books: ReadonlySet<number> };
const NONE: Picked = { statement: new Set(), books: new Set() };

/** F5.42: one matched group, the bank's line and the entries that explain it. */
function Matched({ g, asking, busy, onAsk, onUndo }: { g: Group; asking: boolean; busy: boolean; onAsk: ((on: boolean) => void) | null; onUndo: (reason: string) => void }) {
  const [reason, setReason] = useState('');
  const more = (n: number) => (n > 1 ? ` and ${n - 1} more` : '');
  const first = g.entries[0];
  return (
    <>
      <div className="bk-same">
        <div><span className="bk-soft">{formatDate(g.date)}</span><span>{`${g.label}${more(g.lines)}`}</span><b>{formatAmount(g.amount, true)}</b></div>
        <div className="bk-dot"><span aria-hidden="true"></span></div>
        <div><b>{formatAmount(g.amount, true)}</b><span>{`${first?.ref ?? ''}${more(g.entries.length)}`}</span><span className="bk-soft">{first?.piece_ref ?? ''}</span>
          {onAsk && !asking ? <button type="button" className="bk-undo" aria-label={`Undo the match of ${g.label}, ${formatDate(g.date)}`} onClick={() => { setReason(''); onAsk(true); }}>Undo</button> : null}</div>
      </div>
      {onAsk && asking ? (
        <form className="bk-ask" aria-label="Undo a match" onSubmit={(e) => { e.preventDefault(); if (reason.trim() !== '' && !busy) onUndo(reason.trim()); }}>
          <label htmlFor="bk-why">Why undo it</label>
          <input id="bk-why" className="bk-in" value={reason} autoFocus onChange={(e) => { setReason(e.target.value); }} />
          <button type="submit" className="j-outv" disabled={reason.trim() === '' || busy}>Undo the match</button>
          <button type="button" className="j-out" onClick={() => { onAsk(false); }}>Keep it</button>
        </form>
      ) : null}
    </>
  );
}

/** F5.47: what is picked by hand, both sides added up by the database. */
function Hand({ picked, busy, onMatch, onLeave }: { picked: Picked; busy: boolean; onMatch: (note: string) => void; onLeave: () => void }) {
  const [note, setNote] = useState('');
  const ids = { statement_line_ids: [...picked.statement], entry_line_ids: [...picked.books] };
  const some = ids.statement_line_ids.length + ids.entry_line_ids.length > 0;
  const check = useCheck<{ statement: Row['amount']; books: Row['amount']; apart: Row['amount']; ready: boolean }>('match_check', some ? JSON.stringify(ids) : null, busy, 'bank');
  const told = some ? check.answer : null;
  return (
    <section className="bk-hand" aria-label="Match by hand">
      <p>{told ? <><b>{formatAmount(told.statement, true)}</b> on the statement, <b>{formatAmount(told.books, true)}</b> in your books{told.ready ? '' : `, ${formatAmount(told.apart)} apart`}</> : 'Pick one line on one side, and what explains it on the other'}</p>
      <input className="bk-in" aria-label="Note" placeholder="Note, if it needs one" value={note} onChange={(e) => { setNote(e.target.value); }} />
      <button type="button" className="j-out" onClick={onLeave}>Cancel</button>
      <button type="button" className="bk-act" disabled={busy || !check.fresh || told?.ready !== true} onClick={() => { onMatch(note.trim()); }}>Match them</button>
      {check.refused ? <Refusal sentence={check.refused.sentence} code={check.refused.code} /> : null}
    </section>
  );
}

/** F5.41: the bank's statement against the books, line by line. */
export function BankScreen({ session }: { session: Session }) {
  const [account, setAccount] = useState<string | null>(null);
  const answer = useRpc<Page>('bank', 'screen', { account_no: account });
  const [last, setLast] = useState<Page | undefined>(answer);
  if (answer && answer !== last) setLast(answer);
  const [open, setOpen] = useState(false);
  const [adding, setAdding] = useState<number | null>(null);
  const [picked, setPicked] = useState<Picked | null>(null);
  const [asking, setAsking] = useState<number | null>(null);
  const [importing, setImporting] = useState(false);
  // P9.6: the line just matched folds over the books as they were; then the new ones show
  const [folding, setFolding] = useState<{ page: Page; key: string } | null>(null);
  const [just, setJust] = useState(false);
  const outcome = useOutcome(ACTIONS);
  const reading = useReading();
  const busy = outcome.busy || reading || folding !== null;
  const page = folding?.page ?? answer ?? last;
  if (!page) return <Header title="Bank" headline="" period={monthYear(session.today)} />;

  const writes = session.role === 'accountant';
  const { journal } = page;
  const sent = currentEpoch();
  const here = () => sent === currentEpoch();
  const run = (action: string, calls: (() => Promise<unknown>)[], then?: () => void) => {
    if (busy) return;
    setJust(false);
    let done = false;
    void act(action, [...calls, () => { done = true; return Promise.resolve(); }], () => done, { refusalRereads: true }).then(() => { if (done && here()) then?.(); });
  };
  // F5.31; refused (a colleague matched it), the books are read again
  const match = (r: StatementRow, entry_line_id: number) => {
    if (busy) return;
    let since = 0;
    setJust(false);
    void act(MATCH, [async () => {
      await rpc('bank', 'match', { statement_line_ids: [r.id], entry_line_ids: [entry_line_id] });
      since = performance.now();
      if (!still()) setFolding({ page, key: keyOf(r) });
    }], () => since > 0, { refusalRereads: true }).then(() => {
      if (since === 0) return;
      const finish = () => { setFolding(null); setJust(true); };
      if (still()) finish(); else setTimeout(finish, Math.max(0, FOLD - (performance.now() - since)));
    });
  };
  const link = (draft_id: () => string, r: StatementRow) => () => rpc('bank', 'draft_link', { draft_id: draft_id(), statement_line_id: r.id });
  // F5.45, F5.46: a draft made for a line that is refused to it is of no use: it goes, and nothing is left to book twice
  const linkNew = (draft_id: () => string, r: StatementRow) => async () => {
    try { await link(draft_id, r)(); } catch (e) {
      if (e instanceof ApiError) await rpc('core', 'draft_discard', { id: draft_id(), reason: 'Its statement line was taken' }).catch(() => undefined);
      throw e;
    }
  };
  const acts: Acts | null = writes ? {
    onMatch: match,
    // F5.46: a draft waiting for its stamp is taken back by its maker, tied to the line, and submitted again
    onTie: (r, d) => {
      const id = () => d.draft_id;
      run(TIE, d.status === 'submitted' ? [() => rpc('core', 'draft_withdraw', { id: id() }), link(id, r), () => rpc('core', 'draft_submit', { id: id() })] : [link(id, r)]);
    },
    // F5.46, P8.2: the payment of the invoice, tied to the line, on its way to its stamp
    onPay: (r, i) => {
      let id = '';
      run(PAY, [async () => {
        id = uuidOf(await rpc<unknown>('inv', 'payment_draft', { party_id: i.party_id, allocate: [{ invoice_id: i.invoice_id }], method: 'transfer', reference: r.ref ?? r.label, date: r.date, journal }), 'payment_draft');
      }, linkNew(() => id, r), () => rpc('core', 'draft_submit', { id })]);
    },
    onAdd: (r) => { setPicked(null); setAdding(adding === r.id ? null : r.id); },
    // F5.45
    onEntry: (r, draft) => {
      let id = '';
      run(ADD, [async () => { id = uuidOf((await rpc<{ id: unknown }>('core', 'draft_save', { draft })).id, 'draft_save'); }, linkNew(() => id, r), () => rpc('core', 'draft_submit', { id })], () => { setAdding(null); });
    },
  } : null;

  const headline = page.bank === null ? 'No bank account yet' : `${page.bank}, account ending ${page.ending ?? ''}`;
  const header = <Header title="Bank" headline={headline} period={monthYear(page.as_of)} />;
  if (importing && page.account_no !== null && page.bank !== null) {
    return <>{header}<ImportDesk key={page.account_no} account={page.account_no} bank={page.bank} outcome={outcome} busy={busy} onRun={run} onBack={() => { setImporting(false); }} /></>;
  }
  const pick: Pick | null = picked === null ? null : { has: (side, id) => picked[side].has(id), flip: (side, id) => { setPicked({ ...picked, [side]: flip(picked[side], id) }); } };
  const bar = writes || page.accounts.length > 1;
  // its draft made and tied, a line has no form any more: why the draft was not submitted shows over the lines
  const form = page.rows.some((r) => r.side === 'statement' && r.id === adding && r.match?.kind !== 'draft') ? adding : null;
  const said = outcome.refused && (outcome.action !== ADD || form === null) ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null;
  const day = (d: IsoDate | null | undefined) => (d ? formatDate(d) : '');
  return (
    <>
      {header}
      <div className={bar ? 'bk' : 'bk bare'}>
        {bar ? (
          <div className="j-bar">
            {page.accounts.length > 1 ? (
              <div role="tablist" aria-label="Bank account" className="j-tabs">
                {page.accounts.map((a) => <button key={a.account_no} type="button" className="j-tab" role="tab" aria-selected={a.account_no === page.account_no}
                  onClick={() => { if (!busy) { setAccount(a.account_no); setAdding(null); setPicked(null); setJust(false); } }}>{`${a.bank} ${a.account_no}`}</button>)}
              </div>
            ) : null}
            <span className="j-space"></span>
            {writes && page.statement && page.open + page.waits > 0 ? (
              <button type="button" className="j-out" aria-pressed={picked !== null} onClick={() => { setAdding(null); setPicked(picked === null ? NONE : null); }}>Match by hand</button>
            ) : null}
            {writes && page.account_no !== null ? <button type="button" className="j-all" onClick={() => { setImporting(true); }}><PlusIcon />Add a statement</button> : null}
          </div>
        ) : null}
        {said}
        {picked ? <Hand picked={picked} busy={busy} onLeave={() => { setPicked(null); }}
          onMatch={(note) => { run(HAND, [() => rpc('bank', 'match', { statement_line_ids: [...picked.statement], entry_line_ids: [...picked.books], note: note || null })], () => { setPicked(null); setJust(true); }); }} /> : null}
        {page.statement === null ? (
          <section className="bk-card bk-none" aria-label="Statement against your books"><h2>No statement yet</h2><p>{writes ? 'Add the file your bank gives you, and each line finds its entry.' : 'It shows here once the accountant adds one.'}</p></section>
        ) : (
          <>
            <section className="bk-card" aria-label="Statement against your books">
              <i className="bk-seam" aria-hidden="true"></i>
              <div className="bk-3 bk-heads">
                <div className="bk-head left"><BankHead />Statement<span>{`up to ${day(page.statement.date_to)}`}</span></div>
                <span></span>
                <div className="bk-head"><BooksHead />Your books<span>{page.reconciled ? `last reconciled ${day(page.reconciled)}` : 'not reconciled yet'}</span></div>
              </div>
              <div className="bk-3 bk-band">
                <div className="bk-sum left"><div>{formatAmount(page.matched.amount, true)}</div><div>{plural(page.matched.lines, 'line', 'lines')}</div></div>
                <div className="bk-mid">
                  <span role="img" aria-label="In sync" className="bk-eq"><EqualsIcon size={20} stroke="2.4" /></span>
                  <button type="button" className="bk-show" aria-expanded={open} onClick={() => { setOpen(!open); setAsking(null); }}>{open ? 'Hide' : 'Show'}</button>
                </div>
                <div className="bk-sum"><div>{formatAmount(page.matched.amount, true)}</div><div>{plural(page.matched.entries, 'entry', 'entries')}</div></div>
              </div>
              {open ? <div className="bk-list">{page.matched.groups.map((g) => (
                <Matched key={g.group_id} g={g} asking={asking === g.group_id} busy={busy} onAsk={writes ? (on) => { setAsking(on ? g.group_id : null); } : null}
                  onUndo={(reason) => { run(UNDO, [() => rpc('bank', 'unmatch', { group_id: g.group_id, reason })], () => { setAsking(null); }); }} />
              ))}</div> : null}
              {page.rows.map((r) => (
                <Line key={keyOf(r)} r={r} folding={folding?.key === keyOf(r)} busy={busy} acts={picked ? null : acts} adding={form === r.id && r.side === 'statement'}
                  refused={outcome.action === ADD ? outcome.refused : null} pick={pick} onLeave={() => { setAdding(null); }} />
              ))}
              {page.more ? <p className="bk-more">{`${plural(page.more, 'more line', 'more lines')} after these`}</p> : null}
              <div className="bk-3 bk-foot">
                <div className="bk-total left"><div>{page.statement_balance ? formatAmount(page.statement_balance) : ''}</div><div>{`Statement, ${day(page.statement.date_to)}`}</div></div>
                <div className="bk-mid">
                  {page.even ? <span className={just ? 'bk-big snap' : 'bk-big'} role="img" aria-label="In sync"><EqualsIcon size={30} stroke="2.4" /></span>
                    : <span className="bk-big ne" role="img" aria-label="Out of sync"><NotEqualsIcon size={30} /></span>}
                  <span className={page.even ? 'bk-gap' : 'bk-gap ne'}>{page.even ? `In sync${page.waits ? `, ${page.waits} on ${page.waits === 1 ? 'its' : 'their'} way` : ''}` : page.apart ? `${formatAmount(page.apart)} apart` : ''}</span>
                </div>
                <div className="bk-total"><div>{page.ledger_balance ? formatAmount(page.ledger_balance) : ''}</div><div>{`Your books, account ${page.account_no ?? ''}`}</div></div>
              </div>
            </section>
            <Waterfall steps={page.steps} even={page.even} falling={folding?.key ?? null} just={just} />
          </>
        )}
      </div>
    </>
  );
}
