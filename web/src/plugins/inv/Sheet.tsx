import { useState, type ReactNode } from 'react';
import { said, type Said } from '../../core/api/action';
import { currentEpoch } from '../../core/api/client';
import { formatAmount, formatDate, isZero, plural, type Amount, type IsoDate } from '../../core/format';
import { ClipIcon, CrossIcon, EqualsIcon, NotEqualsIcon, PlusIcon } from '../../core/icons';
import { FILES, upload } from '../../core/journal/upload';
import { Refusal } from '../../core/Pages';
import type { BookLine, Company, Opened, Tax } from './desk';
import type { Attached, Problem } from './settle';
import { lifeOf, share, type Dot } from './timeline';
import { sayDb, tr } from '../../core/lang';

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
  return <p className="nv-law">{[...parts, ...(c.capital ? [tr`capital ${formatAmount(c.capital)}`] : [])].join(', ')}</p>;
}

/** The sums under the lines; empty while the database has not told them. */
export function Sums({ ht, taxes, ttc, old }: { ht: Amount | null; taxes: Tax[]; ttc: Amount | null; old?: boolean }) {
  return (
    <div className={old ? 'nv-sum ed-old' : 'nv-sum'} role="group" aria-label={tr('Sums')}>
      <div><span>{tr('Before TVA')}</span><span>{ht ? formatAmount(ht) : ''}</span></div>
      {taxes.map((t) => <div key={t.label}><span>{sayDb(t.label)}</span><span>{formatAmount(t.amount)}</span></div>)}
      <div className="all"><span>{tr('Total')}</span><span>{ttc ? formatAmount(ttc) : ''}</span></div>
    </div>
  );
}

/** The entry an invoice books, as a T. */
export function Books({ lines, old, short }: { lines: BookLine[]; old?: boolean; short?: boolean }) {
  const side = (name: string, s: 'debit' | 'credit') => (
    <div><em>{name}</em>{lines.filter((l) => !isZero(l[s])).map((l, i) => (
      <div key={i} className="nv-e"><div><span>{l.account_no}</span><span>{formatAmount(l[s])}</span></div><small title={l.account}>{l.account}{l.tax_code ? `, ${l.tax_code}` : ''}</small></div>
    ))}</div>
  );
  return <div className={`nv-t2${short ? ' short' : ''}${old ? ' ed-old' : ''}`} role="group" aria-label={tr('Lines of its entry')}>{side(tr('Debit'), 'debit')}<i aria-hidden="true"></i>{side(tr('Credit'), 'credit')}</div>;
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

/** F4.79: the invoice's own bar: a dashed one for a draft; else filled by what settled it, then its delay. `next`: the payment being typed (F4.81), its
 * letter dashed, the part it fills in a lighter colour. */
export function Life({ made, dueOn, dueNote, bar }: {
  made: string; dueOn: string; dueNote: string;
  bar: { due: number; end: number; paid: number; late: string | null; dots: (Dot & { x: number })[]; next?: { letter: string; x: number; fills: number } } | null;
}) {
  return (
    <div className="nv-life" ref={at(bar ? { '--due': pc(bar.due), '--end': pc(bar.end), '--gap': pc(bar.end - bar.due), '--paid': pc(bar.paid), '--mark': pc(Math.max(bar.due, 12)), '--next': pc(bar.next?.fills ?? 0) } : { '--due': '100%' })}>
      <div className="nv-ends"><span><b>{made}</b>{made ? ' made' : ''}</span>
        <span className={bar && bar.due < 88 ? 'nv-due placed' : 'nv-due'}><b>{dueOn}</b>{dueNote}</span></div>
      <div className="nv-rail">
        <div className={bar ? (bar.late === null ? 'nv-bar' : 'nv-bar late') : 'nv-bar draft'}>{bar?.next ? <i className="next"></i> : null}{bar ? <i></i> : null}</div>
        {bar && bar.end > bar.due ? <div className={bar.late === null ? 'nv-over after' : 'nv-over'}></div> : null}
        {bar?.dots.map((d) => <span key={d.letter} className="nv-dot" title={tr`${formatAmount(d.amount)} on ${formatDate(d.date)}, letter ${d.letter}`} ref={at({ '--at': pc(d.x) })}>{d.letter}</span>)}
        {bar?.next ? <span className="nv-dot next" title={tr`This payment, letter ${bar.next.letter}`} ref={at({ '--at': pc(bar.next.x) })}>{bar.next.letter}</span> : null}
        {bar?.late ? <span className="nv-days">{bar.late}</span> : null}
      </div>
    </div>
  );
}

/** F4.79, F4.81: the bar of an invoice opened. */
export function OwnLife({ o, next }: { o: Opened; next?: { letter: string; date: IsoDate; left: Amount } }) {
  const letters = o.settled_by.flatMap((s) => (s.letter === null ? [] : [{ letter: s.letter, date: s.date, amount: s.amount }]));
  const l = lifeOf({ date: o.date, due: o.due, as_of: o.as_of, late: o.late, dots: [...letters.map((d) => d.date), ...(next ? [next.date] : [])] });
  return (
    <Life made={day(o.date)} dueOn={day(o.due)} dueNote={o.entry ? tr(' due') : o.days === o.terms ? tr` due, their ${o.terms} days` : tr` due, in ${o.days} days`}
      bar={o.entry ? { due: l.due, end: l.end, paid: o.total ? share(o.settled, o.total) : 0, late: o.late === null ? null : tr`${plural(o.late, 'day', 'days')} late`, dots: letters.map((d) => ({ ...d, x: l.at(d.date) })),
        ...(next && o.total ? { next: { letter: next.letter, x: l.at(next.date), fills: 100 - share(next.left, o.total) } } : {}) } : null} />
  );
}

/** What the database says of what is typed: what stops it, what it warns of; or why it refused it. */
export function Problems({ refused, problems }: { refused: Said | null; problems: Problem[] }) {
  if (refused) return <Refusal sentence={refused.sentence} code={refused.code} />;
  return problems.length ? <ul className="nv-todo">{problems.map((p) => <li key={p.message} className={p.severity}>{sayDb(p.message)}{p.code ? <small>{p.code}</small> : null}</li>)}</ul> : null;
}

/** C7.19: a draft is discarded with its reason, not required. */
export function DiscardCard({ busy, refused, onCancel, onDiscard }: { busy: boolean; refused: Said | null; onCancel: () => void; onDiscard: (reason: string) => void }) {
  const [why, setWhy] = useState('');
  return (
    <article className="nv-card" aria-label={tr('Discard')}>
      <div className="reason nv-reason">
        <label className="reason-label" htmlFor="nv-discard">{tr('Why discard it (optional)')}</label>
        <textarea id="nv-discard" value={why} autoFocus onChange={(e) => { setWhy(e.target.value); }}></textarea>
        {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
        <div className="sel-actions">
          <button type="button" className="j-out" onClick={onCancel}>{tr('Cancel')}</button>
          <button type="button" className="j-outv" disabled={busy} onClick={() => { onDiscard(why); }}>{tr('Discard')}</button>
        </div>
      </div>
    </article>
  );
}

/** C17: the paper it is booked from, which goes up at once and is the draft's once made. `saved`: it is the draft's already: another may take its place. */
export function Attach({ label, doc, saved, held, onDoc }: { label: string; doc: Attached | null; saved: boolean; held: boolean; onDoc: (d: Attached | null) => void }) {
  const [state, setState] = useState<{ busy: boolean; refused: Said | null }>({ busy: false, refused: null });
  const send = (file: File | undefined) => {
    if (!file || held || state.busy) return;
    const session = currentEpoch();
    setState({ busy: true, refused: null });
    upload(file).then((id) => {
      // F1.5
      if (session !== currentEpoch()) return;
      setState({ busy: false, refused: null });
      onDoc({ id, name: file.name });
    }, (e: unknown) => { setState({ busy: false, refused: said(e, tr('The file did not arrive: attach it again')) }); });
  };
  return (
    <div className="nv-file">
      {doc ? <div className="ed-doc"><ClipIcon /><span>{doc.name}</span>
        {saved ? null : <button type="button" className="ed-x" aria-label={tr`Take off ${doc.name}`} disabled={held} onClick={() => { onDoc(null); }}><CrossIcon /></button>}</div>
        : <label className="nv-add nv-send"><PlusIcon />{state.busy ? tr('Sending') : label}
          <input type="file" accept={FILES} disabled={held || state.busy} onChange={(e) => { send(e.target.files?.[0]); e.target.value = ''; }} /></label>}
      {state.refused ? <Refusal sentence={state.refused.sentence} code={state.refused.code} /> : null}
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
