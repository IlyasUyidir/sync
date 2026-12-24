import { Fragment, useState, type ReactNode } from 'react';
import { Link } from 'react-router';
import { rpc } from '../../core/api/client';
import { formatAmount, formatDate, isZero, type IsoDate } from '../../core/format';
import type { At } from '../../core/journal/JournalScreen';
import { Field, Form, Mark, useRun } from '../../core/page/parts';
import { SECTIONS } from './names';
import type { Draft, Item, Page } from './types';

const PROOF = 'tva-proof';
const NOT: Record<string, string> = { no_evidence: 'No proof of payment', expired: 'Older than 12 months' };

export const InJournal = ({ row, date, children }: { row: string; date: IsoDate; children: ReactNode }) => <Link className="pg-link" to="/journal" state={{ row, date } satisfies At}>{children}</Link>;
export const DraftLink = ({ d, children }: { d: Draft; children: string }) => <InJournal row={d.entry_id === null ? `d${d.id}` : `e${d.entry_id}`} date={d.date}>{d.ref ?? children}</InJournal>;

const Entry = ({ i }: { i: Item }) => (i.entry_date ? <InJournal row={`e${i.entry_id}`} date={i.entry_date}>{i.ref}</InJournal> : i.ref);
const Paid = ({ i }: { i: Item }) => (i.payment_entry_id !== null && i.payment_date ? <InJournal row={`e${i.payment_entry_id}`} date={i.payment_date}>{i.payment_ref}</InJournal> : null);
const Marks = ({ i }: { i: Item }) => (i.status === 'counted' ? (i.late ? <Mark>From before</Mark> : null) : <Mark tone="warn">{NOT[i.status]}</Mark>);
const lost = (i: Item) => `${formatAmount(i.refused)} lost: cash above the limit`;

/** F6.67: one payment, down to its entry and what paid it. */
export function One({ i, page }: { i: Item; page: Page }) {
  const rate = page.sections.find((s) => s.section === i.section && s.code === i.code)?.label ?? i.code;
  return (
    <>
      <p className="pg-big">{formatAmount(i.tax)}</p>
      <dl className="pg-dl">
        <dt>{SECTIONS[i.section] ?? i.section}</dt><dd><Entry i={i} /> <Marks i={i} /></dd>
        {i.payment_entry_id === null ? null : <><dt>Paid by</dt><dd><Paid i={i} /></dd></>}
        <dt>On</dt><dd>{formatDate(i.date)}</dd>
        <dt>Base</dt><dd>{formatAmount(i.base)}</dd>
        <dt>Rate</dt><dd>{rate}</dd>
      </dl>
      {isZero(i.refused) ? null : <p className="pg-soft">{lost(i)}</p>}
    </>
  );
}

/** F6.67: each figure down to its entry (F6.43), and what is left out, with why. */
export function Items({ rows, more = 0, writes }: { rows: Item[]; more?: number; writes: boolean }) {
  const { busy, run, refused } = useRun([PROOF]);
  const [proving, setProving] = useState<string | null>(null);
  const [proof, setProof] = useState({ method: 'transfer', reference: '' });
  const key = (i: Item, n: number) => `${i.entry_id}-${i.payment_entry_id ?? ''}-${i.section}-${i.code}-${n}`;
  return (
    <>
      <div className="tv-rows"><table className="pg-t">
        <thead><tr><th scope="col">Date</th><th scope="col">Entry</th><th scope="col">Paid by</th><th scope="col">Section</th><th scope="col" className="r">Base</th><th scope="col" className="r">TVA</th></tr></thead>
        <tbody>{rows.map((i, n) => (
          <Fragment key={key(i, n)}>
            <tr className={i.status === 'counted' ? undefined : 'off'}>
              <td className="nw">{formatDate(i.date)}</td>
              <td><Entry i={i} /> <Marks i={i} />
                {i.status === 'no_evidence' && writes ? <button type="button" className="j-out" disabled={busy} onClick={() => { setProving(key(i, n)); }}>Give its proof</button> : null}<small>{i.party ?? i.label}</small></td>
              <td><Paid i={i} /></td>
              <td>{SECTIONS[i.section] ?? i.section}<small>{i.code}</small></td><td className="r">{formatAmount(i.base)}</td>
              <td className="r">{formatAmount(i.tax)}{isZero(i.refused) ? null : <small>{lost(i)}</small>}</td>
            </tr>
            {/* F6.19 */}
            {proving === key(i, n) ? (
              <tr className="on"><td colSpan={6}>
                <Form label="Proof of payment" submit="Record the proof" busy={busy} ready={proof.reference.trim() !== ''} refused={refused(PROOF)} onCancel={() => { setProving(null); }}
                  onSubmit={() => { run(PROOF, [() => rpc('inv', 'payment_evidence_add', { entry_id: i.payment_entry_id, method: proof.method, reference: proof.reference.trim() })], () => { setProving(null); }); }}>
                  <Field label="Paid by" value={proof.method} options={[['transfer', 'Transfer'], ['cheque', 'Cheque'], ['card', 'Card'], ['bill', 'Bill (effet)']].map(([value = '', label = '']) => ({ value, label }))} onChange={(method) => { setProof({ ...proof, method }); }} />
                  <Field label="Its number" value={proof.reference} autoFocus onChange={(reference) => { setProof({ ...proof, reference }); }} />
                </Form>
              </td></tr>
            ) : null}
          </Fragment>
        ))}</tbody>
      </table></div>
      {more ? <p className="pg-soft">{`${more} more: the file holds the deductions in full.`}</p> : null}
    </>
  );
}
