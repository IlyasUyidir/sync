import type { ReactNode } from 'react';
import { formatAmount, formatDate, isZero, type Amount, type IsoDate } from '../../core/format';
import { NotEqualsIcon, EqualsIcon } from '../../core/icons';
import type { BookLine, Company, Tax } from './desk';
import type { Dot } from './timeline';

/** P8.10: positions only known at run time, as custom properties. */
export const at = (vars: Record<string, string>) => (el: HTMLElement | null) => {
  if (el) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v);
};
export const pc = (n: number) => `${n}%`;

type Who = { name: string; ice: string | null; address: string | null; city: string | null };
export const where = (w: Pick<Who, 'address' | 'city'>) => [w.address, w.city].filter(Boolean).join(', ');

/** The head of the paper: who sends it, and its number. */
export function Head({ from, number, under }: { from: Who; number: string; under: string }) {
  return (
    <>
      <div className="nv-top"><div className="nv-from"><h2>{from.name}</h2><p>{where(from)}</p></div><div className="nv-no">{number}<small>{under}</small></div></div>
      <hr className="nv-hr" />
    </>
  );
}

/** F4.21: the company's numbers, as each invoice carries them. */
export function Law({ c }: { c: Company }) {
  const parts = [['ICE', c.ice], ['IF', c.if_number], ['RC', c.rc_number?.replace(/^RC\s*/i, '') ?? null], ['TP', c.tp_number]].filter(([, v]) => v).map(([k, v]) => `${k ?? ''} ${v ?? ''}`);
  return <p className="nv-law">{[...parts, ...(c.capital ? [`capital ${formatAmount(c.capital)}`] : [])].join(', ')}</p>;
}

/** The sums under the lines; empty while the database has not told them. */
export function Sums({ ht, taxes, ttc, old }: { ht: Amount | null; taxes: Tax[]; ttc: Amount | null; old?: boolean }) {
  return (
    <div className={old ? 'nv-sum ed-old' : 'nv-sum'} role="group" aria-label="Sums">
      <div><span>Before TVA</span><span>{ht ? formatAmount(ht) : ''}</span></div>
      {taxes.map((t) => <div key={t.code}><span>{t.label}</span><span>{formatAmount(t.amount)}</span></div>)}
      <div className="all"><span>Total</span><span>{ttc ? formatAmount(ttc) : ''}</span></div>
    </div>
  );
}

/** The entry an invoice books, as a T. */
export function Books({ lines, old }: { lines: BookLine[]; old?: boolean }) {
  const side = (name: string, s: 'debit' | 'credit') => (
    <div><em>{name}</em>{lines.filter((l) => !isZero(l[s])).map((l, i) => (
      <div key={i} className="nv-e"><div><span>{l.account_no}</span><span>{formatAmount(l[s])}</span></div><small title={l.account}>{l.account}{l.tax_code ? `, ${l.tax_code}` : ''}</small></div>
    ))}</div>
  );
  return <div className={old ? 'nv-t2 ed-old' : 'nv-t2'} role="group" aria-label="Lines of its entry">{side('Debit', 'debit')}<i aria-hidden="true"></i>{side('Credit', 'credit')}</div>;
}

/** The round mark between the paper and what it books; `open`: something is left, and not late. */
export function Mark({ is, label }: { is: 'same' | 'open' | 'differs' | 'waits'; label: string }) {
  return (
    <>
      <span className={`nv-mark ${is}`} aria-hidden="true">{is === 'waits' ? null : is === 'differs' || is === 'open' ? <NotEqualsIcon size={22} /> : <EqualsIcon size={22} stroke="2.4" />}</span>
      <span className={`nv-say ${is}`} role="status">{label}</span>
    </>
  );
}

/** F4.79: the invoice's own bar: a dashed one for a draft; else filled by what settled it, then its delay. */
export function Life({ made, dueOn, dueNote, bar }: {
  made: string; dueOn: string; dueNote: string;
  bar: { due: number; end: number; paid: number; late: string | null; dots: (Dot & { x: number })[] } | null;
}) {
  return (
    <div className="nv-life" ref={at(bar ? { '--due': pc(bar.due), '--end': pc(bar.end), '--gap': pc(bar.end - bar.due), '--paid': pc(bar.paid), '--mark': pc(Math.max(bar.due, 12)) } : { '--due': '100%' })}>
      <div className="nv-ends"><span><b>{made}</b>{made ? ' made' : ''}</span>
        <span className={bar && bar.due < 88 ? 'nv-due placed' : 'nv-due'}><b>{dueOn}</b>{dueNote}</span></div>
      <div className="nv-rail">
        <div className={bar ? (bar.late === null ? 'nv-bar' : 'nv-bar late') : 'nv-bar draft'}>{bar ? <i></i> : null}</div>
        {bar && bar.end > bar.due ? <div className={bar.late === null ? 'nv-over after' : 'nv-over'}></div> : null}
        {bar?.dots.map((d) => <span key={d.letter} className="nv-dot" title={`${formatAmount(d.amount)} on ${formatDate(d.date)}, letter ${d.letter}`} ref={at({ '--at': pc(d.x) })}>{d.letter}</span>)}
        {bar?.late ? <span className="nv-days">{bar.late}</span> : null}
      </div>
    </div>
  );
}

export function Stage({ life, left, middle, right, label }: { life: ReactNode; left: ReactNode; middle: ReactNode; right: ReactNode; label: string }) {
  return (
    <section className="nv" aria-label={label}>
      {life}
      <div className="nv-grid"><div className="nv-side">{left}</div><div className="nv-mid"><i aria-hidden="true"></i>{middle}</div><div className="nv-side">{right}</div></div>
    </section>
  );
}

export const day = (d: IsoDate) => formatDate(d);
