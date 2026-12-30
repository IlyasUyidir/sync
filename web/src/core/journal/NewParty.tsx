import type { Said } from '../api/action';
import { Refusal } from '../Pages';
import { Cell } from './DraftEditor';
import './newparty.css';
import { tr } from '../lang';

/** F2.8: a party the books do not have yet, as it is typed; `address`: asked of a customer, whose invoice prints it. */
export type NewParty = { name: string; ice: string; days: string; city: string; address?: string };

const digits = (s: string) => s.replace(/\s/g, '');

/** F2.8, C4.11: a party the books do not have yet, made while its paper or its invoice waits (F4.77). `what`: supplier, customer or party. */
export function NewPartyCard({ typed, what, busy, refused, onTyped, onCancel, onAdd }: {
  typed: NewParty; what: string; busy: boolean; refused: Said | null; onTyped: (more: Partial<NewParty>) => void; onCancel: () => void;
  onAdd: (party: Record<string, unknown>, name: string) => void;
}) {
  const set = onTyped;
  const ice = digits(typed.ice);
  const count = ice.length;
  const short = count > 0 && !/^\d{15}$/.test(ice);
  return (
    <article className="ib-card" aria-label={tr(`New ${what}`)}>
      <form onSubmit={(e) => {
        e.preventDefault();
        onAdd({ kind: what === 'customer' ? 'customer' : 'supplier', name: typed.name.trim(), ice: count ? ice : null, payment_terms_days: typed.days.trim() || null, city: typed.city.trim() || null, ...(what === 'customer' ? { address: typed.address?.trim() || null } : {}) }, typed.name.trim());
      }}>
        <h2 className="ib-h">{tr(`New ${what}`)}</h2>
        <div className="ib-row"><Cell label={tr('Name')} size="ed-w">{(id) => <input id={id} value={typed.name} autoFocus onChange={(e) => { set({ name: e.target.value }); }} />}</Cell></div>
        <div className="ib-row">
          <Cell label="ICE" size="ed-w">{(id) => <input id={id} value={typed.ice} inputMode="numeric" aria-invalid={short} aria-describedby="ice-hint" onChange={(e) => { set({ ice: e.target.value }); }} />}</Cell>
          <Cell label={tr('Pays after (days)')} size="ib-p">{(id) => <input id={id} value={typed.days} inputMode="numeric" onChange={(e) => { set({ days: e.target.value }); }} />}</Cell>
        </div>
        {/* C4.6, F4.14 */}
        <p id="ice-hint" className={short ? 'ib-hint wrong' : 'ib-hint'}>
          {count === 0 ? (what === 'customer' ? tr('Without an ICE, it is a person, not a company') : tr('Without its ICE, the TVA is not deducted')) : /^\d+$/.test(ice) ? tr`${count} of 15 digits` : tr('Digits only')}
        </p>
        {what === 'customer' ? <div className="ib-row"><Cell label={tr('Address')} size="ed-w">{(id) => <input id={id} value={typed.address ?? ''} onChange={(e) => { set({ address: e.target.value }); }} />}</Cell></div> : null}
        <div className="ib-row"><Cell label={tr('City')} size="ed-w">{(id) => <input id={id} value={typed.city} onChange={(e) => { set({ city: e.target.value }); }} />}</Cell></div>
        {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
        <div className="sel-actions">
          <button type="button" className="j-out" onClick={onCancel}>{tr('Cancel')}</button>
          <button type="submit" className="j-outv" disabled={busy || short || typed.name.trim() === ''}>{tr(`Add ${what}`)}</button>
        </div>
      </form>
    </article>
  );
}
