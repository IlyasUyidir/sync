import { useState, type ReactNode } from 'react';
import { rpc } from '../api/client';
import { formatAmount, formatDate, type Amount, type IsoDate } from '../format';
import { asRead } from '../journal/DraftEditor';
import { amountArg, dateArg } from '../journal/JournalList';
import { changedIn, Field, Form, rebased, useRun } from '../page/parts';
import { useCore, useUse, type Core, type Use } from './core';
import { Line } from '../page/stage';
import { ChangeList, Save, useHeadline, Why } from './frame';
import { tr } from '../lang';

type Of = Core['company'];
type Key = Exclude<keyof Of, 'capital'>;
const KEYS: Key[] = ['name', 'legal_form', 'address', 'city', 'ice', 'if_number', 'rc_number', 'tp_number', 'cnss_number', 'phone', 'email'];
const typedOf = (c: Of) => ({ ...Object.fromEntries(KEYS.map((k) => [k, c[k] ?? ''])) as Record<Key, string>, capital: c.capital === null ? '' : formatAmount(c.capital as unknown as Amount) });
const SAVE = 'company-save';
const YEAR = 'year-open';

/** F1.15, C5: who the company is, on the paper its customers get; its year, and who filled it in. `sample`: the last invoice, under the head. */
export function Company({ sample }: { sample: ReactNode }) {
  const core = useCore();
  const use = useUse();
  useHeadline(core ? (core.missing.length ? tr`Missing to invoice: ${core.missing.join(', ')}` : tr('Ready to invoice')) : '');
  return core && use ? (
    <div className="st-company">
      <Head core={core} sample={sample} />
      <div className="st-beside"><Years core={core} months={use.months} /><section className="st-card st-last" aria-label={tr('Changes')}><ChangeList types={['company']} alone /></section></div>
    </div>
  ) : null;
}

function Head({ core, sample }: { core: Core; sample: ReactNode }) {
  const { busy, run, refused } = useRun([SAVE]);
  const [t, setT] = useState(() => typedOf(core.company));
  const [read, setRead] = useState(core.company);
  if (core.company !== read) { setRead(core.company); setT(rebased(t, typedOf(read), typedOf(core.company))); }
  const clean = { ...Object.fromEntries(Object.entries(t).map(([k, v]) => [k, v.trim()])) as typeof t, ice: t.ice.replace(/\s/g, '') };
  const changed = changedIn(clean, typedOf(core.company));
  const capital = amountArg(t.capital);
  const line = (k: Key, label: string, look = '') => <Line label={label} look={look} value={t[k]} invalid={core.missing.includes(label) && t[k].trim() === ''} onChange={(v) => { setT((x) => ({ ...x, [k]: v })); }} />;
  return (
    <form id="company" className="st-paper" aria-label={tr('Company')} onSubmit={(e) => {
      e.preventDefault();
      if (!busy) run(SAVE, [() => rpc('core', 'company_update', { fields: Object.fromEntries(changed.map((k) => [k, k === 'capital' ? capital : clean[k] || null])) })]);
    }}>
      <Save form="company" busy={busy} ready={t.name.trim() !== '' && capital !== undefined && changed.length > 0}>{tr('Save the changes')}</Save>
      <Why refused={refused(SAVE)} />
      <div className="st-head">
        <div className="st-id">
          {line('name', tr('Name'), 'giant')}
          <div className="st-place"><Line label={tr('Address')} value={t.address} invalid={core.missing.includes('address') && t.address.trim() === ''} onChange={(address) => { setT((x) => ({ ...x, address })); }} />{line('city', tr('City'))}{line('legal_form', tr('Legal form'))}</div>
        </div>
        <div className="st-reach">{line('phone', tr('Phone'))}{line('email', tr('Email'), 'small')}</div>
      </div>
      {sample}
      <div className="st-foot">
        {line('ice', 'ICE')}{line('if_number', 'IF')}{line('rc_number', 'RC')}{line('tp_number', 'TP')}{line('cnss_number', 'CNSS')}
        <Line label={tr('Capital')} numeric value={t.capital} invalid={capital === undefined} onChange={(v) => { setT((x) => ({ ...x, capital: v })); }} onBlur={() => { setT((x) => ({ ...x, capital: asRead(x.capital) })); }} />
      </div>
    </form>
  );
}

const day = (d: IsoDate) => formatDate(d).slice(0, 5);

function Years({ core, months }: { core: Core; months: Use['months'] }) {
  const { busy, run, refused } = useRun([YEAR]);
  const y = core.as_of.slice(0, 4);
  const [t, setT] = useState({ label: y, from: `01/01/${y}`, to: `31/12/${y}` });
  const [from, to] = [dateArg(t.from), dateArg(t.to)];
  const year = core.years.find((x) => x.status === 'open') ?? core.years.at(-1);
  const mine = months.filter((m) => m.year_id === year?.id);
  // the month to close: the oldest one open, once it is over
  const next = mine.find((m) => m.status === 'open' && m.starts_on.slice(0, 7) < core.as_of.slice(0, 7));
  const others = core.years.filter((x) => x !== year);
  return (
    <section className="st-card st-year" aria-label={tr('Fiscal year')}>
      {year ? (
        <>
          <div className="st-year-head"><h2>{year.label}</h2><b>{year.status === 'open' ? tr('Open#year') : tr('Closed#year')}</b></div>
          <div className="st-months" role="img" aria-label={tr`${mine.filter((m) => m.status !== 'open').length} of ${mine.length} months closed`}>{mine.map((m) => <i key={m.starts_on} className={m.status !== 'open' ? 'done' : m === next ? 'now' : undefined}></i>)}</div>
          <div className="st-year-foot"><span>{day(year.starts_on)}</span>{others.length ? <span>{others.map((x) => `${x.label} ${x.status === 'open' ? tr('open#year') : tr('closed#year')}`).join(', ')}</span> : null}<span>{day(year.ends_on)}</span></div>
        </>
      ) : (
        // C5.13
        <Form label={tr('First year')} submit={tr('Open the first year')} busy={busy} ready={t.label.trim() !== '' && typeof from === 'string' && typeof to === 'string'} refused={refused(YEAR)}
          onSubmit={() => { run(YEAR, [() => rpc('core', 'fiscal_year_open', { label: t.label.trim(), starts_on: from, ends_on: to })]); }}>
          <Field label={tr('Name')} size="s" value={t.label} onChange={(label) => { setT({ ...t, label }); }} />
          <Field label={tr('From')} size="s" value={t.from} invalid={typeof from !== 'string'} onChange={(v) => { setT({ ...t, from: v }); }} />
          <Field label={tr('To')} size="s" value={t.to} invalid={typeof to !== 'string'} onChange={(v) => { setT({ ...t, to: v }); }} />
        </Form>
      )}
    </section>
  );
}
