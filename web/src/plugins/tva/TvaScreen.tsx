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
import { msg, sayDb, tr } from '../../core/lang';

const WORDS: Record<Period['status'], string> = { running: msg('Not over yet'), to_prepare: msg('To prepare'), preparing: msg('Prepared'), submitted: msg('Waits for a stamp'), validated: msg('To file'), filed: msg('To pay'), paid: msg('Paid') };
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
  const mark = <span className={synced ? 'pair-mark' : 'pair-mark differs'} role="img" aria-label={synced ? tr('In sync') : tr('Not in sync')}>{synced ? <EqualsIcon size={20} stroke="2.4" /> : <NotEqualsIcon size={20} />}</span>;
  const tabs: { value: Tab; label: string }[] = [
    { value: 'all', label: tr`All ${items.length + page.items_more}` }, { value: 'collected', label: tr`Collected ${items.filter((i) => isSide(i, 'collected')).length}` },
    { value: 'deducted', label: tr`Deducted ${items.filter((i) => isSide(i, 'deducted')).length}` }, { value: 'rate', label: tr('By rate') }];
  const listed = tab === 'collected' || tab === 'deducted' ? items.filter((i) => isSide(i, tab)) : items;
  return (
    <>
      <Header title="TVA" headline={synced ? tr`${name} is done` : left < 0 ? tr`${name} is ${plural(-left, 'day', 'days')} late` : left === 0 ? tr`${name} is due today` : tr`${name} is due in ${plural(left, 'day', 'days')}`} period={monthYear(page.period_from)}
        periods={{ options: page.periods.map((x) => ({ value: x.period_from, label: `${nameOf(x)}, ${tr(WORDS[x.status]).toLowerCase()}` })), value: page.period_from, onPick: (x) => { onPick(x as IsoDate); } }}
        figures={<div className="tv-pair"><Pair left={{ value: formatAmount(credit ? page.new_credit : page.due), label: credit ? tr('Your credit') : page.status === 'running' ? tr('So far') : tr('You owe') }} right={{ value: formatAmount(settled(page, synced)), label: credit ? tr('Carried') : tr('Paid') }} mark={mark} /></div>} />
      <div className="tv-bar">
        <div className="tv-tabs" role="group" aria-label={tr('What the climb shows')}>{tabs.map((t) => <button key={t.value} type="button" aria-pressed={tab === t.value} onClick={() => { setTab(t.value); }}>{t.label}</button>)}</div>
        {page.unmatched.length ? <button type="button" className="tv-flag" data-pops onClick={() => { setOpen({ on: 'unmatched' }); }}>{tr`${page.unmatched.length} not matched`}</button> : null}
        {out.length ? <button type="button" className="tv-flag" data-pops onClick={() => { setOpen({ on: 'out' }); }}>{tr`${out.length} left out`}</button> : null}
        {page.validated && !isZero(page.refused) ? <button type="button" className={page.nonded ? 'tv-flag settled' : 'tv-flag'} data-pops onClick={() => { setOpen({ on: 'lost' }); }}>{tr`${formatAmount(page.refused)} not deductible`}</button> : null}
        <ExportButtons files={returnFile(page, name)} off={notYet(page)} />
      </div>
      {why ? <Refusal sentence={why.sentence} code={why.code} /> : null}
      <div className="tv-stand">
        <Climb page={page} name={name} tab={tab} stages={stages(page, signers)} now={waits} busy={busy} synced={synced} gap={synced ? tr('In sync') : isZero(page.due) ? tr('To file') : tr`${formatAmount(page.due)} apart`}
          onStep={(step) => { setOpen({ on: 'step', step }); }} onAll={() => { setOpen({ on: 'all' }); }} onStage={(n) => { setOpen({ on: 'stage', n }); }} onNext={next} onAlso={() => { if (waits.also) run(DO, [calls[waits.also.act]]); }} />
        {open === null ? null : open.on === 'file' ? <Filing page={page} name={name} busy={busy} refused={refused(FILE)} onClose={close} onFile={(on, receipt) => { run(FILE, [() => rpc('tva', 'record_filing', { return_id: id, filed_on: on, receipt_ref: receipt })], close); }} />
          : open.on === 'pay' ? <Paying page={page} name={name} busy={busy} refused={refused(PAY)} onClose={close} onPay={(journal) => { run(PAY, [() => rpc('tva', 'payment_draft', { return_id: id, journal })], close); }} />
            : open.on === 'lost' ? <Lost page={page} writes={writes} busy={busy} refused={refused(NONDED)} onClose={close} onMove={(account) => { run(NONDED, [() => rpc('tva', 'nonded_draft', { return_id: id, account_no: account })], close); }} />
              : open.on === 'stage' ? <Taken page={page} signers={signers} n={open.n} onClose={close} />
                : open.on === 'unmatched' ? (
                  <Pop label={tr('Not matched')} place="step" title={tr('Paid, but matched to no invoice')} onClose={close}>
                    <ul className="tv-list">{page.unmatched.map((u) => <li key={u.line_id}><span>{formatDate(u.date)}</span><span>{u.party}<small>{u.ref}</small></span><b>{formatAmount(u.open_amount)}</b></li>)}</ul>
                  </Pop>
                ) : open.on === 'out' ? <Pop label={tr('Left out')} place="wide" title={tr('Left out of this return')} onClose={close}><Items rows={out} writes={writes} /></Pop>
                  : open.on === 'step' && open.step.items.length === 1 && open.step.items[0] ? <Pop label={open.step.name} place="step" title={open.step.name} onClose={close}><One i={open.step.items[0]} page={page} /></Pop>
                    : <Pop label={tr('Payments')} place="wide" title={open.on === 'step' ? `${open.step.name}, ${open.step.foot}` : tr`Payments of ${name}`} onClose={close}><Items rows={open.on === 'step' ? open.step.items : listed} more={page.items_more} writes={writes} /></Pop>}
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
    <Pop label={tr('Record the filing')} place="ask" title={tr`${name} on SIMPL`} onClose={onClose}>
      <Form label={tr('Record the filing')} submit={tr('Record the filing')} busy={busy} ready={typeof on === 'string' && receipt.trim() !== ''} refused={refused} onSubmit={() => { if (typeof on === 'string') onFile(on, receipt.trim()); }}>
        <Field label={tr('Receipt number')} value={receipt} onChange={setReceipt} />
        <Field label={tr('Filed on')} size="s" value={filed} placeholder={tr('dd/mm/yyyy')} invalid={typeof on !== 'string'} onChange={setFiled} />
      </Form>
    </Pop>
  );
}

/** F6.47 */
function Paying({ page, name, busy, refused, onPay, onClose }: { page: Page; name: string; busy: boolean; refused: Said; onPay: (journal: string) => void; onClose: () => void }) {
  const [journal, setJournal] = useState(page.journals[0]?.code ?? '');
  return (
    <Pop label={tr('Record the payment')} place="ask" title={tr`Pay the TVA of ${name}`} onClose={onClose}>
      <Form label={tr('Record the payment')} submit={tr`Pay ${formatAmount(page.due)}`} busy={busy} ready={journal !== ''} refused={refused} onSubmit={() => { onPay(journal); }}>
        <Field label={tr('From#place')} value={journal} options={page.journals.map((j) => ({ value: j.code, label: sayDb(j.label) }))} onChange={setJournal} />
      </Form>
    </Pop>
  );
}

/** F6.18, F6.56 */
function Lost({ page, writes, busy, refused, onMove, onClose }: { page: Page; writes: boolean; busy: boolean; refused: Said; onMove: (account: string) => void; onClose: () => void }) {
  const [account, setAccount] = useState('');
  return (
    <Pop label={tr('Not deductible')} place="step" title={tr`${formatAmount(page.refused)} can't be deducted`} onClose={onClose}>
      {page.nonded ? <p><DraftLink d={page.nonded}>{tr('Its entry')}</DraftLink>{' '}{tr('moves it to a cost.')}</p> : writes ? (
        <Form label={tr('Move it to a cost')} submit={tr('Make the entry')} busy={busy} ready={/^6\d{3,}$/.test(account.trim())} refused={refused} onSubmit={() => { onMove(account.trim()); }}>
          <Field label={tr('Expense account')} size="s" value={account} placeholder="6…" numeric onChange={setAccount} />
        </Form>
      ) : <p className="pg-soft">{tr('Paid in cash above the limit: the accountant moves it to a cost.')}</p>}
    </Pop>
  );
}

/** A step taken: by whom, when, and its entry or its receipt. */
function Taken({ page, signers, n, onClose }: { page: Page; signers: Signers; n: number; onClose: () => void }) {
  const { settlement: s, payment: p } = page;
  const [title, by, on] = n === 0 ? [tr('Prepared'), signers.prepared?.by ?? s?.maker, signers.prepared?.on] : n === 1 ? [tr('Stamped'), signers.stamped?.by, signers.stamped?.on] : n === 2 ? [tr('Filed on SIMPL'), signers.filed?.by, page.filed_on] : [page.paid_on ? tr('Paid') : tr('Its payment'), p?.maker, page.paid_on];
  return (
    <Pop label={title} place="stage" title={title} onClose={onClose}>
      <dl className="pg-dl">
        {by ? <><dt>{tr('By')}</dt><dd>{by}</dd></> : null}
        {on ? <><dt>{tr('On')}</dt><dd>{formatDate(on)}</dd></> : null}
        {n < 2 ? <><dt>{tr('Entry')}</dt><dd>{s ? <DraftLink d={s}>{tr('See the draft')}</DraftLink> : tr('None: nothing to pay or carry')}</dd></> : null}
        {n === 2 ? <><dt>{tr('Receipt')}</dt><dd>{page.receipt}</dd></> : null}
        {n === 3 && p ? <><dt>{tr('Entry')}</dt><dd><DraftLink d={p}>{tr('See the draft')}</DraftLink></dd></> : null}
      </dl>
    </Pop>
  );
}
