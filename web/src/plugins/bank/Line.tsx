import { Link } from 'react-router';
import type { Said } from '../../core/api/action';
import { formatAmount, formatDate, plural } from '../../core/format';
import { EqualsIcon, HourglassIcon, MeetIcon, NotEqualsIcon } from '../../core/icons';
import type { At } from '../../core/journal/JournalScreen';
import { firstName } from '../../core/session/session';
import { EntryForm } from './EntryForm';
import type { Likely, Row, StatementRow } from './types';

type Draft = Extract<Likely, { kind: 'draft' }>;
type Invoice = Extract<Likely, { kind: 'invoice' }>;
export type Acts = {
  onMatch: (r: StatementRow, entry_line_id: number) => void; onTie: (r: StatementRow, d: Draft) => void; onPay: (r: StatementRow, i: Invoice) => void;
  onAdd: (r: StatementRow) => void; onEntry: (r: StatementRow, draft: unknown) => void;
};

/** F5.47: what is picked by hand, on each side. */
export type Pick = { has: (side: Row['side'], id: number) => boolean; flip: (side: Row['side'], id: number) => void };

const WAITS: Record<string, string> = { draft: 'Not submitted', submitted: 'Waits for a stamp', rejected: 'Sent back' };

function Side({ date, name, amount, left = false }: { date: string; name: string; amount: string; left?: boolean }) {
  return <div className={left ? 'bk-said left' : 'bk-said'}><div>{date}</div><div>{name}</div><div>{amount}</div></div>;
}
const Empty = ({ children }: { children: string }) => <div className="bk-empty">{children}</div>;
const Ne = () => <span role="img" aria-label="Out of sync" className="bk-node ne"><NotEqualsIcon size={22} /></span>;
const Asks = () => <span role="img" aria-label="Likely match" className="bk-node asks">?</span>;
const Waits = ({ label }: { label: string }) => <span role="img" aria-label={label} className="bk-node waits"><HourglassIcon /></span>;

/** What two sides have in common: the amount, and the day or how far from it. */
function Chips({ days, folding }: { days: number; folding: boolean }) {
  const chips = [{ l: 'amount', tip: 'Same amount' }, days === 0 ? { l: 'date', tip: 'Same day' } : { l: `${plural(days, 'day', 'days')} apart`, tip: 'Booked on another day' }];
  return <span className="bk-chips">{chips.map((c, n) => <span key={c.l} className={folding ? `bk-chip tick n${n}` : 'bk-chip'} title={c.tip}><span><EqualsIcon size={10} stroke="3.4" /></span>{c.l}</span>)}</span>;
}

/** F5.43: one line without its match: what the bank says on the left, the books on the right, and what brings them together between the two. */
export function Line({ r, folding, busy, acts, adding, refused, pick, onLeave }: {
  r: Row; folding: boolean; busy: boolean; acts: Acts | null; adding: boolean; refused: Said | null; pick: Pick | null; onLeave: () => void;
}) {
  const amount = formatAmount(r.amount, true);
  // the entry a statement line seems to match is picked on its own side too
  const other = r.side === 'statement' && r.match?.kind === 'entry' ? { id: r.match.entry_line_id, name: r.match.ref } : null;
  const box = (side: Row['side']) => {
    const x = side === r.side ? { id: r.id, name: r.side === 'books' ? r.ref : r.label } : other;
    return pick && x ? <input type="checkbox" className="bk-pick" checked={pick.has(side, x.id)} aria-label={`Pick ${x.name}, ${amount}`} onChange={() => { pick.flip(side, x.id); }} /> : null;
  };
  const act = (text: string, go: () => void) => (acts ? <button type="button" className="bk-act" disabled={busy} onClick={go}><MeetIcon />{text}</button> : null);
  const own = <Side left={r.side === 'statement'} date={formatDate(r.date)} name={r.side === 'books' ? `${r.ref}, ${r.label}` : r.label} amount={amount} />;
  let left = own;
  let right = <Empty>Nothing in your books</Empty>;
  let middle = <><Ne /><span className="bk-sub ne">Not booked yet</span></>;
  if (r.side === 'books') {
    left = <Empty>Not on the statement yet</Empty>;
    right = own;
    middle = <><Waits label="Waiting for the bank" /><span className="bk-sub">{r.days <= 0 ? 'Booked today' : `On its way for ${plural(r.days, 'day', 'days')}`}</span></>;
  } else if (r.match?.kind === 'entry') {
    const m = r.match;
    right = <Side date={formatDate(m.date)} name={`${m.ref}, ${m.label}`} amount={amount} />;
    middle = <><Asks /><Chips days={m.days} folding={folding} />{act('Match', () => { acts?.onMatch(r, m.entry_line_id); })}</>;
  } else if (r.match?.kind === 'draft') {
    const m = r.match;
    const state = WAITS[m.status] ?? '';
    right = <Side date={formatDate(m.date)} name={`${m.ref ?? m.label}, draft`} amount={amount} />;
    const see = <Link className="bk-see" to="/journal" state={{ row: `d${m.draft_id}`, date: m.date } satisfies At}>Open in Journal</Link>;
    middle = m.tied ? <><Waits label={state} /><span className={m.status === 'rejected' ? 'bk-sub ne' : 'bk-sub'}>{state}</span>{see}</>
      : <><Asks /><Chips days={m.days ?? 0} folding={false} />{m.mine ? act('Match', () => { acts?.onTie(r, m); }) : <span className="bk-sub">{`Draft of ${firstName(m.maker)}`}</span>}</>;
  } else if (r.match?.kind === 'invoice') {
    const m = r.match;
    right = <Empty>{`${r.amount as unknown as string}`.startsWith('-') ? `Pays ${m.ref} of ${m.party}` : m.named ? `Pays invoice ${m.ref}` : `Pays invoice ${m.ref} of ${m.party}`}</Empty>;
    middle = <>{middle}{act('Match to invoice', () => { acts?.onPay(r, m); })}</>;
  } else {
    middle = <>{middle}{adding ? null : act('Add entry', () => { acts?.onAdd(r); })}</>;
  }
  return (
    <>
      <div className={folding ? 'bk-3 bk-row fold' : 'bk-3 bk-row'}>
        <div className="bk-side left">{left}{box('statement')}</div>
        <div className="bk-mid">{middle}</div>
        <div className="bk-side">{box('books')}{right}</div>
      </div>
      {adding && r.side === 'statement' && acts ? <EntryForm key={r.id} r={r} busy={busy} refused={refused} onSend={(draft) => { acts.onEntry(r, draft); }} onLeave={onLeave} /> : null}
    </>
  );
}
