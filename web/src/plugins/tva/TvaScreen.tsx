import { Fragment, useState, type ReactNode } from 'react';
import { Link } from 'react-router';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { ExportButtons } from '../../core/export/ExportButtons';
import { formatAmount, formatDate, isZero, monthName, monthYear, plural, type Amount, type IsoDate } from '../../core/format';
import { Header } from '../../core/header/Header';
import { dateArg } from '../../core/journal/JournalList';
import type { At } from '../../core/journal/JournalScreen';
import { Refusal } from '../../core/Pages';
import { Card, Field, Form, Mark, useRun } from '../../core/page/parts';
import type { Session } from '../../core/session/session';
import { returnFile } from './files';
import { SECTIONS } from './names';
import type { Item, Page, Status } from './types';
import './tva.css';

const WORDS: Record<Status, string> = { running: 'Not over yet', to_prepare: 'To prepare', preparing: 'Prepared', submitted: 'Waits for a stamp', validated: 'To file', filed: 'To pay', paid: 'Paid' };
const PREPARE = 'tva-prepare';
const REFRESH = 'tva-refresh';
const SUBMIT = 'tva-submit';
const WITHDRAW = 'tva-withdraw';
const APPROVE = 'tva-approve';
const FILE = 'tva-file';
const PAY = 'tva-pay';
const NONDED = 'tva-nonded';
const PROOF = 'tva-proof';
const ALL = [PREPARE, REFRESH, SUBMIT, WITHDRAW, APPROVE, FILE, PAY, NONDED];

/** May, or May to June for a quarter. */
const nameOf = (p: { period_from: IsoDate; period_to: IsoDate }) => (p.period_from.slice(0, 7) === p.period_to.slice(0, 7) ? monthName(p.period_from) : `${monthName(p.period_from)} to ${monthName(p.period_to)}`);
const InJournal = ({ row, date, children }: { row: string; date: IsoDate; children: ReactNode }) => <Link className="pg-link" to="/journal" state={{ row, date } satisfies At}>{children}</Link>;

/** F6.65: the periods of TVA, one return, and what it still waits for. */
export function TvaScreen({ session }: { session: Session }) {
  const [period, setPeriod] = useState<IsoDate | null>(null);
  const answer = useRpc<Page>('tva', 'screen', { period });
  const [last, setLast] = useState(answer);
  if (answer && answer !== last) setLast(answer);
  const page = answer ?? last;
  if (!page) return <Header title="TVA" headline="" period={monthYear(session.today)} />;
  const name = nameOf(page);
  const left = page.days_left;
  const waiting = page.filed_on === null || (!isZero(page.due) && page.paid_on === null);
  return (
    <>
      <Header title="TVA" headline={!waiting ? `${name} is done` : left < 0 ? `${name} is ${plural(-left, 'day', 'days')} late` : left === 0 ? `${name} is due today` : `${name} is due in ${plural(left, 'day', 'days')}`} period={monthYear(page.period_from)}
        periods={{ options: page.periods.map((p) => ({ value: p.period_from, label: `${nameOf(p)}, ${WORDS[p.status].toLowerCase()}` })), value: page.period_from, onPick: (p) => { setPeriod(p as IsoDate); } }} />
      <div className="pg-bar"><p className="pg-soft tv-how">{`${page.regime === 'debits' ? 'Counted when invoiced (débits)' : 'Counted when paid (encaissements)'}, ${page.periodicity}`}</p><ExportButtons files={returnFile(page, name)} /></div>
      <div className="pg">
        <div className="pg-two">
          <Figures page={page} name={name} />
          <Steps key={`${page.period_from}${page.status}`} page={page} name={name} session={session} />
        </div>
        <Sources page={page} writes={session.role === 'accountant'} />
      </div>
    </>
  );
}

function Figures({ page, name }: { page: Page; name: string }) {
  const row = (label: string, a: Amount, less = false) => <tr><td>{label}</td><td className="r">{less && !isZero(a) ? `−${formatAmount(a)}` : formatAmount(a)}</td></tr>;
  const credit = !isZero(page.new_credit);
  return (
    <Card label={`TVA of ${name}`} title={`TVA of ${name}`} side={page.id === null ? <Mark>So far</Mark> : page.validated ? <Mark tone="good">Stamped</Mark> : <Mark>Not stamped</Mark>}>
      <table className="pg-t"><tbody>
        {row('Collected on sales', page.collected)}{row('Paid on goods and services', page.deductible_goods, true)}{row('Paid on assets', page.deductible_assets, true)}
        {isZero(page.credit_in) ? null : row('Credit carried in', page.credit_in, true)}
      </tbody></table>
      <div className="tv-due"><span>{credit ? 'Credit for the next return' : 'TVA due'}</span><b className="pg-big">{formatAmount(credit ? page.new_credit : page.due)}</b></div>
      {page.sections.length ? (
        <div className="pg-scroll"><table className="pg-t">
          <thead><tr><th scope="col">Section</th><th scope="col">Rate</th><th scope="col" className="r">Base</th><th scope="col" className="r">TVA</th></tr></thead>
          <tbody>{page.sections.map((s) => (
            <tr key={s.section + s.code}><td>{SECTIONS[s.section] ?? s.section}</td><td>{s.label}</td><td className="r">{formatAmount(s.base)}</td><td className="r">{formatAmount(s.tax)}{isZero(s.refused) ? null : <small>{`${formatAmount(s.refused)} not deductible`}</small>}</td></tr>
          ))}</tbody>
        </table></div>
      ) : <p className="pg-soft">Nothing bought or sold with TVA in this period.</p>}
    </Card>
  );
}

function Step({ n, title, done, children }: { n: number; title: string; done: boolean; children?: ReactNode }) {
  return <li className={done ? 'tv-step done' : 'tv-step'}><span className="tv-n" role="img" aria-label={done ? 'Done' : 'To do'}>{n}</span><div><b>{title}</b>{children}</div></li>;
}

/** F6.66: prepare, stamp, file, pay: each with who does it, and the button of the one who can now. */
function Steps({ page, name, session }: { page: Page; name: string; session: Session }) {
  const { busy, run, refused } = useRun(ALL);
  const [filed, setFiled] = useState(formatDate(page.as_of));
  const [receipt, setReceipt] = useState('');
  const [journal, setJournal] = useState(page.journals[0]?.code ?? '');
  const [account, setAccount] = useState('');
  const writes = session.role === 'accountant';
  const { settlement: s, payment, id } = page;
  const why = (a: string) => { const r = refused(a); return r ? <Refusal sentence={r.sentence} code={r.code} /> : null; };
  const go = (action: string, label: string, call: () => Promise<unknown>, main = true) => <button type="button" className={main ? 'j-outv' : 'j-out'} disabled={busy} onClick={() => { run(action, [call]); }}>{label}</button>;
  const on = dateArg(filed);
  const nil = isZero(page.due);
  // F6.34
  const mine = s?.mine === true && writes;
  return (
    <Card label="What is next" title="What is next">
      <ol className="tv-steps">
        <Step n={1} title="Prepare" done={id !== null && (page.validated || s !== null)}>
          {id !== null && (page.validated || s !== null) ? (s ? <p className="pg-soft">{`By ${s.maker ?? 'the system'}. `}<InJournal row={s.entry_id === null ? `d${s.id}` : `e${s.entry_id}`} date={s.date}>{s.ref ?? 'Its entry'}</InJournal></p> : <p className="pg-soft">Nothing to pay or carry: no entry.</p>)
            : page.status === 'running' ? <p className="pg-soft">{`Once ${name} is over.`}</p>
              : page.waits_for ? <p className="pg-soft">{`${monthName(page.waits_for)} comes first.`}</p>
                : writes ? <div className="pg-acts left">{go(PREPARE, `Prepare ${name}`, () => rpc('tva', 'prepare', { period_from: page.period_from, period_to: page.period_to }))}</div> : <p className="pg-soft">The accountant prepares it.</p>}
          {why(PREPARE)}
        </Step>
        <Step n={2} title="Stamp" done={page.validated}>
          {page.validated || !s ? null : s.status === 'submitted' ? (
            session.role === 'finance_manager' ? <div className="pg-acts left">{go(APPROVE, 'Validate the return', () => rpc('core', 'draft_approve', { id: s.id, version: s.version }))}</div>
              : <><p className="pg-soft">The finance manager validates it.</p>{mine ? <div className="pg-acts left">{go(WITHDRAW, 'Take it back', () => rpc('core', 'draft_withdraw', { id: s.id }), false)}</div> : null}</>
          ) : (
            <>
              {s.status === 'rejected' ? <p>{`Sent back: ${s.reason ?? ''}`}</p> : null}
              {mine ? <div className="pg-acts left">{go(SUBMIT, 'Submit it', () => rpc('core', 'draft_submit', { id: s.id }))}{go(REFRESH, 'Refresh the figures', () => rpc('tva', 'refresh', { return_id: id }), false)}</div> : <p className="pg-soft">{`${s.maker ?? 'Its maker'} submits it.`}</p>}
            </>
          )}
          {why(SUBMIT)}{why(REFRESH)}{why(APPROVE)}{why(WITHDRAW)}
        </Step>
        <Step n={3} title="File on SIMPL" done={page.filed_on !== null}>
          {page.filed_on ? <p className="pg-soft">{`On ${formatDate(page.filed_on)}, receipt ${page.receipt ?? ''}`}</p> : !page.validated ? <p className="pg-soft">{`By ${formatDate(page.deadline)}`}</p> : writes ? (
            <Form label="Record the filing" submit="Record the filing" busy={busy} ready={typeof on === 'string' && receipt.trim() !== ''} refused={refused(FILE)}
              onSubmit={() => { run(FILE, [() => rpc('tva', 'record_filing', { return_id: id, filed_on: on, receipt_ref: receipt.trim() })]); }}>
              <Field label="Filed on" size="s" value={filed} placeholder="dd/mm/yyyy" invalid={typeof on !== 'string'} onChange={setFiled} />
              <Field label="Receipt number" value={receipt} onChange={setReceipt} />
            </Form>
          ) : <p className="pg-soft">{`By ${formatDate(page.deadline)}. The accountant records the receipt.`}</p>}
        </Step>
        <Step n={4} title="Pay" done={page.paid_on !== null || (page.validated && nil)}>
          {page.paid_on ? <p className="pg-soft">{`On ${formatDate(page.paid_on)}`}{payment?.entry_id ? <>, <InJournal row={`e${payment.entry_id}`} date={payment.date}>{payment.ref}</InJournal></> : null}</p>
            : nil ? (page.validated ? <p className="pg-soft">Nothing to pay.</p> : null)
              : payment ? <p className="pg-soft"><InJournal row={payment.entry_id === null ? `d${payment.id}` : `e${payment.entry_id}`} date={payment.date}>{payment.ref ?? 'Its payment'}</InJournal>{payment.status === 'submitted' ? ' waits for a stamp' : payment.status === 'posted' ? '' : ' waits to be submitted'}</p>
                : page.filed_on && writes ? (
                  <Form label="Record the payment" submit={`Pay ${formatAmount(page.due)}`} busy={busy} ready={journal !== ''} refused={refused(PAY)} onSubmit={() => { run(PAY, [() => rpc('tva', 'payment_draft', { return_id: id, journal })]); }}>
                    <Field label="From" value={journal} options={page.journals.map((j) => ({ value: j.code, label: j.label }))} onChange={setJournal} />
                  </Form>
                ) : <p className="pg-soft">Once it is filed.</p>}
        </Step>
      </ol>
      {/* F6.18, F6.56 */}
      {page.validated && !isZero(page.refused) ? (
        <div className="tv-lost"><h3>{`${formatAmount(page.refused)} can't be deducted`}</h3>
          {page.nonded ? <p className="pg-soft"><InJournal row={page.nonded.entry_id === null ? `d${page.nonded.id}` : `e${page.nonded.entry_id}`} date={page.nonded.date}>{page.nonded.ref ?? 'Its entry'}</InJournal> moves it to a cost.</p>
            : writes ? (
              <Form label="Move it to a cost" submit="Make the entry" busy={busy} ready={/^6\d{3,}$/.test(account.trim())} refused={refused(NONDED)} onSubmit={() => { run(NONDED, [() => rpc('tva', 'nonded_draft', { return_id: id, account_no: account.trim() })]); }}>
                <Field label="Expense account" size="s" value={account} placeholder="6…" numeric onChange={setAccount} />
              </Form>
            ) : <p className="pg-soft">Paid in cash above the limit: the accountant moves it to a cost.</p>}
        </div>
      ) : null}
    </Card>
  );
}

const NOT: Record<string, string> = { no_evidence: 'No proof of payment', expired: 'Older than 12 months' };

/** F6.67: each figure down to its entry (F6.43), what is left out first, with why. */
function Sources({ page, writes }: { page: Page; writes: boolean }) {
  const { busy, run, refused } = useRun([PROOF]);
  const [proving, setProving] = useState<string | null>(null);
  const [proof, setProof] = useState({ method: 'transfer', reference: '' });
  const [section, setSection] = useState('');
  const used = [...new Set(page.items.map((i) => i.section))];
  const rows = page.items.filter((i) => section === '' || i.section === section);
  const key = (i: Item, n: number) => `${i.entry_id}-${i.payment_entry_id ?? ''}-${i.section}-${i.code}-${n}`;
  return (
    <Card label="Where it comes from" title="Where it comes from" side={used.length > 1 ? <Field label="Show" value={section} options={[{ value: '', label: 'Every section' }, ...used.map((value) => ({ value, label: SECTIONS[value] ?? value }))]} onChange={setSection} /> : undefined}>
      {page.unmatched.length ? (
        <div className="tv-open"><p><b>{`${plural(page.unmatched.length, 'payment is', 'payments are')} matched to no invoice, so not counted`}</b></p>
          <ul>{page.unmatched.map((u) => <li key={u.line_id}>{`${formatDate(u.date)} ${u.party}, ${formatAmount(u.open_amount)} (${u.ref})`}</li>)}</ul></div>
      ) : null}
      {rows.length ? (
        <div className="pg-scroll"><table className="pg-t">
          <thead><tr><th scope="col">Date</th><th scope="col">Entry</th><th scope="col">Paid by</th><th scope="col">Section</th><th scope="col" className="r">Base</th><th scope="col" className="r">TVA</th></tr></thead>
          <tbody>{rows.map((i, n) => (
            <Fragment key={key(i, n)}>
            <tr className={i.status === 'counted' ? undefined : 'off'}>
              <td className="nw">{formatDate(i.date)}</td>
              <td>{i.entry_date ? <InJournal row={`e${i.entry_id}`} date={i.entry_date}>{i.ref}</InJournal> : i.ref} {i.status === 'counted' ? (i.late ? <Mark>From before</Mark> : null) : <Mark tone="warn">{NOT[i.status]}</Mark>}
                {i.status === 'no_evidence' && writes ? <button type="button" className="j-out" disabled={busy} onClick={() => { setProving(key(i, n)); }}>Give its proof</button> : null}<small>{i.party ?? i.label}</small></td>
              <td>{i.payment_entry_id !== null && i.payment_date ? <InJournal row={`e${i.payment_entry_id}`} date={i.payment_date}>{i.payment_ref}</InJournal> : null}</td>
              <td>{SECTIONS[i.section] ?? i.section}<small>{i.code}</small></td><td className="r">{formatAmount(i.base)}</td>
              <td className="r">{formatAmount(i.tax)}{isZero(i.refused) ? null : <small>{`${formatAmount(i.refused)} lost: cash above the limit`}</small>}</td>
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
      ) : <p className="pg-soft">Nothing yet.</p>}
      {page.items_more ? <p className="pg-soft">{`${page.items_more} more: the file holds the deductions in full.`}</p> : null}
    </Card>
  );
}
