import type { ReactNode } from 'react';
import { Link } from 'react-router';
import { formatAmount, formatDate, monthName, plural, type Amount, type IsoDate } from '../../core/format';
import { SmallEquals, SmallUnequal } from '../../core/icons';
import { firstName } from '../../core/session/session';
import { msg, sayDb, tr } from '../../core/lang';

/** F8.29: one check, with the two figures it compares, or an item someone ticks (F8.4). */
export type Checked = {
  kind: 'core' | 'check' | 'item' | 'reminder'; code: string; label: string; ok: boolean; messages: string[]; a: Amount | null; b: Amount | null; note: string | null; due: IsoDate | null; days: number | null;
  tick: { state: boolean; by: string; at: string; note: string | null } | null;
};
type Words = { title: string; flow: string; done: string; to?: string; act?: string };
const RETURN: Record<string, string> = { preparing: msg('Prepared, not submitted'), submitted: msg('Waits for a stamp'), validated: msg('Validated'), filed: msg('Filed'), paid: msg('Filed and paid') };

export const words = (c: Checked, year: boolean): Words => ({
  drafts: { title: tr('Validate the drafts'), flow: tr('written → stamped'), done: tr('All stamped'), to: '/journal', act: tr('See the drafts') },
  bank_matched: { title: tr('Reconcile the bank'), flow: tr('statement → books'), done: tr('Reconciled'), to: '/bank', act: tr('Open Bank') },
  tva_filed: { title: tr('Validate the TVA return'), flow: tr('due → declared'), done: year ? tr('All validated') : tr(RETURN[c.note ?? ''] ?? msg('Nothing to declare')), to: '/tva', act: tr('Open TVA') },
  an_posted: { title: tr('Stamp the opening entries'), flow: '', done: tr('Posted') },
  bilan: { title: tr('Balance the bilan'), flow: '', done: tr('It balances'), to: '/reports', act: tr('Open Reports') },
  months_closed: { title: tr('Close every month'), flow: '', done: tr('All closed') },
  month_ended: { title: tr('Wait for the end of the month'), flow: '', done: tr('Ended') },
  earlier_months: { title: tr('Close the earlier months first'), flow: '', done: tr('All closed') },
}[c.code] ?? { title: sayDb(c.label), flow: '', done: tr('Done') });

const SHOWN = 2;

export function Check({ c, n, month, open, primary, just, busy, onTick, onEarlier, onOpening }: {
  c: Checked; n: number; month: IsoDate | null; open: boolean; primary: boolean; just: boolean; busy: boolean; onTick: ((state: boolean) => void) | null; onEarlier: { name: string; go: () => void } | null; onOpening: (() => void) | null;
}) {
  const w = words(c, month === null);
  const item = c.kind === 'item';
  const mark = c.ok ? <span className="cl-eq snap" role="img" aria-label={tr('In sync')}><SmallEquals /></span> : <span className="cl-eq ne" role="img" aria-label={tr('Out of sync')}><SmallUnequal /></span>;
  let said: ReactNode;
  if (c.a !== null && c.b !== null) said = <>{formatAmount(c.a)}{mark}{formatAmount(c.b)}</>;
  else if (item) said = <>{c.ok && c.tick ? tr`Ticked by ${firstName(c.tick.by)}` : tr('Not ticked yet')}{mark}</>;
  else if (c.code === 'tva_filed' && !c.ok) said = <>{c.due === null ? sayDb(c.messages[0] ?? '') : tr('Not prepared yet')}{mark}</>;
  else said = <>{c.ok ? w.done : sayDb(c.messages[0] ?? c.label)}{mark}</>;
  // F8.20: what the database says of it, the first ones; a figure alone says the rest
  const more = c.a !== null && c.b !== null || c.kind === 'reminder' ? c.messages : c.messages.slice(1);
  const cls = primary ? 'cl-act main' : 'cl-act';
  let act: ReactNode = null;
  if (c.ok && item && onTick) act = <button type="button" className="cl-undo" disabled={busy} aria-label={tr`Untick ${sayDb(c.label)}`} onClick={() => { onTick(false); }}>{tr('Untick')}</button>;
  else if (c.ok || !open) act = null;
  else if (item) act = onTick ? <button type="button" className={cls} disabled={busy} aria-label={tr`Mark ${sayDb(c.label)} as done`} onClick={() => { onTick(true); }}>{tr('Mark as done')}</button> : null;
  else if (c.code === 'earlier_months' && onEarlier) act = <button type="button" className={cls} onClick={onEarlier.go}>{tr`Go to ${onEarlier.name}`}</button>;
  else if (c.code === 'an_posted' && onOpening) act = <button type="button" className={cls} onClick={onOpening}>{tr('See them')}</button>;
  else if (w.to) act = <Link className={cls} to={w.to}>{w.act}</Link>;
  return (
    <div className="cl-chk">
      <span className={`cl-num${c.ok ? ' ok' : ''}${just ? ' ink' : ''}`} aria-hidden="true">{n}</span>
      <div className="cl-what">
        <div>{c.code === 'month_ended' && month ? tr`Wait for the end of ${monthName(month)}` : w.title}</div>
        <div className="mono"><span>{said}</span>
          {w.flow ? <span>{w.flow}</span> : null}
          {c.due && !c.ok ? <><span>{tr`due ${formatDate(c.due)}`}</span><span className={c.days !== null && c.days <= 7 ? 'cl-late' : 'cl-days'}>{c.days === null ? '' : c.days < 0 ? tr`${plural(-c.days, 'day', 'days')} late` : tr`${plural(c.days, 'day', 'days')} left`}</span></> : null}
          {c.a !== null && c.note && !c.ok ? <span>{tr(RETURN[c.note] ?? c.note)}</span> : null}
          {more.slice(0, SHOWN).map((m) => <span key={m}>{sayDb(m)}</span>)}
          {more.length > SHOWN ? <span>{tr`and ${more.length - SHOWN} more`}</span> : null}
        </div>
      </div>
      <div className="cl-do">{act}{c.ok && !(item && onTick) ? <span className="mono">{w.done}</span> : null}</div>
    </div>
  );
}
