import { useId, useState, type ReactNode } from 'react';
import { said, type Said } from '../api/action';
import { rpc, uuidOf } from '../api/client';
import { formatAmount } from '../format';
import { BackIcon, ClipIcon, CrossIcon, EqualsIcon } from '../icons';
import { Refusal } from '../Pages';
import { firstName, initials, type Session } from '../session/session';
import { Combo } from './Combo';
import { accountText, draftOf, isDirty, withBlank, type Checked, type Form, type Option, type Sheet, type TypedLine, type Work } from './draft';
import { amountArg, dateArg } from './JournalList';
import { useCheck } from './useCheck';
import './editor.css';

/** What the editor's calls answer that the draft the screen shows is no longer the one of the books (C7.3, C8.6). */
const STALE = ['SYNC-ECR-09', 'SYNC-ECR-10'];
const FILES = 'application/pdf,image/jpeg,image/png';
// C17.1: a larger file is not sent; the edge would cut it off before the database could say why
const MOST = 5_242_880;
const TOO_LARGE: Said = { sentence: 'Files up to 5 MB', code: 'SYNC-DOC-02' };

/** G2.6: an amount as it was read, once its field is left. */
export const asRead = (typed: string) => {
  const read = amountArg(typed);
  return typeof read === 'string' ? formatAmount(read as never) : typed;
};

/** One field of the draft's header, its label above it. */
export function Cell({ label, size, children }: { label: string; size: string; children: (id: string) => ReactNode }) {
  const id = useId();
  return <div className={`f ed-f ${size}`}><label htmlFor={id}>{label}</label>{children(id)}</div>;
}

/** F3.7: before what was typed and not saved is left behind. */
export function Leaving({ onStay, onLeave }: { onStay: () => void; onLeave: () => void }) {
  return (
    <div className="ed-ask" role="alertdialog" aria-label="Not saved">
      <p>What you typed is not saved.</p>
      <div className="sel-actions">
        <button type="button" className="j-out" autoFocus onClick={onStay}>Keep editing</button>
        <button type="button" className="j-outv" onClick={onLeave}>Leave it</button>
      </div>
    </div>
  );
}

/** F3.7: one draft on the desk of its maker: its header and its lines on the left; what the database says of it, its
 * document and its actions on the right. */
export function DraftEditor({ work, form, session, to, from, busy, leaving, onWork, onTemplates, onBack, onStay, onLeave, onReload, onSave, onSubmit, onDiscard }: {
  work: Work; form: Form; session: Session; to: string; from: string; busy: boolean; leaving: boolean;
  onWork: (f: (w: Work) => Work) => void; onTemplates: () => void; onBack: () => void; onStay: () => void; onLeave: () => void; onReload: () => void;
  onSave: (draft: string) => void; onSubmit: (draft: string) => void; onDiscard: (reason: string) => void;
}) {
  const { sheet } = work;
  const draft = draftOf(sheet);
  const check = useCheck<Checked>('draft_check', draft === null ? null : JSON.stringify({ draft: JSON.parse(draft) as unknown, id: work.id, version: work.version }), busy);
  const [upload, setUpload] = useState<{ busy: boolean; refused: Said | null }>({ busy: false, refused: null });
  const [discarding, setDiscarding] = useState<string | null>(null);
  const answer = draft === null ? null : check.answer;
  const problems = answer?.problems ?? [];
  const blocks = problems.filter((p) => p.severity === 'block').length + (draft === null ? 1 : 0);
  const stale = check.refused !== null && STALE.includes(check.refused.code);
  const held = busy || upload.busy;

  const change = (more: Partial<Sheet>) => { onWork((w) => ({ ...w, sheet: { ...w.sheet, ...more } })); };
  const changeLine = (key: number, more: Partial<TypedLine>) => {
    onWork((w) => ({ ...w, sheet: { ...w.sheet, lines: withBlank(w.sheet.lines.map((l) => (l.key === key ? { ...l, ...more } : l))) } }));
  };
  const remove = (key: number) => { onWork((w) => ({ ...w, sheet: { ...w.sheet, lines: withBlank(w.sheet.lines.filter((l) => l.key !== key)) } })); };
  // C17: the file goes up at once; the draft names it when it is saved
  const attach = (file: File | undefined) => {
    if (!file || held) return;
    if (file.size > MOST) { setUpload({ busy: false, refused: TOO_LARGE }); return; }
    setUpload({ busy: true, refused: null });
    rpc<unknown>('core', 'document_upload', file).then((id) => {
      const document = { id: uuidOf(id, 'document_upload'), name: file.name };
      onWork((w) => (w.key === work.key ? { ...w, sheet: { ...w.sheet, document } } : w));
      setUpload({ busy: false, refused: null });
    }).catch((e: unknown) => { setUpload({ busy: false, refused: said(e, 'The file did not arrive: attach it again') }); });
  };

  const accounts: Option[] = form.accounts.map((a) => ({ id: a.number, text: accountText(a.number, a.label) }));
  const parties: Option[] = form.parties.map((p) => ({ id: p.id, text: p.name }));
  const taxes: Option[] = form.tax_codes.map((c) => ({ id: c.code, text: c.code, hint: c.label }));
  const wrongLine = (n: number) => problems.some((p) => p.line === n);
  const has = (code: string) => problems.some((p) => p.code === code);
  const amount = (l: TypedLine, n: number, side: 'debit' | 'credit') => (
    <td className="amt">
      <input className="ed-in mono amt" inputMode="decimal" aria-label={`${side === 'debit' ? 'Debit' : 'Credit'}, line ${n}`} value={l[side]}
        aria-invalid={amountArg(l[side]) === undefined || (wrongLine(n) && amountArg(l.debit) === null && amountArg(l.credit) === null)}
        // C7.8: a line has one side; the other gives way to the one being typed
        onChange={(e) => { changeLine(l.key, side === 'debit' ? { debit: e.target.value, credit: '' } : { credit: e.target.value, debit: '' }); }}
        onBlur={() => { const read = asRead(l[side]); if (read !== l[side]) changeLine(l.key, { [side]: read }); }} />
    </td>
  );

  return (
    <>
      <section className="cal ed" aria-label="Draft">
        <div className="cal-head">
          <span className="lhead">{sheet.label.trim() || (work.id === null ? 'New draft' : 'Draft')}</span>
          {work.id === null ? <button type="button" className="clear" onClick={onTemplates}>From a template</button> : null}
        </div>
        <div className="ed-fields">
          <Cell label="Journal" size="ed-s">{(id) => (
            <select id={id} value={sheet.journal} onChange={(e) => { change({ journal: e.target.value }); }}>
              {form.journals.some((j) => j.code === sheet.journal) ? null : <option value={sheet.journal}>{sheet.journal}</option>}
              {form.journals.map((j) => <option key={j.code} value={j.code}>{j.label}</option>)}
            </select>)}</Cell>
          <Cell label="Date" size="ed-d">{(id) => (
            <input id={id} value={sheet.date} inputMode="numeric" placeholder="dd/mm/yyyy" onChange={(e) => { change({ date: e.target.value }); }}
              aria-invalid={draft === null || ['SYNC-ECR-06', 'SYNC-ECR-07', 'SYNC-ECR-08'].some(has)} />)}</Cell>
          <Cell label="Piece reference" size="ed-p">{(id) => (
            <input id={id} value={sheet.piece} placeholder="Paper number" aria-invalid={has('SYNC-ECR-05')} onChange={(e) => { change({ piece: e.target.value }); }} />)}</Cell>
          <Cell label="Label" size="ed-w">{(id) => <input id={id} value={sheet.label} autoFocus onChange={(e) => { change({ label: e.target.value }); }} />}</Cell>
        </div>
        <table className="ed-t">
          <thead><tr>
            <th scope="col" className="ed-c1">Account</th><th scope="col" className="ed-c2">Party</th><th scope="col" className="ed-c3">Label</th>
            <th scope="col" className="ed-c4">TVA</th><th scope="col" className="ed-c5 amt">Debit</th><th scope="col" className="ed-c5 amt">Credit</th><th className="ed-c6"></th>
          </tr></thead>
          <tbody>
            {sheet.lines.map((l, i) => {
              const n = i + 1;
              const blank = n === sheet.lines.length;
              return (
                <tr key={l.key}>
                  <td><Combo className="ed-in" label={`Account, line ${n}`} value={l.account} options={accounts} placeholder={blank ? 'Account' : ''}
                    invalid={wrongLine(n) && l.account.id === null} onChange={(account) => { changeLine(l.key, { account }); }} /></td>
                  <td><Combo className="ed-in" label={`Party, line ${n}`} value={l.party} options={parties} placeholder={blank ? 'Party' : ''} onChange={(party) => { changeLine(l.key, { party }); }} /></td>
                  <td><input className="ed-in" aria-label={`Label, line ${n}`} value={l.label} onChange={(e) => { changeLine(l.key, { label: e.target.value }); }} /></td>
                  <td><Combo className="ed-in" label={`TVA code, line ${n}`} value={l.tax} options={taxes} onChange={(tax) => { changeLine(l.key, { tax }); }} /></td>
                  {amount(l, n, 'debit')}
                  {amount(l, n, 'credit')}
                  <td>{blank ? null : <button type="button" className="ed-x" aria-label={`Remove line ${n}`} onClick={() => { remove(l.key); }}><CrossIcon /></button>}</td>
                </tr>
              );
            })}
          </tbody>
          {answer ? (
            <tfoot className={check.fresh ? undefined : 'ed-old'}><tr>
              <td colSpan={4}>{answer.balanced ? <span className="line-mark" role="img" aria-label="Debit equals credit"><EqualsIcon size={10} stroke="2.8" /></span>
                : <span className="difference">{`Difference ${formatAmount(answer.difference)}`}</span>}</td>
              <td className="mono amt">{formatAmount(answer.debit)}</td><td className="mono amt">{formatAmount(answer.credit)}</td><td></td>
            </tr></tfoot>
          ) : null}
        </table>
      </section>
      <aside aria-label="Draft check" className="sel">
        <article className="sel-card draft">
          <button type="button" className="t-link t-back" onClick={onBack}><BackIcon />{from}</button>
          <div className="sel-head">
            <h2 className="sel-party">{answer || draft === null ? (blocks ? `${blocks} ${blocks === 1 ? 'thing' : 'things'} to fix` : 'Ready to submit') : 'Checking'}</h2>
            <span className="maker" title={`Draft by ${firstName(session.fullName)}`}>{initials(session.fullName)}</span>
          </div>
          {to ? <div className="sel-meta mono"><span>{to}</span></div> : null}
          {work.reason !== null ? <p className="sent-back"><b>Sent back</b>{work.reason}</p> : null}
          {problems.length || draft === null ? (
            <ul className={check.fresh || draft === null ? 'ed-prob' : 'ed-prob ed-old'} aria-label="To fix">
              {draft === null ? <li className="block"><span>{dateArg(sheet.date) === null ? 'The draft needs its date' : 'This date is in no calendar: type it as 29/06/2025'}</span></li> : null}
              {problems.map((p, i) => (
                <li key={i} className={p.severity}><span>{p.message}</span>{p.code === null ? null : <small className="mono">{p.code}</small>}</li>
              ))}
            </ul>
          ) : null}
          {check.refused ? <Refusal sentence={check.refused.sentence} code={check.refused.code} /> : null}
          {stale && work.id !== null ? <button type="button" className="t-link" disabled={busy} onClick={onReload}>Reload it, without what you typed</button> : null}
          {sheet.document ? (
            <div className="ed-doc"><ClipIcon /><span>{sheet.document.name}</span>
              <button type="button" className="ed-x" aria-label={`Take off ${sheet.document.name}`} onClick={() => { change({ document: null }); }}><CrossIcon /></button></div>
          ) : (
            <label className={held ? 'ed-drop held' : 'ed-drop'}><ClipIcon />{upload.busy ? 'Sending' : 'Attach the receipt'}
              <input type="file" accept={FILES} disabled={held} onChange={(e) => { attach(e.target.files?.[0]); e.target.value = ''; }} /></label>
          )}
          {upload.refused ? <Refusal sentence={upload.refused.sentence} code={upload.refused.code} /> : null}
          {leaving ? <Leaving onStay={onStay} onLeave={onLeave} /> : discarding !== null ? (
            <div className="reason">
              <label className="reason-label" htmlFor="discard">Why discard it (optional)</label>
              <textarea id="discard" value={discarding} autoFocus onChange={(e) => { setDiscarding(e.target.value); }}></textarea>
              <div className="sel-actions">
                <button type="button" className="j-out" onClick={() => { setDiscarding(null); }}>Cancel</button>
                <button type="button" className="j-outv" disabled={held} onClick={() => { onDiscard(discarding); }}>Discard</button>
              </div>
            </div>
          ) : (
            <div className="sel-actions">
              {work.id === null ? null : <button type="button" className="j-out ed-left" disabled={held} onClick={() => { setDiscarding(''); }}>Discard</button>}
              <button type="button" className="j-out" disabled={held || draft === null || !isDirty(work)} onClick={() => { if (draft !== null) onSave(draft); }}>Save</button>
              <button type="button" className="j-outv" disabled={held || draft === null} onClick={() => { if (draft !== null) onSubmit(draft); }}>Submit</button>
            </div>
          )}
        </article>
      </aside>
    </>
  );
}
