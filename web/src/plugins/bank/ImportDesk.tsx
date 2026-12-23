import { useState } from 'react';
import type { Outcome } from '../../core/api/action';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, plural, type Amount, type IsoDate } from '../../core/format';
import { BackIcon, ClipIcon } from '../../core/icons';
import { dateArg, signedArg } from '../../core/journal/JournalList';
import { Refusal } from '../../core/Pages';
import { readFile, sha256, type Bad, type Profile, type Read } from './csv';

/** F5.48: bank.import_form(). */
type ImportForm = { profiles: Profile[]; last: { id: number; filename: string; date_from: IsoDate; date_to: IsoDate; closing: Amount; next: IsoDate; matched: boolean } | null };
type File_ = { name: string; bytes: ArrayBuffer; sha: string };
const SHOWN = 8;
/** F5.6 */
const MOST = 1000;

type Props = { account: string; bank: string; outcome: Outcome; busy: boolean; onRun: (action: string, calls: (() => Promise<unknown>)[], then?: () => void) => void; onBack: () => void };

/** F5.48: the file the bank gives, read here with the account's profile and shown before it is sent (F5.5). */
export function ImportDesk(p: Props) {
  const form = useRpc<ImportForm>('bank', 'import_form', { account_no: p.account });
  return (
    <div className="bk">
      <div className="j-bar"><button type="button" className="j-out" onClick={p.onBack}><BackIcon />Back to the bank</button><b>Add a statement</b></div>
      {p.outcome.refused ? <Refusal sentence={p.outcome.refused.sentence} code={p.outcome.refused.code} /> : null}
      {form ? <Desk key={form.last?.id ?? 0} form={form} {...p} /> : <section className="bk-card" aria-busy="true" aria-label="Opening"></section>}
    </div>
  );
}

function Desk({ form, account, bank, busy, onRun, onBack }: Props & { form: ImportForm }) {
  const { last } = form;
  const [profileId, setProfileId] = useState(form.profiles[0]?.id ?? null);
  const profile = form.profiles.find((x) => x.id === profileId);
  const [file, setFile] = useState<File_ | null>(null);
  const [from, setFrom] = useState(last ? formatDate(last.next) : '');
  const [to, setTo] = useState('');
  const [opening, setOpening] = useState(last ? formatAmount(last.closing) : '');
  const [closing, setClosing] = useState('');
  const [why, setWhy] = useState<string | null>(null);
  const read: { lines: Read[]; bad: Bad[] } = file && profile ? readFile(file.bytes, profile) : { lines: [], bad: [] };
  const days = read.lines.map((l) => l.op_date).sort();
  const take = (f: File, by: Profile) => {
    void f.arrayBuffer().then(async (bytes) => {
      const found = readFile(bytes, by).lines.map((l) => l.op_date).sort();
      setFile({ name: f.name, bytes, sha: await sha256(bytes) });
      // the first statement of an account starts at its first line; any other the day after the one before (F5.9)
      if (!last && found[0]) setFrom(formatDate(found[0] as IsoDate));
      setTo(found.length ? formatDate(found.at(-1) as IsoDate) : '');
    });
  };
  const dates = [dateArg(from), dateArg(to)];
  const sums = [signedArg(opening), signedArg(closing)];
  const many = read.lines.length > MOST;
  const ready = file !== null && read.lines.length > 0 && read.bad.length === 0 && !many && [...dates, ...sums].every((x) => typeof x === 'string') && !busy;
  const money = (label: string, value: string, set: (x: string) => void) => (
    <div className="bk-f"><label htmlFor={`bk-${label}`}>{label}</label>
      <input id={`bk-${label}`} className="bk-in r" value={value} inputMode="decimal" placeholder="0,00" aria-invalid={signedArg(value) === undefined} onChange={(e) => { set(e.target.value); }} onBlur={() => { const v = signedArg(value); if (typeof v === 'string') set(formatAmount(v as unknown as Amount)); }} /></div>
  );
  const day = (label: string, value: string, set: (x: string) => void) => (
    <div className="bk-f"><label htmlFor={`bk-${label}`}>{label}</label>
      <input id={`bk-${label}`} className="bk-in" value={value} inputMode="numeric" placeholder="dd/mm/yyyy" aria-invalid={dateArg(value) === undefined} onChange={(e) => { set(e.target.value); }} /></div>
  );
  const send = () => {
    if (!ready) return;
    onRun('bank-import', [() => rpc('bank', 'statement_import', {
      account_no: account, profile_id: profile?.id, filename: file.name, sha256: file.sha, date_from: dates[0], date_to: dates[1], opening: sums[0], closing: sums[1], lines: read.lines,
    })], onBack);
  };
  return (
    <>
      <section className="bk-card bk-import" aria-label={`Statement of ${bank}`}>
        {profile ? (
          <div className="bk-fields">
            {form.profiles.length > 1 ? (
              <div className="bk-f"><label htmlFor="bk-profile">File format</label><select id="bk-profile" className="bk-in" value={profile.id} onChange={(e) => { setProfileId(Number(e.target.value)); }}>{form.profiles.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></div>
            ) : null}
            <label className="bk-file"><ClipIcon />{file?.name ?? 'Choose the bank\'s file'}<input type="file" accept=".csv,.txt,text/csv" onChange={(e) => { const f = e.target.files?.[0]; if (f) take(f, profile); }} /></label>
          </div>
        ) : <p className="bk-soft">The finance manager sets the format of this bank's files first, in Settings.</p>}
        {file ? (
          <>
            <div className="bk-fields">{day('From', from, setFrom)}{day('To', to, setTo)}{money('Opening balance', opening, setOpening)}{money('Closing balance', closing, setClosing)}</div>
            {read.bad.length ? <div className="refusal" role="alert">{`${plural(read.bad.length, 'line', 'lines')} cannot be read: `}{read.bad.slice(0, 3).map((b) => `line ${b.row}, ${b.why}`).join('; ')}</div> : null}
            {many ? <div className="refusal" role="alert">{`This file has ${read.lines.length} lines, and a statement holds at most 1 000. Ask your bank for it in two files.`}</div> : null}
            <table className="bk-table">
              <caption>{`${plural(read.lines.length, 'line', 'lines')}${days.length ? `, ${formatDate(days[0] as IsoDate)} to ${formatDate(days.at(-1) as IsoDate)}` : ''}`}</caption>
              <thead><tr><th scope="col">Date</th><th scope="col">Label</th><th scope="col">Reference</th><th scope="col" className="r">Amount</th></tr></thead>
              <tbody>{read.lines.slice(0, SHOWN).map((l, n) => <tr key={n}><td>{formatDate(l.op_date as IsoDate)}</td><td>{l.label}</td><td>{l.ref}</td><td className="r">{formatAmount(l.amount as unknown as Amount, true)}</td></tr>)}</tbody>
            </table>
            {read.lines.length > SHOWN ? <p className="bk-soft">{`and ${read.lines.length - SHOWN} more`}</p> : null}
          </>
        ) : null}
        <div className="bk-ends"><button type="button" className="bk-act" disabled={!ready} onClick={send}>Add it</button></div>
      </section>
      {last ? (
        <section className="bk-last" aria-label="Latest statement">
          <div><b>{last.filename}</b><span>{`${formatDate(last.date_from)} to ${formatDate(last.date_to)}, closing ${formatAmount(last.closing)}`}</span></div>
          {why === null ? <button type="button" className="j-out" disabled={busy} onClick={() => { setWhy(''); }}>Remove it</button> : (
            <form onSubmit={(e) => { e.preventDefault(); if (why.trim() !== '' && !busy) onRun('bank-void', [() => rpc('bank', 'statement_void', { id: last.id, reason: why.trim() })]); }}>
              <label htmlFor="bk-void">Why remove it</label>
              <input id="bk-void" className="bk-in" value={why} autoFocus onChange={(e) => { setWhy(e.target.value); }} />
              <button type="submit" className="j-outv" disabled={why.trim() === '' || busy}>Remove the statement</button>
              <button type="button" className="j-out" onClick={() => { setWhy(null); }}>Keep it</button>
            </form>
          )}
        </section>
      ) : null}
    </>
  );
}
