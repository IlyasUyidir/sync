import { Link } from 'react-router';
import { formatDate, type IsoDate } from '../../core/format';

/** F8.31: the opening entries the annual close made, as they stand; none when every balance is zero (F8.23). */
export type Opened = { year: string; draft_id: string | null; entry_id: number | string | null; status: string | null; date: IsoDate | null; reason: string | null };
const SAYS: Record<string, string> = { submitted: 'They wait for the finance manager\'s stamp.', posted: 'They are in the books.' };

export function Opening({ o, onRebuild, busy }: { o: Opened; onRebuild: (() => void) | null; busy: boolean }) {
  return (
    <section className="cl-ask" aria-label={`Opening entries of ${o.year}`}>
      <div className="cl-open"><b>{`Opening entries of ${o.year}`}</b>
        <span>{o.draft_id === null ? 'Every balance was zero: there are none.' : o.status === 'rejected' ? `Sent back: ${o.reason ?? ''}` : SAYS[o.status ?? ''] ?? ''}</span></div>
      {o.draft_id !== null && o.date !== null ? <Link to="/journal" state={{ row: o.entry_id === null ? `d${o.draft_id}` : `e${o.entry_id}`, date: o.date }}>{`See them, ${formatDate(o.date)}`}</Link> : null}
      {onRebuild ? <button type="button" className="main" disabled={busy} onClick={onRebuild}>Build them again</button> : null}
    </section>
  );
}
