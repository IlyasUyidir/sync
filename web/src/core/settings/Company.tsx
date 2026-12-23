import { useState } from 'react';
import { rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import type { Company as Card_ } from '../export/exportFile';
import { formatAmount, formatDate, type Amount, type IsoDate } from '../format';
import { asRead } from '../journal/DraftEditor';
import { amountArg, dateArg } from '../journal/JournalList';
import { Card, changedIn, Field, Form, Mark, rebased, useRun } from '../page/parts';
import { History } from './SettingsScreen';

export type Rate = { rate: string; valid_from: IsoDate; label: string };
export type TemplateLine = { side: 'D' | 'C'; account_source: 'fixed' | 'journal' | 'param'; account_no: string | null; account_param: string | null; allowed_prefix: string | null; amount_kind: 'ht' | 'tva' | 'ttc' | 'amount'; with_party: boolean };
/** F1.30: core.settings(). */
export type Core = {
  as_of: IsoDate; company: Card_; missing: string[]; years: { id: number; label: string; starts_on: IsoDate; ends_on: IsoDate; status: string }[];
  journals: { code: string; label: string; kind: string; account_no: string | null; active: boolean; system: boolean }[];
  codes: { code: string; label: string; treatment: string; active: boolean; rates: Rate[] }[];
  templates: { code: string; version: number; label: string; journal: string; active: boolean; lines: TemplateLine[] }[];
};
export function useCore(): Core | undefined {
  const now = useRpc<Core>('core', 'settings');
  const [last, setLast] = useState(now);
  if (now && now !== last) setLast(now);
  return now ?? last;
}

type Key = Exclude<keyof Card_, 'capital'>;
const FIELDS: [Key, string, 's' | 'm' | 'w'][] = [['name', 'Name', 'w'], ['legal_form', 'Legal form', 's'], ['address', 'Address', 'w'], ['city', 'City', 's'], ['ice', 'ICE', 'm'], ['if_number', 'IF', 's'], ['rc_number', 'RC', 's'],
  ['tp_number', 'TP', 's'], ['cnss_number', 'CNSS', 's'], ['phone', 'Phone', 's'], ['email', 'Email', 'w']];
const typedOf = (c: Card_) => ({ ...Object.fromEntries(FIELDS.map(([k]) => [k, c[k] ?? ''])) as Record<Key, string>, capital: c.capital === null ? '' : formatAmount(c.capital as unknown as Amount) });
const SAVE = 'company-save';
const YEAR = 'year-open';

/** F1.15, C5: who the company is, as its invoices say; and its first year. */
export function Company() {
  const core = useCore();
  return core ? <div className="pg pg-two"><Profile core={core} /><div className="pg-side"><Years core={core} /><History types={['company']} /></div></div> : null;
}

function Profile({ core }: { core: Core }) {
  const { busy, run, refused } = useRun([SAVE]);
  const [t, setT] = useState(() => typedOf(core.company));
  const [read, setRead] = useState(core.company);
  if (core.company !== read) { setRead(core.company); setT(rebased(t, typedOf(read), typedOf(core.company))); }
  const clean = { ...Object.fromEntries(Object.entries(t).map(([k, v]) => [k, v.trim()])) as typeof t, ice: t.ice.replace(/\s/g, '') };
  const changed = changedIn(clean, typedOf(core.company));
  const capital = amountArg(t.capital);
  return (
    <Card label="Company" title="Company" side={core.missing.length ? <Mark tone="warn">{`Missing to invoice: ${core.missing.join(', ')}`}</Mark> : <Mark tone="good">Ready to invoice</Mark>}>
      <Form label="Company" submit="Save the changes" busy={busy} ready={t.name.trim() !== '' && capital !== undefined && changed.length > 0} refused={refused(SAVE)}
        onSubmit={() => { run(SAVE, [() => rpc('core', 'company_update', { fields: Object.fromEntries(changed.map((k) => [k, k === 'capital' ? capital : clean[k] || null])) })]); }}>
        {FIELDS.map(([k, label, size]) => <Field key={k} label={label} size={size} value={t[k]} onChange={(v) => { setT((x) => ({ ...x, [k]: v })); }} />)}
        <Field label="Capital" size="s" numeric value={t.capital} invalid={capital === undefined} onChange={(v) => { setT((x) => ({ ...x, capital: v })); }} onBlur={() => { setT((x) => ({ ...x, capital: asRead(x.capital) })); }} />
      </Form>
      <p className="pg-soft">Invoices already sent keep what they said.</p>
    </Card>
  );
}

function Years({ core }: { core: Core }) {
  const { busy, run, refused } = useRun([YEAR]);
  const y = core.as_of.slice(0, 4);
  const [t, setT] = useState({ label: y, from: `01/01/${y}`, to: `31/12/${y}` });
  const [from, to] = [dateArg(t.from), dateArg(t.to)];
  return (
    <Card label="Fiscal years" title="Fiscal years">
      {core.years.length ? <table className="pg-t"><tbody>{core.years.map((x) => <tr key={x.id}><td>{x.label}</td><td>{`${formatDate(x.starts_on)} to ${formatDate(x.ends_on)}`}</td><td className="r"><Mark tone={x.status === 'open' ? 'good' : 'plain'}>{x.status === 'open' ? 'Open' : 'Closed'}</Mark></td></tr>)}</tbody></table> : (
        // C5.13
        <Form label="First year" submit="Open the first year" busy={busy} ready={t.label.trim() !== '' && typeof from === 'string' && typeof to === 'string'} refused={refused(YEAR)}
          onSubmit={() => { run(YEAR, [() => rpc('core', 'fiscal_year_open', { label: t.label.trim(), starts_on: from, ends_on: to })]); }}>
          <Field label="Name" size="s" value={t.label} onChange={(label) => { setT({ ...t, label }); }} />
          <Field label="From" size="s" value={t.from} invalid={typeof from !== 'string'} onChange={(v) => { setT({ ...t, from: v }); }} />
          <Field label="To" size="s" value={t.to} invalid={typeof to !== 'string'} onChange={(v) => { setT({ ...t, to: v }); }} />
        </Form>
      )}
      <p className="pg-soft">{core.years.length ? 'The next year opens when this one closes.' : 'The later ones open when the one before closes.'}</p>
    </Card>
  );
}
