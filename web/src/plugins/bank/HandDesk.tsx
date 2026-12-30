import { useState } from 'react';
import { formatAmount, type Amount } from '../../core/format';
import { useCheck } from '../../core/journal/useCheck';
import { Refusal } from '../../core/Pages';
import { vars } from '../../core/page/stage';
import { dayMonth, fit, itemsOf, place, type Placed } from './desk';
import type { Row } from './types';
import { tr } from '../../core/lang';

/** F5.47: bank.match_check(). */
type Told = { statement: Amount; books: Amount; apart: Amount; ready: boolean };

/** What an item says: its name, then what tells it from another; piled low, only what fits a line. */
function nameOf(i: Placed): string {
  const day = dayMonth(i.date);
  if (!i.up) return `${day}  ${i.ref === null ? i.label : `${i.label}, ${i.ref}`}`;
  if (i.h > 80) return i.ref === null ? i.label : `${i.label}, ${i.ref}`;
  return `${i.ref ?? i.label}, ${day}`;
}

/** F5.47: a match by hand: what is picked goes up into its side's frame, both sides added up by the database. */
export function HandDesk({ rows, busy, onMatch, onLeave }: { rows: Row[]; busy: boolean; onMatch: (statement: number[], books: number[], note: string) => void; onLeave: () => void }) {
  const [picked, setPicked] = useState<ReadonlySet<string>>(new Set());
  const [note, setNote] = useState('');
  const all = itemsOf(rows);
  // an entry or a line a colleague matched meanwhile is no longer there to pick
  const on = new Set(all.filter((i) => picked.has(i.key)).map((i) => i.key));
  const of = (side: Row['side']) => all.filter((i) => i.side === side && on.has(i.key)).map((i) => i.id);
  const [statement, books] = [of('statement'), of('books')];
  const check = useCheck<Told>('match_check', on.size ? JSON.stringify({ statement_line_ids: statement, entry_line_ids: books }) : null, busy, 'bank', 120);
  const told = on.size ? check.answer : null;
  const both = statement.length > 0 && books.length > 0;
  const { items, frame, height } = place(all, on);
  const flip = (key: string) => { if (!busy) { const n = new Set(on); if (!n.delete(key)) n.add(key); setPicked(n); } };
  const total = (is: number[], a: Amount | undefined) => (is.length && a !== undefined ? formatAmount(a) : '0,00');
  // equal, but one side has to be a single line (F5.15)
  const many = statement.length > 1 && books.length > 1;
  const mark = !both || !told ? 'asks' : told.ready ? 'even' : 'ne';
  const [left, right] = [total(statement, told?.statement), total(books, told?.books)];
  return (
    <>
      <div className="st-bar bk-bar">
        <span className="st-gap"></span>
        <input className="bk-line bk-note" aria-label={tr('Note')} placeholder={tr('Note')} value={note} onChange={(e) => { setNote(e.target.value); }} />
        <button type="button" className="st-o" onClick={onLeave}>{tr('Cancel')}</button>
      </div>
      {check.refused ? <Refusal sentence={check.refused.sentence} code={check.refused.code} /> : null}
      <div className="bk-over">
        <section className="st-card bk-hand" aria-label={tr('Match by hand')} ref={vars({ '--tall': `${height}px`, '--frame': `${frame}px` })}>
          <i className="bk-mid-line" aria-hidden="true"></i>
          <h2 className="left">{tr('Statement')}</h2><h2 className="right">{tr('Your books')}</h2>
          <b className={`bk-side-sum left ${statement.length ? '' : 'none'} ${fit(left)}`}>{left}</b>
          <b className={`bk-side-sum right ${books.length ? '' : 'none'} ${fit(right)}`}>{right}</b>
          <i className="bk-frame left" aria-hidden="true"></i><i className="bk-frame right" aria-hidden="true"></i>
          {items.map((i) => (
            <button key={i.key} type="button" className={`bk-it ${i.side}${i.up ? ` up t${i.tone}` : ''}${i.up && i.h > 80 ? ' high' : ''}`} aria-pressed={i.up} ref={vars({ '--y': `${i.y}px`, '--h': `${i.h}px` })} onClick={() => { flip(i.key); }}>
              <span>{nameOf(i)}</span><b>{formatAmount(i.amount, true)}</b>
            </button>
          ))}
          <span className={`bk-knot ${mark}`} role="img" aria-label={mark === 'even' ? tr('In sync') : mark === 'ne' ? tr('Out of sync') : tr('Pick a line on each side')}>{mark === 'even' ? '=' : mark === 'ne' ? '≠' : '?'}</span>
          <div className={check.fresh ? 'bk-verdict' : 'bk-verdict old'}>
            {mark === 'ne' && told ? <span>{many && /^0+\.0+$/.test(String(told.apart)) ? tr('One line on one side') : tr`${formatAmount(told.apart)} apart`}</span> : <span></span>}
            {mark === 'even' ? <button type="button" className="st-v" disabled={busy || !check.fresh} onClick={() => { onMatch(statement, books, note.trim()); }}>{tr('Match them')}</button> : null}
          </div>
        </section>
      </div>
    </>
  );
}
