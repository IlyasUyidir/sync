import type { ReactNode } from 'react';
import { Link } from 'react-router';
import { formatAmount, formatDate, monthName, plural, type Amount, type IsoDate } from '../../core/format';
import { SmallEquals, SmallUnequal } from '../../core/icons';
import { firstName } from '../../core/session/session';

/** F8.29: one check, with the two figures it compares, or an item someone ticks (F8.4). */
export type Checked = {
  kind: 'core' | 'check' | 'item' | 'reminder'; code: string; label: string; ok: boolean; messages: string[]; a: Amount | null; b: Amount | null; note: string | null; due: IsoDate | null; days: number | null;
  tick: { state: boolean; by: string; at: string; note: string | null } | null;
};
type Words = { title: string; flow: string; done: string; to?: string; act?: string };
const RETURN: Record<string, string> = { preparing: 'Prepared, not submitted', submitted: 'Waits for a stamp', validated: 'Validated', filed: 'Filed', paid: 'Filed and paid' };

export const words = (c: Checked, year: boolean): Words => ({
  drafts: { title: 'Validate the drafts', flow: 'written → stamped', done: 'All stamped', to: '/journal', act: 'See the drafts' },
  bank_matched: { title: 'Reconcile the bank', flow: 'statement → books', done: 'Reconciled', to: '/bank', act: 'Open Bank' },
  tva_filed: { title: 'Validate the TVA return', flow: 'due → declared', done: year ? 'All validated' : RETURN[c.note ?? ''] ?? 'Nothing to declare', to: '/tva', act: 'Open TVA' },
  an_posted: { title: 'Stamp the opening entries', flow: '', done: 'Posted' },
  bilan: { title: 'Balance the bilan', flow: '', done: 'It balances', to: '/reports', act: 'Open Reports' },
  months_closed: { title: 'Close every month', flow: '', done: 'All closed' },
  month_ended: { title: 'Wait for the end of the month', flow: '', done: 'Ended' },
  earlier_months: { title: 'Close the earlier months first', flow: '', done: 'All closed' },
}[c.code] ?? { title: c.label, flow: '', done: 'Done' });

const SHOWN = 2;

export function Check({ c, n, month, open, primary, just, busy, onTick, onEarlier, onOpening }: {
  c: Checked; n: number; month: IsoDate | null; open: boolean; primary: boolean; just: boolean; busy: boolean; onTick: ((state: boolean) => void) | null; onEarlier: { name: string; go: () => void } | null; onOpening: (() => void) | null;
}) {
  const w = words(c, month === null);
  const item = c.kind === 'item';
  const mark = c.ok ? <span className="cl-eq snap" role="img" aria-label="In sync"><SmallEquals /></span> : <span className="cl-eq ne" role="img" aria-label="Out of sync"><SmallUnequal /></span>;
  let said: ReactNode;
  if (c.a !== null && c.b !== null) said = <>{formatAmount(c.a)}{mark}{formatAmount(c.b)}</>;
  else if (item) said = <>{c.ok && c.tick ? `Ticked by ${firstName(c.tick.by)}` : 'Not ticked yet'}{mark}</>;
  else if (c.code === 'tva_filed' && !c.ok) said = <>{c.due === null ? c.messages[0] ?? '' : 'Not prepared yet'}{mark}</>;
  else said = <>{c.ok ? w.done : c.messages[0] ?? c.label}{mark}</>;
  // F8.20: what the database says of it, the first ones; a figure alone says the rest
  const more = c.a !== null && c.b !== null || c.kind === 'reminder' ? c.messages : c.messages.slice(1);
  const cls = primary ? 'cl-act main' : 'cl-act';
  let act: ReactNode = null;
  if (c.ok && item && onTick) act = <button type="button" className="cl-undo" disabled={busy} aria-label={`Untick ${c.label}`} onClick={() => { onTick(false); }}>Untick</button>;
  else if (c.ok || !open) act = null;
  else if (item) act = onTick ? <button type="button" className={cls} disabled={busy} aria-label={`Mark ${c.label} as done`} onClick={() => { onTick(true); }}>Mark as done</button> : null;
  else if (c.code === 'earlier_months' && onEarlier) act = <button type="button" className={cls} onClick={onEarlier.go}>{`Go to ${onEarlier.name}`}</button>;
  else if (c.code === 'an_posted' && onOpening) act = <button type="button" className={cls} onClick={onOpening}>See them</button>;
  else if (w.to) act = <Link className={cls} to={w.to}>{w.act}</Link>;
  return (
    <div className="cl-chk">
      <span className={`cl-num${c.ok ? ' ok' : ''}${just ? ' ink' : ''}`} aria-hidden="true">{n}</span>
      <div className="cl-what">
        <div>{c.code === 'month_ended' && month ? `Wait for the end of ${monthName(month)}` : w.title}</div>
        <div className="mono"><span>{said}</span>
          {w.flow ? <span>{w.flow}</span> : null}
          {c.due && !c.ok ? <><span>{`due ${formatDate(c.due)}`}</span><span className={c.days !== null && c.days <= 7 ? 'cl-late' : 'cl-days'}>{c.days === null ? '' : c.days < 0 ? `${plural(-c.days, 'day', 'days')} late` : `${plural(c.days, 'day', 'days')} left`}</span></> : null}
          {c.a !== null && c.note && !c.ok ? <span>{RETURN[c.note] ?? c.note}</span> : null}
          {more.slice(0, SHOWN).map((m) => <span key={m}>{m}</span>)}
          {more.length > SHOWN ? <span>{`and ${more.length - SHOWN} more`}</span> : null}
        </div>
      </div>
      <div className="cl-do">{act}{c.ok && !(item && onTick) ? <span className="mono">{w.done}</span> : null}</div>
    </div>
  );
}
