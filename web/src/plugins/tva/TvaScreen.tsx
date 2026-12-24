import { useState } from 'react';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { ExportButtons } from '../../core/export/ExportButtons';
import { formatAmount, formatDate, isZero, monthYear, plural, type IsoDate } from '../../core/format';
import { Header, Pair } from '../../core/header/Header';
import { EqualsIcon, NotEqualsIcon } from '../../core/icons';
import { dateArg } from '../../core/journal/JournalList';
import { Refusal } from '../../core/Pages';
import { Field, Form, useRun } from '../../core/page/parts';
import type { Session } from '../../core/session/session';
import { counted, isSide, type Side, type Step } from './geometry';
import { Climb, settled } from './Climb';
import { notYet, returnFile } from './files';
import { DraftLink, Items, One } from './Items';
import { Pop } from './Pop';
import { nameOf, now, people, stages, taken, type Act } from './steps';
import type { Page, Period, Signers } from './types';
import { Year } from './Year';
import './tva.css';

const WORDS: Record<Period['status'], string> = { running: 'Not over yet', to_prepare: 'To prepare', preparing: 'Prepared', submitted: 'Waits for a stamp', validated: 'To file', filed: 'To pay', paid: 'Paid' };
const DO = 'tva-step';
const FILE = 'tva-file';
const PAY = 'tva-pay';
const NONDED = 'tva-nonded';

type Tab = Side | 'all' | 'rate';
/** What is open over the climb: a form of the violet button, a step or its rows, a step the State took, what is left out. */
type Open = { on: 'file' | 'pay' | 'all' | 'out' | 'unmatched' | 'lost' } | { on: 'step'; step: Step } | { on: 'stage'; n: number };

/** F6.65: the periods of TVA, one return, and what it still waits for. */
export function TvaScreen({ session }: { session: Session }) {
  const [period, setPeriod] = useState<IsoDate | null>(null);
  const [picked, setPicked] = useState(false);
  const answer = useRpc<Page>('tva', 'screen', { period });
  const signed = useRpc<Signers>('tva', 'signers', { period });
  // the return on the screen stays until the next one is read whole
  const [last, setLast] = useState<{ page: Page; signers: Signers } | null>(null);
  if (answer && signed && (answer !== last?.page || signed !== last.signers)) setLast({ page: answer, signers: signed });
  const shown = answer && signed ? { page: answer, signers: signed } : last;
  if (!shown) return <Header title="TVA" headline="" period={monthYear(session.today)} />;
  return <Return key={shown.page.period_from} page={shown.page} signers={shown.signers} session={session} picked={picked}
    onPick={(from) => { setPicked(true); setPeriod(from); }} onAct={() => { setPeriod(shown.page.period_from); }} />;
}

function Return({ page, signers, session, picked, onPick, onAct }: { page: Page; signers: Signers; session: Session; picked: boolean; onPick: (period: IsoDate) => void; onAct: () => void }) {
  const [tab, setTab] = useState<Tab>('all');
  const [open, setOpen] = useState<Open | null>(null);
  const { busy, run: start, refused } = useRun([DO, FILE, PAY, NONDED]);
  // the return acted on stays in view: once paid, the next one due would take its place
  const run: typeof start = (...what) => { start(...what); onAct(); };
  const name = nameOf(page);
  const left = page.days_left;
  const synced = taken(page).every(Boolean);
  const credit = !isZero(page.new_credit);
  const waits = now(page, session.role, people(signers));
  const items = counted(page);
  const out = page.items.filter((i) => i.status !== 'counted');
  const writes = session.role === 'accountant';
  const close = () => { setOpen(null); };
  const { settlement: s, payment: p, id } = page;
  const calls: Record<Act, () => Promise<unknown>> = {
    prepare: () => rpc('tva', 'prepare', { period_from: page.period_from, period_to: page.period_to }),
    refresh: () => rpc('tva', 'refresh', { return_id: id }),
    submit: () => rpc('core', 'draft_submit', { id: s?.id }),
    withdraw: () => rpc('core', 'draft_withdraw', { id: s?.id }),
    approve: () => rpc('core', 'draft_approve', { id: s?.id, version: s?.version }),
    'pay-submit': () => rpc('core', 'draft_submit', { id: p?.id }),
    'pay-approve': () => rpc('core', 'draft_approve', { id: p?.id, version: p?.version }),
  };
  const next = () => {
    if (!waits.next || 'wait' in waits.next) return;
    if ('ask' in waits.next) setOpen({ on: waits.next.ask });
    else run(DO, [calls[waits.next.act]]);
  };
  const why = refused(DO);
  const mark = <span className={synced ? 'pair-mark' : 'pair-mark differs'} role="img" aria-label={synced ? 'In sync' : 'Not in sync'}>{synced ? <EqualsIcon size={20} stroke="2.4" /> : <NotEqualsIcon size={20} />}</span>;
  const tabs: { value: Tab; label: string }[] = [
    { value: 'all', label: `All ${items.length + page.items_more}` }, { value: 'collected', label: `Collected ${items.filter((i) => isSide(i, 'collected')).length}` },
    { value: 'deducted', label: `Deducted ${items.filter((i) => isSide(i, 'deducted')).length}` }, { value: 'rate', label: 'By rate' }];
  const listed = tab === 'collected' || tab === 'deducted' ? items.filter((i) => isSide(i, tab)) : items;
  return (
    <>
      <Header title="TVA" headline={synced ? `${name} is done` : left < 0 ? `${name} is ${plural(-left, 'day', 'days')} late` : left === 0 ? `${name} is due today` : `${name} is due in ${plural(left, 'day', 'days')}`} period={monthYear(page.period_from)}
        periods={{ options: page.periods.map((x) => ({ value: x.period_from, label: `${nameOf(x)}, ${WORDS[x.status].toLowerCase()}` })), value: page.period_from, onPick: (x) => { onPick(x as IsoDate); } }}
        figures={<div className="tv-pair"><Pair left={{ value: formatAmount(credit ? page.new_credit : page.due), label: credit ? 'Your credit' : page.status === 'running' ? 'So far' : 'You owe' }} right={{ value: formatAmount(settled(page, synced)), label: credit ? 'Carried' : 'Paid' }} mark={mark} /></div>} />
      <div className="tv-bar">
        <div className="tv-tabs" role="group" aria-label="What the climb shows">{tabs.map((t) => <button key={t.value} type="button" aria-pressed={tab === t.value} onClick={() => { setTab(t.value); }}>{t.label}</button>)}</div>
        {page.unmatched.length ? <button type="button" className="tv-flag" data-pops onClick={() => { setOpen({ on: 'unmatched' }); }}>{`${page.unmatched.length} not matched`}</button> : null}
        {out.length ? <button type="button" className="tv-flag" data-pops onClick={() => { setOpen({ on: 'out' }); }}>{`${out.length} left out`}</button> : null}
        {page.validated && !isZero(page.refused) ? <button type="button" className={page.nonded ? 'tv-flag settled' : 'tv-flag'} data-pops onClick={() => { setOpen({ on: 'lost' }); }}>{`${formatAmount(page.refused)} not deductible`}</button> : null}
        <ExportButtons files={returnFile(page, name)} off={notYet(page)} />
      </div>
      {why ? <Refusal sentence={why.sentence} code={why.code} /> : null}
      <div className="tv-stand">
        <Climb page={page} name={name} tab={tab} stages={stages(page, signers)} now={waits} busy={busy} synced={synced} gap={synced ? 'In sync' : isZero(page.due) ? 'To file' : `${formatAmount(page.due)} apart`}
          onStep={(step) => { setOpen({ on: 'step', step }); }} onAll={() => { setOpen({ on: 'all' }); }} onStage={(n) => { setOpen({ on: 'stage', n }); }} onNext={next} onAlso={() => { if (waits.also) run(DO, [calls[waits.also.act]]); }} />
        {open === null ? null : open.on === 'file' ? <Filing page={page} name={name} busy={busy} refused={refused(FILE)} onClose={close} onFile={(on, receipt) => { run(FILE, [() => rpc('tva', 'record_filing', { return_id: id, filed_on: on, receipt_ref: receipt })], close); }} />
          : open.on === 'pay' ? <Paying page={page} name={name} busy={busy} refused={refused(PAY)} onClose={close} onPay={(journal) => { run(PAY, [() => rpc('tva', 'payment_draft', { return_id: id, journal })], close); }} />
            : open.on === 'lost' ? <Lost page={page} writes={writes} busy={busy} refused={refused(NONDED)} onClose={close} onMove={(account) => { run(NONDED, [() => rpc('tva', 'nonded_draft', { return_id: id, account_no: account })], close); }} />
              : open.on === 'stage' ? <Taken page={page} signers={signers} n={open.n} onClose={close} />
                : open.on === 'unmatched' ? (
                  <Pop label="Not matched" place="step" title="Paid, but matched to no invoice" onClose={close}>
                    <ul className="tv-list">{page.unmatched.map((u) => <li key={u.line_id}><span>{formatDate(u.date)}</span><span>{u.party}<small>{u.ref}</small></span><b>{formatAmount(u.open_amount)}</b></li>)}</ul>
                  </Pop>
                ) : open.on === 'out' ? <Pop label="Left out" place="wide" title="Left out of this return" onClose={close}><Items rows={out} writes={writes} /></Pop>
                  : open.on === 'step' && open.step.items.length === 1 && open.step.items[0] ? <Pop label={open.step.name} place="step" title={open.step.name} onClose={close}><One i={open.step.items[0]} page={page} /></Pop>
                    : <Pop label="Payments" place="wide" title={open.on === 'step' ? `${open.step.name}, ${open.step.foot}` : `Payments of ${name}`} onClose={close}><Items rows={open.on === 'step' ? open.step.items : listed} more={page.items_more} writes={writes} /></Pop>}
      </div>
      <Year page={page} picked={picked} onPick={onPick} />
    </>
  );
}

type Said = ReturnType<ReturnType<typeof useRun>['refused']>;

/** F6.46 */
function Filing({ page, name, busy, refused, onFile, onClose }: { page: Page; name: string; busy: boolean; refused: Said; onFile: (on: string, receipt: string) => void; onClose: () => void }) {
  const [filed, setFiled] = useState(formatDate(page.as_of));
  const [receipt, setReceipt] = useState('');
  const on = dateArg(filed);
  return (
    <Pop label="Record the filing" place="ask" title={`${name} on SIMPL`} onClose={onClose}>
      <Form label="Record the filing" submit="Record the filing" busy={busy} ready={typeof on === 'string' && receipt.trim() !== ''} refused={refused} onSubmit={() => { if (typeof on === 'string') onFile(on, receipt.trim()); }}>
        <Field label="Receipt number" value={receipt} onChange={setReceipt} />
        <Field label="Filed on" size="s" value={filed} placeholder="dd/mm/yyyy" invalid={typeof on !== 'string'} onChange={setFiled} />
      </Form>
    </Pop>
  );
}

/** F6.47 */
function Paying({ page, name, busy, refused, onPay, onClose }: { page: Page; name: string; busy: boolean; refused: Said; onPay: (journal: string) => void; onClose: () => void }) {
  const [journal, setJournal] = useState(page.journals[0]?.code ?? '');
  return (
    <Pop label="Record the payment" place="ask" title={`Pay the TVA of ${name}`} onClose={onClose}>
      <Form label="Record the payment" submit={`Pay ${formatAmount(page.due)}`} busy={busy} ready={journal !== ''} refused={refused} onSubmit={() => { onPay(journal); }}>
        <Field label="From" value={journal} options={page.journals.map((j) => ({ value: j.code, label: j.label }))} onChange={setJournal} />
      </Form>
    </Pop>
  );
}

/** F6.18, F6.56 */
function Lost({ page, writes, busy, refused, onMove, onClose }: { page: Page; writes: boolean; busy: boolean; refused: Said; onMove: (account: string) => void; onClose: () => void }) {
  const [account, setAccount] = useState('');
  return (
    <Pop label="Not deductible" place="step" title={`${formatAmount(page.refused)} can't be deducted`} onClose={onClose}>
      {page.nonded ? <p><DraftLink d={page.nonded}>Its entry</DraftLink> moves it to a cost.</p> : writes ? (
        <Form label="Move it to a cost" submit="Make the entry" busy={busy} ready={/^6\d{3,}$/.test(account.trim())} refused={refused} onSubmit={() => { onMove(account.trim()); }}>
          <Field label="Expense account" size="s" value={account} placeholder="6…" numeric onChange={setAccount} />
        </Form>
      ) : <p className="pg-soft">Paid in cash above the limit: the accountant moves it to a cost.</p>}
    </Pop>
  );
}

/** A step taken: by whom, when, and its entry or its receipt. */
function Taken({ page, signers, n, onClose }: { page: Page; signers: Signers; n: number; onClose: () => void }) {
  const { settlement: s, payment: p } = page;
  const [title, by, on] = n === 0 ? ['Prepared', signers.prepared?.by ?? s?.maker, signers.prepared?.on] : n === 1 ? ['Stamped', signers.stamped?.by, signers.stamped?.on] : n === 2 ? ['Filed on SIMPL', signers.filed?.by, page.filed_on] : [page.paid_on ? 'Paid' : 'Its payment', p?.maker, page.paid_on];
  return (
    <Pop label={title} place="stage" title={title} onClose={onClose}>
      <dl className="pg-dl">
        {by ? <><dt>By</dt><dd>{by}</dd></> : null}
        {on ? <><dt>On</dt><dd>{formatDate(on)}</dd></> : null}
        {n < 2 ? <><dt>Entry</dt><dd>{s ? <DraftLink d={s}>See the draft</DraftLink> : 'None: nothing to pay or carry'}</dd></> : null}
        {n === 2 ? <><dt>Receipt</dt><dd>{page.receipt}</dd></> : null}
        {n === 3 && p ? <><dt>Entry</dt><dd><DraftLink d={p}>See the draft</DraftLink></dd></> : null}
      </dl>
    </Pop>
  );
}
