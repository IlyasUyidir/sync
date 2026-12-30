import { useState } from 'react';
import type { Outcome } from '../../core/api/action';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, plural, type Amount, type IsoDate } from '../../core/format';
import { BackIcon, ClipIcon } from '../../core/icons';
import { dateArg, signedArg } from '../../core/journal/JournalList';
import { useCheck } from '../../core/journal/useCheck';
import { Refusal } from '../../core/Pages';
import { Pop } from '../../core/page/Pop';
import { vars } from '../../core/page/stage';
import { readFile, sha256, type Profile, type Read } from './csv';
import { dayMonth, fit, rises, spanName, type Statement } from './desk';
import { tr } from '../../core/lang';

type Last = { id: number; filename: string; date_from: IsoDate; date_to: IsoDate; closing: Amount; next: IsoDate; matched: boolean };
/** F5.48: bank.import_form(). */
type ImportForm = { profiles: Profile[]; last: Last | null };
/** F5.56: bank.statement_check(). */
type Told = { total: Amount; apart: Amount; even: boolean };
type File_ = { name: string; bytes: ArrayBuffer; sha: string };
/** What is typed over what the file and the statement before say; null while nothing is. */
type Typed = { from: string | null; to: string | null; opening: string; closing: string };
const BLANK: Typed = { from: null, to: null, opening: '', closing: '' };
/** F5.6 */
const MOST = 1000;
/** The statements drawn, a new one among them. */
const DRAWN = 7;

type Props = { account: string; bank: string; outcome: Outcome; busy: boolean; onRun: (action: string, calls: (() => Promise<unknown>)[], then?: () => void) => void; onBack: () => void };

/** F5.48: the file the bank gives, read here with the account's profile (F5.5), between the balance it opens on and the one it closes on. */
export function ImportDesk(p: Props) {
  const form = useRpc<ImportForm>('bank', 'import_form', { account_no: p.account });
  const before = useRpc<Statement[]>('bank', 'statements', { account_no: p.account });
  return form && before ? <Desk form={form} before={before} {...p} /> : <section className="st-card bk-add" aria-busy="true" aria-label={tr('Opening')}></section>;
}

/** Digits as the amounts are written, once the field is left. */
const asRead = (t: string) => { const v = signedArg(t); return typeof v === 'string' ? formatAmount(v as unknown as Amount) : t; };

function Desk({ form, before, account, bank, busy, outcome, onRun, onBack }: Props & { form: ImportForm; before: Statement[] }) {
  const [profileId, setProfileId] = useState(form.profiles[0]?.id ?? null);
  const profile = form.profiles.find((x) => x.id === profileId);
  const [file, setFile] = useState<File_ | null>(null);
  const [typed, setTyped] = useState<Typed>(BLANK);
  // the statement sent: once it is in, it stays in view beside those before it
  const [sent, setSent] = useState<{ last: Last | null; done: boolean } | null>(null);
  const [removing, setRemoving] = useState(false);
  const [why, setWhy] = useState('');
  const held = sent !== null && (sent.done || busy) ? sent : null;
  const added = held?.done ?? false;
  const last = held ? held.last : form.last;

  const read = file && profile ? readFile(file.bytes, profile) : { lines: [] as Read[], bad: [] };
  const days = read.lines.map((l) => l.op_date as IsoDate).sort();
  const many = read.lines.length > MOST;
  const readable = file !== null && read.lines.length > 0 && read.bad.length === 0 && !many;
  // the first statement of an account starts at its first line; any other the day after the one before (F5.9), at its closing balance (F5.10)
  const from = typed.from ?? (last ? formatDate(last.next) : days[0] ? formatDate(days[0]) : '');
  const to = typed.to ?? (days.length ? formatDate(days.at(-1) as IsoDate) : '');
  const opening = last ? formatAmount(last.closing) : typed.opening;
  const [dates, sums] = [[dateArg(from), dateArg(to)], [signedArg(opening), signedArg(typed.closing)]];
  const opens = typeof sums[0] === 'string' ? sums[0] : null;
  const closes = typeof sums[1] === 'string' ? sums[1] : null;
  const check = useCheck<Told>('statement_check', readable ? JSON.stringify({ opening: opens ?? '0', closing: closes ?? '0', amounts: read.lines.map((l) => l.amount) }) : null, false, 'bank', 150);
  const told = readable ? check.answer : null;
  const judged = told !== null && opens !== null && closes !== null;
  const even = judged && told.even;
  const ready = even && check.fresh && dates.every((x) => typeof x === 'string') && !busy && !added;

  const take = (f: File) => { void f.arrayBuffer().then(async (bytes) => { setFile({ name: f.name, bytes, sha: await sha256(bytes) }); }); };
  const again = () => { setFile(null); setSent(null); setTyped(BLANK); };
  const change = (more: Partial<Typed>) => { if (!added) setTyped({ ...typed, ...more }); };
  const send = () => {
    if (!ready || !file) return;
    setSent({ last, done: false });
    onRun('bank-import', [() => rpc('bank', 'statement_import', {
      account_no: account, profile_id: profile?.id, filename: file.name, sha256: file.sha, date_from: dates[0], date_to: dates[1], opening: sums[0], closing: sums[1], lines: read.lines,
    })], () => { setSent({ last, done: true }); });
  };
  const day = (label: string, value: string, set: (x: string) => void) => (
    <input className="bk-day" aria-label={label} value={value} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} readOnly={added} aria-invalid={dateArg(value) === undefined} onChange={(e) => { set(e.target.value); }} />
  );
  const money = (id: string, value: string, set: (x: string) => void) => (
    <input id={id} className={`bk-money ${fit(value)}`} value={value} inputMode="decimal" placeholder="0,00" autoComplete="off" readOnly={added} aria-invalid={signedArg(value) === undefined} onChange={(e) => { set(e.target.value); }} onBlur={() => { set(asRead(value)); }} />
  );
  const mark = !judged ? '?' : even ? '=' : '≠';

  // the ones before, then the one being added, until it is one of them
  const drawn = added ? before.slice(-DRAWN) : before.slice(1 - DRAWN);
  const [d0, d1] = dates;
  const coming = added ? null : { name: typeof d0 === 'string' && typeof d1 === 'string' && d0 <= d1 ? spanName(d0 as IsoDate, d1 as IsoDate) : last ? tr`From ${spanName(last.next, last.next)}` : tr('The first one'), closing: even ? closes as unknown as Amount : null };
  const heights = rises([...drawn.map((s) => s.closing), ...(coming ? [coming.closing ?? drawn.at(-1)?.closing ?? ('1' as unknown as Amount)] : [])], 100);
  const newest = !busy ? form.last?.id : undefined;
  const refused = outcome.refused ? <Refusal sentence={outcome.refused.sentence} code={outcome.refused.code} /> : null;
  return (
    <>
      <div className="st-bar bk-bar">
        <button type="button" className="st-o bk-back" onClick={onBack}><BackIcon />{tr('Bank')}</button>
        {form.profiles.length > 1 ? <select className="bk-format" aria-label={tr('File format')} value={profile?.id ?? ''} disabled={added} onChange={(e) => { setProfileId(Number(e.target.value)); }}>{form.profiles.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select> : null}
        <span className="st-gap"></span>
        {added ? <span role="status" className="bk-told">{tr`${plural(read.lines.length, 'line', 'lines')} added`}</span> : null}
        <button type="button" className="st-v" disabled={!ready} onClick={send}>{tr('Add the statement')}</button>
      </div>
      {removing ? null : refused}
      <section className="st-card bk-add" aria-label={tr`New statement of ${bank}`}>
        <div className="bk-eqn ink">
          <span>{tr('Opening, ')}{day(tr('From'), from, (v) => { change({ from: v }); })}</span>
          <span>{last ? <b className={`bk-money ${fit(opening)}`}>{opening}</b> : <><label className="bk-hidden" htmlFor="bk-opening">{tr('Opening balance')}</label>{money('bk-opening', typed.opening, (v) => { change({ opening: v }); })}</>}
            <small>{last ? tr`Closing of ${formatDate(last.date_to)}` : tr('The first statement')}</small></span>
        </div>
        <span className="bk-op" aria-hidden="true">+</span>
        {file ? (
          <div className="bk-paper">
            <div className="bk-paper-head"><ClipIcon /><span title={file.name}>{file.name}</span><button type="button" disabled={busy} onClick={again}>{added ? tr('Another') : tr('Change')}</button></div>
            {read.bad.length || many || read.lines.length === 0 ? (
              <div className="bk-unread" role="alert">
                {many ? <p>{tr`This file has ${read.lines.length} lines, and a statement holds at most 1 000. Ask your bank for it in two files.`}</p>
                  : read.bad.length ? <><p>{tr`${plural(read.bad.length, 'line', 'lines')} cannot be read`}</p>{read.bad.slice(0, 4).map((b) => <p key={b.row}>{tr`Line ${b.row}, ${b.why}`}</p>)}</> : <p>{tr('No line in this file')}</p>}
              </div>
            ) : (
              <div className="bk-paper-lines" tabIndex={read.lines.length > 4 ? 0 : undefined} role="group" aria-label={tr('Its lines')}>{read.lines.map((l, n) => (
                <div key={n} title={l.ref ?? undefined}><span>{dayMonth(l.op_date as IsoDate)}</span><span>{l.label}</span><b>{formatAmount(l.amount as unknown as Amount, true)}</b></div>
              ))}</div>
            )}
            <span className="st-gap"></span>
            {readable ? <div className="bk-paper-foot"><span>{tr`${plural(read.lines.length, 'line', 'lines')}, ${dayMonth(days[0] as IsoDate)} to ${dayMonth(days.at(-1) as IsoDate)}`}</span><b>{told ? formatAmount(told.total, true) : ''}</b></div> : null}
          </div>
        ) : profile ? (
          <label className="bk-drop"><ClipIcon />{tr('The bank\'s file')}<input type="file" accept=".csv,.txt,text/csv" onChange={(e) => { const f = e.target.files?.[0]; if (f) take(f); }} /></label>
        ) : <div className="bk-drop none">{tr('The finance manager sets the format of this bank\'s files first, in Settings')}</div>}
        <span className={`bk-op ${!judged ? 'asks' : even ? 'even' : 'ne'}`} role="img" aria-label={!judged ? tr('Not known yet') : even ? tr('It adds up') : tr('It does not add up')}>{mark}
          {judged && !even ? <small>{tr`${formatAmount(told.apart)} apart`}</small> : null}</span>
        <div className={`bk-eqn close${even ? ' ink' : judged ? ' ne' : ''}`}>
          <span><label htmlFor="bk-closing">{tr('Closing, ')}</label>{day(tr('To'), to, (v) => { change({ to: v }); })}</span>
          <span>{money('bk-closing', typed.closing, (v) => { change({ closing: v }); })}</span>
        </div>
      </section>
      <section className="st-card bk-strip" aria-label={tr('The statements so far')}>
        <i aria-hidden="true"></i>
        {drawn.map((s, n) => (
          <div key={s.id} className="bk-month" ref={vars({ '--n': String(n), '--h': `${heights[n] ?? 4}px` })}>
            <div className={added && n === drawn.length - 1 ? 'bk-rise new' : 'bk-rise'}></div>
            {n < drawn.length - 1 || coming ? <u className={n === drawn.length - 1 ? 'next' : undefined} aria-hidden="true"></u> : null}
            <b>{spanName(s.date_from, s.date_to, s.whole)}</b><span>{formatAmount(s.closing)}</span>
            {s.id === newest ? <button type="button" data-pops="" className={(heights[n] ?? 0) < 48 ? 'bk-remove above' : 'bk-remove'} aria-expanded={removing} onClick={() => { setWhy(''); setRemoving(!removing); }}>{tr('Remove')}</button> : null}
            {s.id === newest && removing ? (
              <Pop label={tr('Remove the statement')} className="bk-remove-pop" title={form.last?.filename ?? tr('Remove the statement')} onClose={() => { setRemoving(false); }}>
                <form onSubmit={(e) => { e.preventDefault(); if (why.trim() !== '' && !busy) onRun('bank-void', [() => rpc('bank', 'statement_void', { id: s.id, reason: why.trim() })], () => { setRemoving(false); again(); }); }}>
                  <label htmlFor="bk-void">{tr('Why remove it')}</label>
                  <input id="bk-void" className="bk-line bk-word" value={why} onChange={(e) => { setWhy(e.target.value); }} />
                  {refused}
                  <div><button type="button" className="st-o" onClick={() => { setRemoving(false); }}>{tr('Keep it')}</button><button type="submit" className="st-v" disabled={why.trim() === '' || busy}>{tr('Remove it')}</button></div>
                </form>
              </Pop>
            ) : null}
          </div>
        ))}
        {coming ? (
          <div className="bk-month next" ref={vars({ '--n': String(drawn.length), '--h': `${heights.at(-1) ?? 4}px` })}>
            <div className="bk-rise"></div><b>{coming.name}</b><span>{coming.closing === null ? '' : formatAmount(coming.closing)}</span>
          </div>
        ) : null}
      </section>
    </>
  );
}
