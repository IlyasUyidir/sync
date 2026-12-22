import { useState } from 'react';
import type { Said } from '../../core/api/action';
import { Cell } from '../../core/journal/DraftEditor';
import { Refusal } from '../../core/Pages';

const digits = (s: string) => s.replace(/\s/g, '');

/** F2.8, C4.11: a party the books do not have yet, made while its paper waits. `what`: supplier, customer or party. */
export function NewSupplier({ name, what, busy, refused, onCancel, onAdd }: {
  name: string; what: string; busy: boolean; refused: Said | null; onCancel: () => void; onAdd: (party: Record<string, unknown>, name: string) => void;
}) {
  const [typed, setTyped] = useState({ name, ice: '', days: '60', city: '' });
  const set = (more: Partial<typeof typed>) => { setTyped({ ...typed, ...more }); };
  const ice = digits(typed.ice);
  const count = ice.length;
  const short = count > 0 && !/^\d{15}$/.test(ice);
  return (
    <article className="ib-card" aria-label={`New ${what}`}>
      <form onSubmit={(e) => {
        e.preventDefault();
        onAdd({ kind: what === 'customer' ? 'customer' : 'supplier', name: typed.name.trim(), ice: count ? ice : null, payment_terms_days: typed.days.trim() || null, city: typed.city.trim() || null }, typed.name.trim());
      }}>
        <h2 className="ib-h">{`New ${what}`}</h2>
        <div className="ib-row"><Cell label="Name" size="ed-w">{(id) => <input id={id} value={typed.name} autoFocus onChange={(e) => { set({ name: e.target.value }); }} />}</Cell></div>
        <div className="ib-row">
          <Cell label="ICE" size="ed-w">{(id) => <input id={id} value={typed.ice} inputMode="numeric" aria-invalid={short} aria-describedby="ice-hint" onChange={(e) => { set({ ice: e.target.value }); }} />}</Cell>
          <Cell label="Pays after (days)" size="ib-p">{(id) => <input id={id} value={typed.days} inputMode="numeric" onChange={(e) => { set({ days: e.target.value }); }} />}</Cell>
        </div>
        {/* C4.6, F4.14 */}
        <p id="ice-hint" className={short ? 'ib-hint wrong' : 'ib-hint'}>
          {count === 0 ? 'Without its ICE, the TVA is not deducted' : /^\d+$/.test(ice) ? `${count} of 15 digits` : 'Digits only'}
        </p>
        <div className="ib-row"><Cell label="City" size="ed-w">{(id) => <input id={id} value={typed.city} onChange={(e) => { set({ city: e.target.value }); }} />}</Cell></div>
        {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
        <div className="sel-actions">
          <button type="button" className="j-out" onClick={onCancel}>Cancel</button>
          <button type="submit" className="j-outv" disabled={busy || short || typed.name.trim() === ''}>{`Add ${what}`}</button>
        </div>
      </form>
    </article>
  );
}
