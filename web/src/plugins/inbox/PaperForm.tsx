import type { ReactNode } from 'react';
import { formatAmount, isZero, type Amount } from '../../core/format';
import { CrossIcon, EqualsIcon, LikeIcon, MeetIcon, NotEqualsIcon, PlusIcon } from '../../core/icons';
import { Combo } from '../../core/journal/Combo';
import { asRead, Cell } from '../../core/journal/DraftEditor';
import { accountText, newItem, type Form, type Option, type Template, type TypedItem, type TypedTemplate } from '../../core/journal/draft';
import { amountArg, dateArg } from '../../core/journal/JournalList';
import type { Line } from '../../core/journal/rows';
import { isInvoice, isLike, kindName, toKind, totalMatches, type Typed } from './desk';
import { sayDb, tr } from '../../core/lang';

/** C6.48: core.template_check(). */
export type Preview = { debit: Amount; credit: Amount; balanced: boolean; lines: Line[] };

const FORM = 'paper-form';

function Side({ name, lines }: { name: string; lines: { no: string; label: string; amount: string }[] }) {
  return (
    <div><em>{name}</em>{lines.map((l, i) => (
      <div key={i} className="ib-l"><span><b>{l.no}</b><small title={l.label}>{l.label}</small></span><strong>{l.amount}</strong></div>
    ))}</div>
  );
}

/** F2.10: the draft as the T it books: its lines as the database gives them, or the accounts its kind takes while it cannot. */
function Lines({ kind, form, preview, fresh }: { kind: Template; form: Form; preview: Preview | null; fresh: boolean }) {
  const waiting = (nos: string[]) => nos.map((no) => ({ no, label: form.accounts.find((a) => a.number === no)?.label ?? '', amount: '' }));
  const side = (s: 'debit' | 'credit') => (preview
    ? preview.lines.filter((l) => !isZero(l[s])).map((l) => ({ no: l.account_no, label: l.account, amount: formatAmount(l[s]) }))
    : waiting(kind[s]));
  return (
    <div className={`ib-t${preview ? '' : ' none'}${preview && !fresh ? ' ed-old' : ''}`} role="group" aria-label={tr('Lines of the draft')}>
      <Side name={tr('Debit')} lines={side('debit')} /><i aria-hidden="true"></i><Side name={tr('Credit')} lines={side('credit')} />
    </div>
  );
}

/** F2.28: the draft of a paper, typed in its own card. */
export function PaperForm({ typed, kinds, form, preview, fresh, shake, children, onTyped, onSupplier, onNewSupplier, onMake }: {
  typed: Typed; kinds: Template[]; form: Form; preview: Preview | null; fresh: boolean; shake: boolean; children: ReactNode;
  onTyped: (f: (t: Typed) => Typed) => void; onSupplier: (id: string) => void; onNewSupplier: (name: string) => void; onMake: () => void;
}) {
  const { step } = typed;
  const kind = kinds.find((k) => k.code === step.code);
  if (!kind) return null;
  const change = (more: Partial<TypedTemplate>) => { onTyped((t) => ({ ...t, step: { ...t.step, ...more } })); };
  const changeItem = (key: number, more: Partial<TypedItem>) => {
    onTyped((t) => ({ ...t, step: { ...t.step, items: t.step.items.map((i) => (i.key === key ? { ...i, ...more } : i)) } }));
  };
  const parties: Option[] = form.parties.filter((p) => kind.party === 'any' || p.kind === 'both' || p.kind === kind.party)
    .map((p) => ({ id: p.id, text: p.name, ...(p.ice ? { hint: p.ice } : {}) }));
  const taxes: Option[] = form.tax_codes.map((c) => ({ id: c.code, text: c.code, hint: sayDb(c.label) }));
  const under = (prefix: string): Option[] => form.accounts.filter((a) => a.number.startsWith(prefix)).map((a) => ({ id: a.number, text: accountText(a.number, a.label) }));
  const journals = form.journals.filter((j) => j.kind === kind.kind);
  const who = kind.party === 'customer' ? tr('Customer') : kind.party === 'supplier' ? tr('Supplier') : tr('Party');

  return (
    <article className={shake ? 'ib-card nope' : 'ib-card'} aria-label={tr('Draft')}>
      <form id={FORM} onSubmit={(e) => { e.preventDefault(); onMake(); }}>
        <div className="ib-kinds" role="group" aria-label={tr('How it was bought')}>
          {kinds.map((k) => (
            <button key={k.code} type="button" aria-pressed={k.code === kind.code} onClick={() => { onTyped((t) => ({ ...toKind(t, k, form), chosen: true })); }}>{kindName(k)}</button>
          ))}
        </div>
        {kind.party === null ? null : (
          <div className="ib-row"><Cell label={who} size="ed-w">{(id) => (
            <Combo id={id} className="ed-pick" value={step.party} options={parties} placeholder={tr('Name or ICE')} add={{ label: kind?.party === 'customer' ? tr('New customer') : kind?.party === 'supplier' ? tr('New supplier') : tr('New party'), onAdd: onNewSupplier }}
              onChange={(party) => { change({ party }); if (party.id !== null && party.id !== step.party.id) onSupplier(party.id); }} />)}</Cell></div>
        )}
        <div className="ib-row">
          <Cell label={tr('Date')} size="ib-d">{(id) => (
            <input id={id} value={step.date} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} aria-invalid={dateArg(step.date) === undefined && step.date.length >= 10}
              onChange={(e) => { change({ date: e.target.value }); }} />)}</Cell>
          <Cell label={tr('Paper number')} size="ib-n">{(id) => <input id={id} value={step.piece} onChange={(e) => { change({ piece: e.target.value }); }} />}</Cell>
          <Cell label={tr('What for')} size="ed-w">{(id) => <input id={id} value={step.label} onChange={(e) => { change({ label: e.target.value }); }} />}</Cell>
        </div>
        {/* F4.11: an invoice's draft goes in its template's journal, so none is asked for */}
        {journals.length > 1 && !isInvoice(kind) ? (
          <div className="ib-row"><Cell label={tr('Journal')} size="ed-w">{(id) => (
            <select id={id} value={step.journal} onChange={(e) => { change({ journal: e.target.value }); }}>
              {journals.map((j) => <option key={j.code} value={j.code}>{sayDb(j.label)}</option>)}
            </select>)}</Cell></div>
        ) : null}
        {step.items.map((i, n) => (
          <div key={i.key} className="ib-row" role="group" aria-label={tr`Amount ${n + 1}`}>
            {kind.accounts.map((a) => (
              <Cell key={a.param} label={a.param === 'expense' ? tr('Expense account') : tr('Account')} size="ed-w">{(id) => (
                <Combo id={id} className="ed-pick" value={i.accounts[a.param] ?? { text: '', id: null }} options={under(a.prefix)} placeholder={tr('Number or name')}
                  onChange={(c) => {
                    // F2.9: an account typed by hand is no more the suggestion's to take back
                    onTyped((t) => ({ ...t, like: n === 0 && t.like ? { ...t.like, filled: false } : t.like }));
                    changeItem(i.key, { accounts: { ...i.accounts, [a.param]: c } });
                  }} />)}</Cell>
            ))}
            <Cell label={kind.items ? tr('Before TVA') : tr('Amount')} size={kind.accounts.length ? 'ib-a' : 'ed-w'}>{(id) => (
              <input id={id} className="ib-r" value={i.amount} inputMode="decimal" placeholder="0,00" aria-invalid={amountArg(i.amount) === undefined}
                onChange={(e) => { changeItem(i.key, { amount: e.target.value }); }} onBlur={() => { changeItem(i.key, { amount: asRead(i.amount) }); }} />)}</Cell>
            {kind.tva ? <Cell label="TVA" size="ib-v">{(id) => <Combo id={id} className="ed-pick" value={i.tax} options={taxes} onChange={(tax) => { changeItem(i.key, { tax }); }} />}</Cell> : null}
            {step.items.length > 1 ? (
              <button type="button" className="ed-x" aria-label={tr`Remove amount ${n + 1}`} onClick={() => { change({ items: step.items.filter((x) => x.key !== i.key) }); }}><CrossIcon /></button>
            ) : null}
          </div>
        ))}
        {kind.items ? <button type="button" className="t-link ib-more" onClick={() => { change({ items: [...step.items, newItem(kind, form)] }); }}><PlusIcon />{tr('Another amount')}</button> : null}
        <Lines kind={kind} form={form} preview={preview} fresh={fresh} />
        {children}
      </form>
    </article>
  );
}

/** The round mark on the seam: in sync, out of sync, or nothing to compare yet. */
export function Mark({ is, label }: { is: 'same' | 'differs' | 'waits'; label: string }) {
  return (
    <>
      <span className={`ib-mark ${is}`} aria-hidden="true">{is === 'differs' ? <NotEqualsIcon size={22} /> : <EqualsIcon size={22} stroke="2.4" />}</span>
      <span className={is === 'differs' ? 'ib-say differs' : 'ib-say'} role="status">{label}</span>
    </>
  );
}

/** F2.29: the seam between the paper and its draft: the paper's own total against the draft's, then the draft itself. */
export function Seam({ typed, kind, preview, fresh, ready, busy, children, onTyped }: {
  typed: Typed; kind: Template; preview: Preview | null; fresh: boolean; ready: boolean; busy: boolean; children: ReactNode; onTyped: (f: (t: Typed) => Typed) => void;
}) {
  const matches = fresh && ready ? totalMatches(typed.total, preview?.credit ?? null) : null;
  const like = isLike(typed) ? typed.like : null;
  const say = matches === true ? tr('Totals match') : matches === false ? tr('Totals differ')
    : kind.party !== null && typed.step.party.id === null ? tr('Who sent it?') : !ready || preview === null ? tr('Still to type') : tr('Total not checked');
  return (
    <>
      <Mark is={matches === null ? 'waits' : matches ? 'same' : 'differs'} label={say} />
      <div className="f ib-total">
        <label htmlFor="paper-total">{tr('Total on the paper')}</label>
        <input id="paper-total" form={FORM} value={typed.total} inputMode="decimal" placeholder="0,00" aria-invalid={amountArg(typed.total) === undefined}
          onChange={(e) => { const total = e.target.value; onTyped((t) => ({ ...t, total })); }} onBlur={() => { onTyped((t) => ({ ...t, total: asRead(t.total) })); }} />
      </div>
      {like ? (
        <span className="ib-like" title={tr`Same template as ${like.n} of your last 3 from this supplier`}><LikeIcon />{like.n === 3 ? tr('like last 3') : tr`like ${like.n} before`}</span>
      ) : null}
      <button type="submit" form={FORM} className="ib-act" disabled={!ready || busy}><MeetIcon />{tr('Make the draft')}</button>
      {children}
    </>
  );
}
