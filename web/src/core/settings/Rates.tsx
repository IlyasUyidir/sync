import { useState } from 'react';
import { rpc } from '../api/client';
import { formatDate } from '../format';
import { dateArg } from '../journal/JournalList';
import { Field, Form, useRun } from '../page/parts';
import { Pop } from '../page/Pop';
import { useCore, type Core } from './core';
import { Bar, useHeadline } from './frame';
import { drawing, headline, percentOf, shortOf } from './drawing';
import { msg, sayDb, tr } from '../lang';

const ADD = 'rate-add';
/** 20 or 12,5, as 0.2000 or 0.1250: a rate, moved as text. */
export function rateArg(typed: string): string | undefined {
  const [, whole = '', part = ''] = /^(\d{1,2})(?:[.,](\d{1,2}))?$/.exec(typed.trim()) ?? [];
  return whole === '' ? undefined : `0.${whole.padStart(2, '0')}${part.padEnd(2, '0')}`;
}

/** F1.15, C6.7 to C6.10: each rate climbs or goes down to what it becomes; the date of the document picks it. */
export function Rates() {
  const core = useCore();
  const [open, setOpen] = useState<'add' | 'all' | null>(null);
  const d = core ? drawing(core) : null;
  useHeadline(d ? headline(d) : '');
  if (!core || !d) return null;
  const order = ORDER.map((x) => tr(x));
  const close = () => { setOpen(null); };
  return (
    <div className="st-stand">
      <Bar><button type="button" className="st-o" data-pops onClick={() => { setOpen('add'); }}>{tr('Add a rate')}</button></Bar>
      <section className="st-card st-rates" aria-label={tr('TVA rates')}>
        <div className="st-graph">
          <svg viewBox="0 -30 800 438" role="img" aria-label={d.paths.map((p) => `${shortOf(p.code)}: ${[...new Set(p.code.rates.map((r) => percentOf(r.rate)).reverse())].join(tr(', then '))}`).join('; ')}>
            {d.steps.map((s) => (s.now ? <rect key={s.on} className="st-now" x={s.x - 40} y="12" width="80" height="346" rx="14" /> : null))}
            {d.paths.map((p) => <path key={p.code.code} className={`st-path k${p.look}`} d={`M${p.points.map((q) => `${q.x} ${q.y}`).join('L')}`}><title>{sayDb(p.code.label)}</title></path>)}
            {d.paths.map((p) => p.points.map((q) => <circle key={`${p.code.code}${q.x}`} className={`st-point k${p.look}`} cx={q.x} cy={q.y} r="6" />))}
            {d.ticks.map((t) => <text key={t.rate} className="st-tick" x="36" y={t.y + 5}>{percentOf(t.rate)}</text>)}
            {d.steps.map((s) => <text key={s.on} className={s.now ? 'st-when now' : 'st-when'} x={s.x} y="371">{s.label}</text>)}
          </svg>
        </div>
        <div className="st-ends">
          <div className={d.ends.length > 2 ? 'st-end-list many' : 'st-end-list'}>{d.ends.map((e) => (
            <button key={e.rate} type="button" className="st-end" data-pops onClick={() => { setOpen('all'); }}>
              <span className="st-end-rate">{percentOf(e.rate)}</span>
              <span className="st-end-codes">{e.codes.map((c) => <span key={c.code}>{shortOf(c)}</span>)}</span>
            </button>
          ))}</div>
          {d.zero.length ? <p><b>0 %</b>{[...new Set(d.zero.map(shortOf))].sort((a, b) => order.indexOf(a) - order.indexOf(b)).join(', ').toLowerCase().replace(/^./, (x) => x.toUpperCase())}</p> : null}
        </div>
      </section>
      {open === 'add' ? <Adding core={core} onClose={close} /> : open === 'all' ? (
        <Pop label={tr('TVA rates')} className="st-at-wide" title={tr('Every rate, and since when')} onClose={close}>
          <div className="st-scroll"><table className="pg-t"><tbody>{core.codes.map((c) => (
            <tr key={c.code} className={c.active ? undefined : 'off'}><td>{sayDb(c.label)}<small className="pg-mono">{c.code}</small></td><td className="r">{percentOf(c.rates.find((r) => r.valid_from <= core.as_of)?.rate ?? '0')}</td>
              <td className="pg-soft">{c.rates.map((r) => tr`${percentOf(r.rate)} from ${formatDate(r.valid_from)} (${sayDb(r.label)})`).join(', ')}</td></tr>
          ))}</tbody></table></div>
        </Pop>
      ) : null}
    </div>
  );
}
const ORDER = [msg('Export'), msg('Exempt'), msg('Suspended'), msg('Out of scope')];

function Adding({ core, onClose }: { core: Core; onClose: () => void }) {
  const { busy, run, refused } = useRun([ADD]);
  const taxed = core.codes.filter((c) => c.treatment === 'taxable');
  const [t, setT] = useState({ code: taxed.some((c) => c.code === 'T20') ? 'T20' : taxed[0]?.code ?? '', rate: '', from: '', label: '' });
  const from = dateArg(t.from);
  const rate = rateArg(t.rate);
  return (
    <Pop label={tr('Add a rate')} className="st-at-bar" title={tr('A new rate, from a day')} onClose={onClose}>
      <Form label={tr('New rate')} submit={tr('Add the rate')} busy={busy} ready={rate !== undefined && typeof from === 'string' && t.label.trim() !== ''} refused={refused(ADD)}
        onSubmit={() => { run(ADD, [() => rpc('core', 'tva_rate_add', { code: t.code, rate, valid_from: from, label: t.label.trim() })], onClose); }}>
        <Field label={tr('For')} size="w" value={t.code} options={taxed.map((c) => ({ value: c.code, label: tr`${shortOf(c)} (${percentOf(c.rates.find((r) => r.valid_from <= core.as_of)?.rate ?? '0')} now)` }))} onChange={(code) => { setT({ ...t, code }); }} />
        <Field label={tr('Rate (%)')} size="s" numeric value={t.rate} invalid={t.rate !== '' && rate === undefined} onChange={(v) => { setT({ ...t, rate: v }); }} />
        <Field label={tr('From')} size="s" placeholder={tr('dd/mm/yyyy')} value={t.from} invalid={from === undefined} onChange={(v) => { setT({ ...t, from: v }); }} />
        <Field label={tr('Why')} size="w" value={t.label} placeholder="LF 2027" onChange={(label) => { setT({ ...t, label }); }} />
      </Form>
    </Pop>
  );
}
