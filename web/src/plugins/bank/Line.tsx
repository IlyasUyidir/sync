import { Link } from 'react-router';
import { formatAmount, formatDate, plural } from '../../core/format';
import { EqualsIcon, HourglassIcon, MeetIcon, NotEqualsIcon } from '../../core/icons';
import type { At } from '../../core/journal/JournalScreen';
import { firstName } from '../../core/session/session';
import type { Likely, Row, StatementRow } from './types';
import { msg, tr } from '../../core/lang';

type Draft = Extract<Likely, { kind: 'draft' }>;
type Invoice = Extract<Likely, { kind: 'invoice' }>;
export type Acts = {
  onMatch: (r: StatementRow, entry_line_id: number) => void; onTie: (r: StatementRow, d: Draft) => void; onPay: (r: StatementRow, i: Invoice) => void;
  onAdd: (r: StatementRow) => void; onEntry: (r: StatementRow, draft: unknown) => void;
};

const WAITS: Record<string, string> = { draft: msg('Not submitted'), submitted: msg('Waits for a stamp'), rejected: msg('Sent back') };

function Side({ date, name, amount, left = false }: { date: string; name: string; amount: string; left?: boolean }) {
  return <div className={left ? 'bk-said left' : 'bk-said'}><div>{date}</div><div>{name}</div><div>{amount}</div></div>;
}
const Empty = ({ children }: { children: string }) => <div className="bk-empty">{children}</div>;
const Ne = () => <span role="img" aria-label={tr('Out of sync')} className="bk-node ne"><NotEqualsIcon size={22} /></span>;
const Asks = () => <span role="img" aria-label={tr('Likely match')} className="bk-node asks">?</span>;
const Waits = ({ label }: { label: string }) => <span role="img" aria-label={label} className="bk-node waits"><HourglassIcon /></span>;

/** What two sides have in common: the amount, and the day or how far from it. */
function Chips({ days, folding }: { days: number; folding: boolean }) {
  const chips = [{ l: tr('amount'), tip: tr('Same amount') }, days === 0 ? { l: tr('date'), tip: tr('Same day') } : { l: tr`${plural(days, 'day', 'days')} apart`, tip: tr('Booked on another day') }];
  return <span className="bk-chips">{chips.map((c, n) => <span key={c.l} className={folding ? `bk-chip tick n${n}` : 'bk-chip'} title={c.tip}><span><EqualsIcon size={10} stroke="3.4" /></span>{c.l}</span>)}</span>;
}

/** F5.43: one line without its match: what the bank says on the left, the books on the right, and what brings them together between the two. */
export function Line({ r, folding, busy, acts }: { r: Row; folding: boolean; busy: boolean; acts: Acts | null }) {
  const amount = formatAmount(r.amount, true);
  const act = (text: string, go: () => void) => (acts ? <button type="button" className="bk-act" disabled={busy} onClick={go}><MeetIcon />{text}</button> : null);
  const own = <Side left={r.side === 'statement'} date={formatDate(r.date)} name={r.side === 'books' ? `${r.ref}, ${r.label}` : r.label} amount={amount} />;
  let left = own;
  let right = <Empty>{tr('Nothing in your books')}</Empty>;
  let middle = <><Ne /><span className="bk-sub ne">{tr('Not booked yet')}</span></>;
  if (r.side === 'books') {
    left = <Empty>{tr('Not on the statement yet')}</Empty>;
    right = own;
    middle = <><Waits label={tr('Waiting for the bank')} /><span className="bk-sub">{r.days <= 0 ? tr('Booked today') : tr`On its way for ${plural(r.days, 'day', 'days')}`}</span></>;
  } else if (r.match?.kind === 'entry') {
    const m = r.match;
    right = <Side date={formatDate(m.date)} name={`${m.ref}, ${m.label}`} amount={amount} />;
    middle = <><Asks /><Chips days={m.days} folding={folding} />{act(tr('Match'), () => { acts?.onMatch(r, m.entry_line_id); })}</>;
  } else if (r.match?.kind === 'draft') {
    const m = r.match;
    const state = tr(WAITS[m.status] ?? '');
    right = <Side date={formatDate(m.date)} name={tr`${m.ref ?? m.label}, draft`} amount={amount} />;
    const see = <Link className="bk-see" to="/journal" state={{ row: `d${m.draft_id}`, date: m.date } satisfies At}>{tr('Open in Journal')}</Link>;
    middle = m.tied ? <><Waits label={state} /><span className={m.status === 'rejected' ? 'bk-sub ne' : 'bk-sub'}>{state}</span>{see}</>
      : <><Asks /><Chips days={m.days ?? 0} folding={false} />{m.mine ? act(tr('Match'), () => { acts?.onTie(r, m); }) : <span className="bk-sub">{tr`Draft of ${firstName(m.maker)}`}</span>}</>;
  } else if (r.match?.kind === 'invoice') {
    const m = r.match;
    right = <Empty>{`${r.amount as unknown as string}`.startsWith('-') ? tr`Pays ${m.ref} of ${m.party}` : m.named ? tr`Pays invoice ${m.ref}` : tr`Pays invoice ${m.ref} of ${m.party}`}</Empty>;
    middle = <>{middle}{act(tr('Match to invoice'), () => { acts?.onPay(r, m); })}</>;
  } else {
    middle = <>{middle}{act(tr('Add entry'), () => { acts?.onAdd(r); })}</>;
  }
  return (
    <div className={folding ? 'bk-3 bk-row fold' : 'bk-3 bk-row'}>
      <div className="bk-side left">{left}</div>
      <div className="bk-mid">{middle}</div>
      <div className="bk-side">{right}</div>
    </div>
  );
}
