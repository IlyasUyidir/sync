import { Link } from 'react-router';
import { words } from '../admin/words';
import { useRpc } from '../api/useRpc';
import { formatDate, formatStamp } from '../format';
import { BackIcon } from '../icons';
import { firstName, type Session } from '../session/session';
import { Paper } from '../viewer/Paper';
import { piece, type Row, type ToInvoice } from './rows';
import { tr } from '../lang';

// F3.28: core.entry_story() and core.entry_audit(), as the caller reads them
type Story = {
  maker: string | null; made_at: string | null; checker: string | null; validated_at: string; seal: { id: number | string; hash: string } | null; invoice_id: string | null;
};
type Step = { id: number | string; at: string; action: string; user: string | null; reason: string | null };

// the room a whole page has in the panel
const ROOM = { width: 290, height: 480 };

const Back = ({ r, onBack }: { r: Row; onBack: () => void }) => (
  <button type="button" className="t-link t-back" aria-label={tr`Back to ${piece(r) || r.label}`} autoFocus onClick={onBack}><BackIcon />{piece(r) || r.label}</button>
);

/** F3.28: who wrote and who stamped an entry, the seal that closes it, and for the auditor each thing done to it. */
export function StoryCard({ r, session, onBack }: { r: Row; session: Session; onBack: () => void }) {
  const s = useRpc<Story>('core', 'entry_story', { entry_id: r.entry_id });
  const steps = useRpc<Step[]>('core', 'entry_audit', session.role === 'auditor' ? { entry_id: r.entry_id } : null);
  const line = (what: string, who: string | null, at: string | null) => (
    <li><b>{what}</b><span>{who ? firstName(who) : ''}</span>{at ? <span className="mono" data-mask>{formatStamp(at)}</span> : null}</li>
  );
  return (
    <article className="sel-card" aria-label={tr`Seal and history of ${piece(r)}`}>
      <Back r={r} onBack={onBack} />
      <div className="sel-head"><h2 className="sel-party">{r.party ?? r.label}</h2></div>
      {s ? (
        <>
          <ul className="story">
            {line(tr('Written'), s.maker, s.made_at)}
            {line(tr('Stamped'), s.checker, s.validated_at)}
            {s.seal ? <li><b>{tr('Sealed')}</b><span>{tr`No. ${s.seal.id}`}</span><span className="mono" title={s.seal.hash}>{`${s.seal.hash.slice(0, 8)}…${s.seal.hash.slice(-8)}`}</span></li> : <li><b className="no-receipt">{tr('No seal')}</b></li>}
          </ul>
          {s.invoice_id ? <Link className="t-link" to="/invoices" state={{ invoice: s.invoice_id } satisfies ToInvoice}>{tr('Open its invoice')}</Link> : null}
        </>
      ) : null}
      {steps ? (
        <>
          <h3 className="story-title">{tr('History')}</h3>
          <ol className="story">
            {steps.map((x) => <li key={x.id}><b>{words(x.action)}</b><span>{x.user ? firstName(x.user) : tr('The system')}</span><span className="mono" data-mask>{formatStamp(x.at)}</span>{x.reason ? <em>{x.reason}</em> : null}</li>)}
          </ol>
        </>
      ) : null}
    </article>
  );
}

/** F3.28: the document of an entry or a draft, in place of its lines. */
export function PaperCard({ r, onBack }: { r: Row; onBack: () => void }) {
  return (
    <article className="sel-card" aria-label={tr`Document of ${piece(r) || r.label}`}>
      <Back r={r} onBack={onBack} />
      {r.document_id ? <Paper key={r.document_id} id={r.document_id} name={r.document ?? ''} foot={formatDate(r.date)} room={ROOM} /> : null}
    </article>
  );
}
