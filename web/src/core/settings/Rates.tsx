import { useState } from 'react';
import { rpc } from '../api/client';
import { formatDate } from '../format';
import { dateArg } from '../journal/JournalList';
import { Card, Field, Form, useRun } from '../page/parts';
import { useCore } from './Company';

const ADD = 'rate-add';
/** 20 or 12,5, as 0.2000 or 0.1250: a rate, moved as text. */
export function rateArg(typed: string): string | undefined {
  const [, whole = '', part = ''] = /^(\d{1,2})(?:[.,](\d{1,2}))?$/.exec(typed.trim()) ?? [];
  return whole === '' ? undefined : `0.${whole.padStart(2, '0')}${part.padEnd(2, '0')}`;
}

/** F1.15, C6.7 to C6.10: the TVA codes with the rate each has now and had before; the date of the document picks it. */
export function Rates() {
  const core = useCore();
  const { busy, run, refused } = useRun([ADD]);
  const [t, setT] = useState({ code: 'T20', rate: '', from: '', label: '' });
  if (!core) return null;
  const from = dateArg(t.from);
  const rate = rateArg(t.rate);
  return (
    <Card label="TVA rates" title="TVA rates">
      <table className="pg-t"><thead><tr><th scope="col">Code</th><th scope="col" className="r">Rate now</th><th scope="col">Its rates</th></tr></thead>
        <tbody>{core.codes.map((c) => (
          <tr key={c.code} className={c.active ? undefined : 'off'}><td>{c.label}<small className="pg-mono">{c.code}</small></td><td className="r">{`${(c.rates.find((r) => r.valid_from <= core.as_of)?.rate ?? '').replace('.', ',')} %`}</td>
            <td className="pg-soft">{c.rates.length > 1 || c.rates.some((r) => r.valid_from > core.as_of) ? c.rates.map((r) => `${r.rate.replace('.', ',')} % from ${formatDate(r.valid_from)}`).join(', ') : null}</td></tr>
        ))}</tbody></table>
      <Form label="New rate" submit="Add the rate" busy={busy} ready={rate !== undefined && typeof from === 'string' && t.label.trim() !== ''} refused={refused(ADD)}
        onSubmit={() => { run(ADD, [() => rpc('core', 'tva_rate_add', { code: t.code, rate, valid_from: from, label: t.label.trim() })], () => { setT({ ...t, rate: '', from: '', label: '' }); }); }}>
        <Field label="Code" value={t.code} options={core.codes.filter((c) => c.treatment === 'taxable').map((c) => ({ value: c.code, label: c.label }))} onChange={(code) => { setT({ ...t, code }); }} />
        <Field label="Rate (%)" size="s" numeric value={t.rate} invalid={t.rate !== '' && rate === undefined} onChange={(v) => { setT({ ...t, rate: v }); }} />
        <Field label="From" size="s" placeholder="dd/mm/yyyy" value={t.from} invalid={from === undefined} onChange={(v) => { setT({ ...t, from: v }); }} />
        <Field label="Why" value={t.label} placeholder="LF 2026" onChange={(label) => { setT({ ...t, label }); }} />
      </Form>
    </Card>
  );
}
