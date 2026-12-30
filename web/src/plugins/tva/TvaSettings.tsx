import { useState } from 'react';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, type Amount, type IsoDate } from '../../core/format';
import { asRead } from '../../core/journal/DraftEditor';
import { amountArg, dateArg } from '../../core/journal/JournalList';
import { Field, Form, Mark, useRun } from '../../core/page/parts';
import { Pop } from '../../core/page/Pop';
import { useKept } from '../../core/settings/core';
import { inWords, msg, tr } from '../../core/lang';

/** F6.68: tva.settings(). */
type Settings = {
  as_of: IsoDate; settings: { valid_from: IsoDate; regime: 'encaissements' | 'debits'; periodicity: 'monthly' | 'quarterly'; option_declared_on: IsoDate | null }[];
  limits: { valid_from: IsoDate; per_day: Amount; per_month: Amount; over_limit: 'whole' | 'excess' }[]; deadlines: { valid_from: IsoDate; months_after: number; day_of_month: number | null }[];
  prefixes: { account_prefix: string; valid_from: IsoDate; label: string }[];
};
const REGIME = 'tva-setting';
const LIMIT = 'tva-limit';
const DEADLINE = 'tva-deadline';
const PREFIX = 'tva-prefix';
const REGIMES = [{ value: 'encaissements', label: msg('When paid (encaissements)') }, { value: 'debits', label: msg('When invoiced (débits)') }];
const PERIODS = [{ value: 'monthly', label: msg('Every month') }, { value: 'quarterly', label: msg('Every quarter') }];
const nameOf = (list: { value: string; label: string }[], v: string) => tr(list.find((x) => x.value === v)?.label ?? v);
/** The one in force on a day, or starting later. */
const now = (from: IsoDate, first: IsoDate | undefined, today: IsoDate) => (from > today ? <Mark>{tr('Later')}</Mark> : from === first ? <Mark tone="good">{tr('Now')}</Mark> : null);
/** 5 000 of 5 000,00. */
const round = (a: Amount) => formatAmount(a).replace(/,00$/, '');
type What = 'counted' | 'due' | 'cash' | 'never';

/** F1.15, F6.1 to F6.6: how TVA is counted, when it is due, and what gives no deduction, each in a word; its past and its changes open over it. */
export function TvaSettings() {
  const s = useKept(useRpc<Settings>('tva', 'settings'));
  const [open, setOpen] = useState<What | null>(null);
  if (!s) return null;
  const inForce = <T extends { valid_from: IsoDate }>(list: T[]) => list.find((x) => x.valid_from <= s.as_of);
  /** What it says, or the day it changes. */
  const until = (list: { valid_from: IsoDate }[], said: string) => { const next = list.filter((x) => x.valid_from > s.as_of).at(-1); return next ? tr`Changes on ${formatDate(next.valid_from)}` : said; };
  const [how, due, cash] = [inForce(s.settings), inForce(s.deadlines), inForce(s.limits)];
  const [first, ...more] = s.prefixes;
  const say = (what: What, name: string, big: string, small: string) => (
    <button type="button" data-pops aria-haspopup="dialog" onClick={() => { setOpen(what); }}><span>{name}</span><b>{big}</b><small>{small}</small></button>
  );
  return (
    <div className="st-stand">
      <section className="st-card st-rules" aria-label={tr('TVA rules')}>
        {say('counted', tr('Counted'), how?.regime === 'debits' ? tr('When invoiced') : tr('When paid'), until(s.settings, how?.periodicity === 'quarterly' ? tr('Every quarter') : tr('Every month')))}
        {say('due', tr('Due'), !due || due.day_of_month === null ? tr('Last day') : tr`Day ${due.day_of_month}`, until(s.deadlines, !due || due.months_after === 1 ? tr('Of the month after') : tr`Of the ${due.months_after} months after`))}
        {say('cash', tr('Most in cash'), cash ? tr`${round(cash.per_day)} a day` : tr('No limit'), until(s.limits, cash ? tr`${round(cash.per_month)} a month, per supplier` : ''))}
        {say('never', tr('Never deducted'), first ? `${first.account_prefix}${more.length ? ` + ${more.length}` : ''}` : tr('Nothing'), first ? first.label : tr('Every cost gives its TVA back'))}
      </section>
      {open ? <One key={open} what={open} s={s} onClose={() => { setOpen(null); }} /> : null}
    </div>
  );
}

function One({ what, s, onClose }: { what: What; s: Settings; onClose: () => void }) {
  const { busy, run, refused } = useRun([REGIME, LIMIT, DEADLINE, PREFIX]);
  const [t, setT] = useState({ from: '', regime: 'encaissements', periodicity: 'monthly', declared: '', limitFrom: '', day: '', month: '', over: 'whole', deadFrom: '', after: '1', on: '', prefix: '', prefixFrom: '', label: '' });
  const set = (more: Partial<typeof t>) => { setT((x) => ({ ...x, ...more })); };
  const day = (label: string, k: 'from' | 'declared' | 'limitFrom' | 'deadFrom' | 'prefixFrom') => <Field label={label} size="s" placeholder={tr('dd/mm/yyyy')} value={t[k]} invalid={dateArg(t[k]) === undefined} onChange={(v) => { set({ [k]: v }); }} />;
  const money = (label: string, k: 'day' | 'month') => <Field label={label} size="s" numeric value={t[k]} invalid={amountArg(t[k]) === undefined} onChange={(v) => { set({ [k]: v }); }} onBlur={() => { set({ [k]: asRead(t[k]) }); }} />;
  const isDay = (v: string) => typeof dateArg(v) === 'string';
  const inForce = (list: { valid_from: IsoDate }[]) => list.find((x) => x.valid_from <= s.as_of)?.valid_from;
  if (what === 'counted') return (
    <Pop label={tr('How TVA is counted')} className="st-over n0" title={tr('How TVA is counted')} onClose={onClose}>
      <table className="pg-t"><tbody>{(s.settings.length ? s.settings : [{ valid_from: null, regime: 'encaissements', periodicity: 'monthly', option_declared_on: null }]).map((x) => (
        <tr key={x.valid_from ?? ''}><td>{nameOf(REGIMES, x.regime)}{x.option_declared_on ? <small>{tr`declared on ${formatDate(x.option_declared_on)}`}</small> : null}</td><td>{nameOf(PERIODS, x.periodicity)}</td>
          <td className="nw">{x.valid_from ? <>{tr`from ${formatDate(x.valid_from)} `}{now(x.valid_from, inForce(s.settings), s.as_of)}</> : tr('from the start')}</td></tr>
      ))}</tbody></table>
      <Form label={tr('Change how TVA is counted')} submit={tr('Add the change')} busy={busy} refused={refused(REGIME)} ready={isDay(t.from) && (t.regime !== 'debits' || isDay(t.declared))}
        onSubmit={() => { run(REGIME, [() => rpc('tva', 'setting_add', { valid_from: dateArg(t.from), regime: t.regime, periodicity: t.periodicity, option_declared_on: t.regime === 'debits' ? dateArg(t.declared) : null })], () => { set({ from: '', declared: '' }); }); }}>
        <Field label={tr('Counted')} value={t.regime} options={inWords(REGIMES)} onChange={(regime) => { set({ regime }); }} /><Field label={tr('Returns')} value={t.periodicity} options={inWords(PERIODS)} onChange={(periodicity) => { set({ periodicity }); }} />
        {day(tr('From (first of a month)'), 'from')}{t.regime === 'debits' ? day(tr('Option declared on'), 'declared') : null}
      </Form>
    </Pop>
  );
  if (what === 'due') return (
    <Pop label={tr('When a return is due')} className="st-over n1" title={tr('When a return is due')} onClose={onClose}>
      <table className="pg-t"><tbody>{s.deadlines.map((d) => <tr key={d.valid_from}><td>{d.months_after === 1 ? tr`${d.day_of_month === null ? tr('The last day') : tr`Day ${d.day_of_month}`} of the month after` : tr`${d.day_of_month === null ? tr('The last day') : tr`Day ${d.day_of_month}`} of the ${d.months_after} months after`}</td><td className="nw r">{tr`from ${formatDate(d.valid_from)} `}{now(d.valid_from, inForce(s.deadlines), s.as_of)}</td></tr>)}</tbody></table>
      <Form label={tr('Change the deadline')} submit={tr('Add the change')} busy={busy} refused={refused(DEADLINE)} ready={isDay(t.deadFrom) && /^\d{1,2}$/.test(t.after) && (t.on === '' || /^\d{1,2}$/.test(t.on))}
        onSubmit={() => { run(DEADLINE, [() => rpc('tva', 'deadline_rule_add', { valid_from: dateArg(t.deadFrom), months_after: Number(t.after), day_of_month: t.on === '' ? null : Number(t.on) })], () => { set({ deadFrom: '' }); }); }}>
        <Field label={tr('Months after')} size="s" numeric value={t.after} onChange={(after) => { set({ after: after.trim() }); }} /><Field label={tr('Day')} size="s" numeric value={t.on} hint={tr('Empty: the last one')} onChange={(on) => { set({ on: on.trim() }); }} />{day(tr('From'), 'deadFrom')}
      </Form>
    </Pop>
  );
  if (what === 'cash') return (
    <Pop label={tr('Cash limits')} className="st-over n2" title={tr('The most in cash')} onClose={onClose}>
      <table className="pg-t"><tbody>{s.limits.map((l) => <tr key={l.valid_from}><td>{tr`${formatAmount(l.per_day)} a day, ${formatAmount(l.per_month)} a month, for each supplier`}<small>{l.over_limit === 'whole' ? tr('Above it, all the TVA of the payment is lost') : tr('Above it, the TVA of what goes over is lost')}</small></td><td className="nw r">{tr`from ${formatDate(l.valid_from)} `}{now(l.valid_from, inForce(s.limits), s.as_of)}</td></tr>)}</tbody></table>
      <Form label={tr('Change the cash limits')} submit={tr('Add the change')} busy={busy} refused={refused(LIMIT)} ready={isDay(t.limitFrom) && typeof amountArg(t.day) === 'string' && typeof amountArg(t.month) === 'string'}
        onSubmit={() => { run(LIMIT, [() => rpc('tva', 'cash_limit_add', { valid_from: dateArg(t.limitFrom), per_day: amountArg(t.day), per_month: amountArg(t.month), over_limit: t.over })], () => { set({ limitFrom: '', day: '', month: '' }); }); }}>
        {money(tr('A day'), 'day')}{money(tr('A month'), 'month')}<Field label={tr('Above it, lost')} value={t.over} options={[{ value: 'whole', label: tr('The whole TVA') }, { value: 'excess', label: tr('The share above') }]} onChange={(over) => { set({ over }); }} />{day(tr('From'), 'limitFrom')}
      </Form>
    </Pop>
  );
  return (
    <Pop label={tr('Costs with no deduction')} className="st-over n3" title={tr('Never deducted')} onClose={onClose}>
      <table className="pg-t"><tbody>{s.prefixes.map((p) => <tr key={p.account_prefix}><td>{p.account_prefix}</td><td>{p.label}</td><td className="nw r">{tr`from ${formatDate(p.valid_from)}`}</td></tr>)}</tbody></table>
      <Form label={tr('Add a cost with no deduction')} submit={tr('Add it')} busy={busy} refused={refused(PREFIX)} ready={/^[26]\d{1,7}$/.test(t.prefix) && isDay(t.prefixFrom) && t.label.trim() !== ''}
        onSubmit={() => { run(PREFIX, [() => rpc('tva', 'nondeductible_prefix_add', { account_prefix: t.prefix, valid_from: dateArg(t.prefixFrom), label: t.label.trim() })], () => { set({ prefix: '', prefixFrom: '', label: '' }); }); }}>
        <Field label={tr('Accounts under')} size="s" numeric value={t.prefix} onChange={(v) => { set({ prefix: v.trim() }); }} /><Field label={tr('Name')} value={t.label} onChange={(label) => { set({ label }); }} />{day(tr('From'), 'prefixFrom')}
      </Form>
    </Pop>
  );
}
