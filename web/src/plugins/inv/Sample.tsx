import { useRpc } from '../../core/api/useRpc';
import { formatAmount } from '../../core/format';
import type { Opened } from './desk';
import { sayDb, tr } from '../../core/lang';

type Page = { parties: { name: string; invoices: { id: string; number: string | null }[] }[] };

/** The last invoice sent, faint, under the head of the company that its customers read. */
export function Sample() {
  const page = useRpc<Page>('inv', 'screen');
  const last = page?.parties.flatMap((p) => p.invoices).reduce<{ id: string; number: string | null } | null>((a, b) => ((b.number ?? '') > (a?.number ?? '') ? b : a), null);
  const o = useRpc<Opened>('inv', 'invoice_open', last ? { id: last.id } : null);
  return (
    <div className="st-sample" aria-hidden="true">
      <div className="st-sum"><b>{o?.number ? tr`Invoice ${o.number}` : tr('Your next invoice')}</b><span>{o ? [o.party.name, o.party.city].filter(Boolean).join(', ') : null}</span></div>
      <span className="st-words"><i></i><i></i><i></i></span>
      {o ? (
        <div className="st-sums">
          <div className="st-sum"><span>{tr('Before TVA')}</span><span>{formatAmount(o.ht)}</span></div>
          {o.taxes.slice(0, 2).map((x) => <div key={x.code} className="st-sum"><span>{sayDb(x.label)}</span><span>{formatAmount(x.amount)}</span></div>)}
          <div className="st-sum"><b>{tr('To pay')}</b><b>{formatAmount(o.ttc)}</b></div>
        </div>
      ) : null}
    </div>
  );
}
