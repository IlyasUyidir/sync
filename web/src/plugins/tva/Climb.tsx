import { useState } from 'react';
import { formatAmount, isZero } from '../../core/format';
import { EqualsIcon, NotEqualsIcon } from '../../core/icons';
import { initials } from '../../core/session/session';
import { climb, HEIGHT, rungs, WIDE, type Side, type Step } from './geometry';
import type { Now, Stage } from './steps';
import type { Page } from './types';
import { tr } from '../../core/lang';

const at = (vars: Record<string, string>) => (el: HTMLElement | null) => { if (el) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v); };
/** The drawing is 1128 wide: a place on it, whatever the width of the screen. */
const x = (px: number) => `${(px / 1128) * 100}%`;
const LEFT = 468;
const px = (n: number) => `${Math.round(n)}px`;
const SEATS = [[1054, 74], [976, 74], [898, 74], [764, 130]] as const;
// under these heights, a block has no room for what it says, nor a rung for its ring: they stand above it
const TALK = 76;
const RING = 224;
const long = (text: string) => (text.length > 10 ? ' longer' : text.length > 8 ? ' long' : '');
/** The same for a step's amount, in the width it has. */
const fits = (text: string, wide: number) => (text.length * 6 > wide ? ' longer' : text.length * 7.4 > wide ? ' long' : '');

type Props = {
  page: Page; name: string; tab: Side | 'all' | 'rate'; stages: Stage[]; now: Now; busy: boolean; synced: boolean; gap: string;
  onStep: (step: Step) => void; onAll: () => void; onStage: (n: number) => void; onNext: () => void; onAlso: () => void;
};

/** The two sides of a return: the payments climb to what is owed, the State's steps climb to it from the other side. */
export function Climb({ page, name, tab, stages, now, busy, synced, gap, onStep, onAll, onStage, onNext, onAlso }: Props) {
  const { steps, level, zero } = climb(page, tab === 'rate');
  const [over, setOver] = useState<number | null>(null);
  const credit = !isZero(page.new_credit);
  const many = steps.length > WIDE;
  const slot = Math.min(LEFT / Math.max(steps.length, 1), LEFT / 2);
  const start = LEFT - slot * steps.length;
  const thin = steps.length > 60 ? ' thinner' : many ? ' thin' : '';
  const muted = (s: Step) => (tab === 'collected' || tab === 'deducted') && s.side !== tab;
  const owes = credit ? tr('Credit') : page.status === 'running' ? tr('So far') : tr('You owe');
  const amount = formatAmount(credit ? page.new_credit : page.due);
  // both sides stand on the zero line
  const stands = level - zero;
  const reached = Math.max(stands, 5);
  const heights = rungs(stands);
  const low = stands < RING;
  const ground = px(zero);
  // too many to say them all: the one pointed at, else the tallest
  const seen = steps.filter((s) => !muted(s));
  const tallest = (seen.length ? seen : steps).reduce<Step | undefined>((a, s) => (!a || s.high - s.low > a.high - a.low ? s : a), undefined);
  const pointed = over === null ? undefined : steps[over];
  const said = pointed && !muted(pointed) ? pointed : tallest;
  const where = (e: React.MouseEvent<HTMLElement>) => { const r = e.currentTarget.getBoundingClientRect(); return Math.min(steps.length - 1, Math.max(0, Math.floor(((e.clientX - r.left) / r.width) * steps.length))); };
  const { next, also, back } = now;
  return (
    <section className="tv-card" aria-label={tr`TVA of ${name}`}>
      <h2 className="tv-side books" title={`${page.regime === 'debits' ? tr('Counted when invoiced (débits)') : tr('Counted when paid (encaissements)')}, ${page.periodicity === 'quarterly' ? tr('quarterly') : tr('monthly')}`}>{tr('Your books')}</h2>
      <h2 className="tv-side state">{tr('The State')}</h2>
      <i className="tv-seam" aria-hidden="true"></i>
      <div className="tv-words">
        {many ? (said ? <SaidStep s={said} n={steps.indexOf(said)} of={steps.length} /> : null) : steps.map((s, n) => (muted(s) ? null : (
          <button key={s.key} type="button" className={`tv-h${fits(s.amount, slot - 4)}`} data-pops title={s.title || undefined} disabled={s.items.length === 0} ref={at({ '--x': x(start + n * slot), '--w': x(slot) })} onClick={() => { onStep(s); }}><b>{s.amount}</b><span>{s.name}</span></button>
        )))}
        {many ? <button type="button" className="tv-all" data-pops onClick={onAll}>{tr`See all ${tab === 'rate' ? steps.length : seen.length}`}</button> : null}
      </div>
      <div className={`tv-plot${zero > 1 ? ' raised' : ''}${tab === 'deducted' ? ' deducted' : ''}`}>
        <i className="tv-level" aria-hidden="true" ref={at({ '--b': px(level) })}></i>
        {zero > 1 ? <i className="tv-zero" aria-hidden="true" ref={at({ '--b': px(zero) })}></i> : null}
        {steps.map((s, n) => {
          const seat = { '--x': x(start + n * slot), '--w': x(slot) };
          const room = HEIGHT - Math.max(s.high, zero);
          return (
            <span key={s.key} className={`tv-col${thin}${muted(s) ? ' mute' : ''}${many && s === said ? ' said' : ''}`} aria-hidden="true">
              {!many && !muted(s) && room > 14 ? <i className="tv-drop" ref={at({ ...seat, '--h': px(room - 6) })}></i> : null}
              {s.was ? <i className="was" ref={at({ ...seat, '--b': px(s.was.from), '--h': px(s.was.to - s.was.from) })}></i> : null}
              <i className={s.up ? 'new' : 'gone'} ref={at({ ...seat, '--b': px(s.low), '--h': px(s.high - s.low) })}></i>
            </span>
          );
        })}
        {many ? <div className="tv-over" aria-hidden="true" data-pops onMouseMove={(e) => { setOver(where(e)); }} onMouseLeave={() => { setOver(null); }} onClick={(e) => { const s = steps[where(e)]; if (s?.items.length) onStep(s); }}></div> : null}
        {steps.length ? null : <p className="tv-none">{tr('Nothing bought or sold with TVA yet')}</p>}
        <div className={stands >= TALK ? 'tv-block owe' : 'tv-block owe bare'} ref={at({ '--x': x(LEFT), '--w': x(130), '--b': ground, '--h': px(reached) })}>{stands >= TALK ? <Says word={owes} amount={amount} /> : null}</div>
        {stands >= TALK ? null : <div className="tv-above" ref={at({ '--x': x(LEFT), '--w': x(130), '--b': ground, '--h': px(reached) })}><Says word={owes} amount={amount} /></div>}

        {stages.map((s, n) => {
          const [left, wide] = SEATS[n] ?? [0, 0];
          const tall = heights[n] ?? 0;
          const seat = { '--x': x(left), '--w': x(wide), '--b': ground, '--h': px(tall) };
          const last = n === 3;
          const ring = last || (s.done && !s.person) ? null : <span className="tv-ring" aria-hidden="true">{s.person ? initials(s.person) : ''}</span>;
          const look = s.done ? ' done' : s.now ? ' now' : '';
          return (
            <div key={n} className={`tv-stage${look}`}>
              <div className={(last ? tall < TALK : low) ? 'tv-block rung bare' : 'tv-block rung'} ref={at(seat)}>{last ? (tall >= TALK ? <Says word={credit ? tr('Carried') : tr('Paid')} amount={formatAmount(settled(page, s.done))} /> : null) : low ? null : ring}</div>
              <div className="tv-who" ref={at(seat)}>
                {low ? ring : null}
                {(last ? page.payment !== null : s.done) ? <button type="button" data-pops onClick={() => { onStage(n); }}>{s.name}</button> : <b>{s.name}</b>}
                <span>{s.under}</span>
              </div>
            </div>
          );
        })}

        <div className="tv-meet">
          <span className={synced ? 'tv-node' : 'tv-node differs'} role="img" aria-label={synced ? tr('In sync') : tr('Not in sync')}>{synced ? <EqualsIcon size={30} stroke="2.6" /> : <NotEqualsIcon size={30} />}</span>
          <span className={synced ? 'tv-gap' : 'tv-gap differs'}>{gap}</span>
          {next === null ? null : 'wait' in next ? <span className="tv-wait">{next.wait}</span> : <button type="button" className="tv-next" data-pops disabled={busy} onClick={onNext}>{next.label}</button>}
          {also ? <button type="button" className="tv-also" disabled={busy} onClick={onAlso}>{also.label}</button> : null}
          {back ? <span className="tv-back">{back}</span> : null}
        </div>
      </div>
      <div className="tv-axis" aria-hidden="true">
        {many ? [steps[0], steps[steps.length - 1]].map((s, n) => <span key={n} className={n ? 'end' : 'start'}>{s?.foot}</span>)
          : steps.map((s, n) => <span key={s.key} ref={at({ '--x': x(start + n * slot), '--w': x(slot) })}>{s.foot}</span>)}
      </div>
    </section>
  );
}

/** What the State has: all of it, or nothing yet (F6.64: a payment pays the whole return). */
export const settled = (page: Page, done: boolean) => (done ? (isZero(page.new_credit) ? page.paid ?? page.due : page.new_credit) : NOTHING);
const NOTHING = '0.00' as unknown as Page['due'];

const Says = ({ word, amount }: { word: string; amount: string }) => <><div className="tv-word">{word}</div><div className={`tv-amount${long(amount)}`}>{amount}</div></>;

/** The words of one step among many, over it and inside the climb. */
function SaidStep({ s, n, of }: { s: Step; n: number; of: number }) {
  const share = (n + 0.5) / of;
  return <p className={share > 0.6 ? 'tv-said right' : 'tv-said'} ref={at({ '--x': x((share > 0.6 ? 1 - share : share) * LEFT) })}><b>{s.amount}</b>{[s.name, s.foot].filter(Boolean).join(', ')}</p>;
}
