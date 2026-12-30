import { Link } from 'react-router';
import type { Said } from '../../core/api/action';
import { useRpc } from '../../core/api/useRpc';
import { centsForDrawing, formatAmount, formatDate, type Amount, type IsoDate } from '../../core/format';
import { Refusal } from '../../core/Pages';
import { vars } from '../../core/page/stage';
import { blockName } from './names';
import { tr } from '../../core/lang';

/** F8.31: the opening entries the annual close made, as they stand; none when every balance is zero (F8.23). */
export type Opened = { year: string; draft_id: string | null; entry_id: number | string | null; status: string | null; date: IsoDate | null; reason: string | null };
type Block = { code: string; label: string; amount: Amount };
type Side = { have: Block[]; owe: Block[]; total: Amount };
/** F8.34: close.opening(). */
export type Blocks = { closed: Side | null; opens: Side | null; starts_on: IsoDate; version: number | null };

export const openingLine = (o: Opened, stamps: boolean) => (o.status === 'posted' ? (year: string) => tr`${o.year} starts where ${year} ended` : o.status === 'rejected' ? () => tr('The opening entries were sent back')
  : o.draft_id === null ? () => tr`${o.year} starts from nothing` : () => (stamps ? tr`${o.year} waits for your stamp` : tr`${o.year} waits for its stamp`));

/** The tones of a side, from its first block down. */
const TONES = ['t1', 't2', 't3', 't4', 't5', 't2', 't6'];
/** How much of its side a block takes, for drawing only (P8.3). */
const weight = (a: Amount) => String(Math.max(1, Number(centsForDrawing(a)) / 100));

function Stack({ list, year, debit, wet }: { list: Block[]; year: string; debit: boolean; wet: number | null }) {
  return (
    <div className="cl-stack">{list.map((b, i) => {
      const name = blockName(b.code, b.label, year, debit);
      return <div key={b.code} className={`cl-ob ${b.code === 'result' ? 'res' : TONES[i % TONES.length] ?? ''}`} ref={vars({ '--f': weight(b.amount), '--late': `${wet === null ? 0 : (i * 2 + wet) * 60}ms` })}><span title={b.label}>{name}</span><b>{formatAmount(b.amount)}</b></div>;
    })}</div>
  );
}

/** F8.31, F8.34: what the closed year ends on, and the same on the other side of the seam, dashed until it is stamped. */
export function Opening({ o, blocks, year, just, busy, refused, onStamp, onRebuild }: {
  o: Opened; blocks: Blocks; year: { label: string; ends_on: IsoDate }; just: boolean; busy: boolean; refused: Said | null; onStamp: ((id: string, version: number) => void) | null; onRebuild: (() => void) | null;
}) {
  const posted = o.status === 'posted';
  const back = o.status === 'rejected';
  const { closed, opens, version } = blocks;
  const head = (name: string, total: Amount | undefined, said: string) => <><b>{name}</b><span><strong>{total === undefined ? '0,00' : formatAmount(total)}</strong>{said}</span></>;
  return (
    <>
      {refused ? <div className="st-why"><Refusal sentence={refused.sentence} code={refused.code} /></div> : null}
      <section className="st-card cl-opening" aria-label={tr`Opening entries of ${o.year}`}>
        <i aria-hidden="true"></i>
        <div className="cl-half">
          <div className="cl-half-head">{head(year.label, closed?.total, tr`Closed ${formatDate(year.ends_on)}`)}</div>
          <div className="cl-stacks"><Stack list={closed?.have ?? []} year={year.label} debit wet={null} /><Stack list={closed?.owe ?? []} year={year.label} debit={false} wet={null} /></div>
        </div>
        <div className="cl-between">
          <span className={posted ? 'cl-knot' : back ? 'cl-knot ne' : 'cl-knot asks'} role="img" aria-label={posted ? tr('Both sides equal') : back ? tr('Sent back') : tr('Not stamped yet')}>{posted ? '=' : back ? '≠' : '?'}</span>
          {posted ? <span className="cl-done">{tr('Stamped')}</span> : null}
          {onStamp && o.status === 'submitted' && o.draft_id !== null && version !== null ? <button type="button" className="st-v" disabled={busy} onClick={() => { onStamp(o.draft_id ?? '', version); }}>{tr('Stamp them')}</button> : null}
          {back && o.reason ? <span className="cl-reason">{o.reason}</span> : null}
          {back && onRebuild ? <button type="button" className="st-v" disabled={busy} onClick={onRebuild}>{tr('Build again')}</button> : null}
        </div>
        <div className={posted ? just ? 'cl-half next in' : 'cl-half' : 'cl-half next'}>
          <div className="cl-half-head">{head(o.year, opens?.total, tr`Opens ${formatDate(blocks.starts_on)}`)}</div>
          <div className="cl-stacks"><Stack list={opens?.have ?? []} year={year.label} debit wet={just ? 0 : null} /><Stack list={opens?.owe ?? []} year={year.label} debit={false} wet={just ? 1 : null} /></div>
        </div>
      </section>
    </>
  );
}

/** The blocks of a year's opening entries, once it is the one in view. */
export const useBlocks = (year_id: number | null) => useRpc<Blocks | null>('close', 'opening', year_id === null ? null : { year_id });

export function SeeThem({ o }: { o: Opened }) {
  return o.draft_id !== null && o.date !== null ? <Link className="st-o cl-see" to="/journal" state={{ row: o.entry_id === null ? `d${o.draft_id}` : `e${o.entry_id}`, date: o.date }}>{tr('See them in the Journal')}</Link> : null;
}
