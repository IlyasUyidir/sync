import { useState } from 'react';
import { formatAmount, monthName, type IsoDate } from '../../core/format';
import { vars } from '../../core/page/stage';
import { firstName } from '../../core/session/session';
import { words, type Checked } from './Check';
import { tr } from '../../core/lang';

/** F8.29: the checks a closed month passed, with their two figures. */
export function Passed({ checks, name }: { checks: Checked[]; name: string }) {
  return (
    <section className="st-card cl-passed" aria-label={tr`Checks of ${name}`} ref={vars({ '--n': String(checks.length) })}>{checks.map((c, i) => {
      const w = words(c, false);
      return (
        <div key={c.code}>
          <span className="cl-num ok" aria-hidden="true">{i + 1}</span><span>{w.title}</span>
          {c.a !== null && c.b !== null ? <><b>{formatAmount(c.a)}</b><span className="cl-tick" role="img" aria-label={tr('In sync')}>=</span><b>{formatAmount(c.b)}</b></>
            : <><small>{c.kind === 'item' && c.tick ? tr`Ticked by ${firstName(c.tick.by)}` : w.done}</small><span className="cl-tick" role="img" aria-label={tr('In sync')}>=</span></>}
        </div>
      );
    })}</section>
  );
}

/** F8.29: the shop front of a closed month: its shutter down, half up while someone says why it opens again, up once it does. */
export function Front({ month, by, at, just, reason, busy, onAsk, onKeep, onReopen, onClose }: {
  month: IsoDate; by: string; at: 'shut' | 'open'; just: boolean; reason: string; busy: boolean; onAsk: boolean; onKeep: () => void; onReopen: (why: string) => void; onClose: (() => void) | null;
}) {
  const [asking, setAsking] = useState(false);
  const [why, setWhy] = useState('');
  const name = monthName(month);
  const is = at === 'open' ? 'open' : asking ? 'asking' : 'shut';
  return (
    <section className={`cl-front ${is}${just ? ' fall' : ''}`} aria-label={name}>
      {is === 'asking' ? (
        <form aria-label={tr`Reopen ${name}`} onSubmit={(e) => { e.preventDefault(); if (why.trim() !== '' && !busy) onReopen(why.trim()); }}>
          <span><label htmlFor="cl-why">{tr`Why reopen ${name}`}</label><input id="cl-why" value={why} autoFocus autoComplete="off" onChange={(e) => { setWhy(e.target.value); }} /></span>
          <button type="button" className="st-o" onClick={() => { setAsking(false); setWhy(''); onKeep(); }}>{tr('Keep it closed')}</button>
          <button type="submit" className="st-v" disabled={why.trim() === '' || busy}>{tr('Reopen it')}</button>
        </form>
      ) : is === 'open' ? (
        <div className="cl-again"><span><b>{tr`${name} is open`}</b><span>{reason}</span></span>{onClose ? <button type="button" className="st-v" disabled={busy} onClick={() => { setAsking(false); setWhy(''); onClose(); }}>{tr`Close ${name}`}</button> : null}</div>
      ) : null}
      <div className="cl-slats">
        <div><b>{tr`${name.toUpperCase()} · CLOSED`}</b><small>{by}</small>{is === 'shut' && onAsk ? <button type="button" onClick={() => { setAsking(true); }}>{tr('Reopen')}</button> : null}</div>
        <i aria-hidden="true"></i>
      </div>
    </section>
  );
}
