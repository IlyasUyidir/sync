import { useMemo, useState } from 'react';
import type { Said } from '../../core/api/action';
import { useRpc } from '../../core/api/useRpc';
import { centsForDrawing, formatAmount, formatDate, isZero, type Amount } from '../../core/format';
import { Combo } from '../../core/journal/Combo';
import { NONE, type Chosen, type Form, type Option } from '../../core/journal/draft';
import { useCheck } from '../../core/journal/useCheck';
import { keep } from '../../core/kept';
import { Refusal } from '../../core/Pages';
import { vars } from '../../core/page/stage';
import { fit, written } from './desk';
import type { Row, StatementRow } from './types';
import { sayDb, tr } from '../../core/lang';

type Booked = { account_no: string; account: string; tax_code: string | null; debit: Amount; credit: Amount };
/** F5.45: bank.line_entry(): `draft`, as core.draft_save takes it. */
type Told = { needs_party: boolean; draft: unknown; lines: Booked[] };

type Props = { r: StatementRow; near: Row[]; bank: string; busy: boolean; refused: Said | null; onSend: (draft: unknown) => void; onLeave: () => void };

type Typed = { account: Chosen; party: Chosen; tax: string | null; label: string };
/** What is typed for a line of the statement, by its id. */
export const entries = keep<Typed>();

/** F5.45: an entry for a line nothing explains: the bank's side is known already; the other is cut out beside it as it is typed. */
export function EntryDesk(p: Props) {
  const form = useRpc<Form>('core', 'draft_form');
  return form ? <Fields form={form} {...p} /> : <section className="st-card bk-entry" aria-busy="true" aria-label={tr('Opening')}></section>;
}

const TALL = 288;
/** The TVA's part of the block, tall enough to read. */
const taxHeight = (tax: Amount, whole: Amount) => { const [t, w] = [Number(centsForDrawing(tax)), Math.abs(Number(centsForDrawing(whole)))]; return Math.max(66, Math.round((TALL * t) / Math.max(w, 1))); };
const amountOf = (l: Booked) => (isZero(l.debit) ? l.credit : l.debit);
/** TVA 20 % is one of the usual rates; the others are in a list. */
const usual = (label: string) => /^TVA (\d+ %)$/.exec(label)?.[1] ?? null;

function Fields({ form, r, near, bank, busy, refused, onSend, onLeave }: Props & { form: Form }) {
  const accounts = useMemo<Option[]>(() => form.accounts.map((a) => ({ id: a.number, text: a.number, hint: a.label })), [form]);
  const parties = useMemo<Option[]>(() => form.parties.map((p) => ({ id: p.id, text: p.name })), [form]);
  // F5.44: what a line like it went to
  const like = r.match?.kind === 'like' ? r.match : null;
  const pick = (list: Option[], id: string | null | undefined): Chosen => list.find((o) => o.id === id) ?? NONE;
  const key = String(r.id);
  const was = entries.use().get(key);
  const [typed, setTyped] = useState<Typed>(() => was ?? { account: pick(accounts, like?.account_no), party: pick(parties, like?.party_id), tax: like?.tax_code ?? null, label: written(r.label) });
  const { account, party, tax, label } = typed;
  const change = (more: Partial<Typed>) => { const next = { ...typed, ...more }; setTyped(next); entries.change(key, () => next, next); };
  const known = form.accounts.find((a) => a.number === account.id);
  const needs = known?.needs_party ?? false;
  const taxed = account.id !== null && /^[67]/.test(account.id);
  const whole = account.id !== null && (!needs || party.id !== null);
  const args = account.id === null ? null : { statement_line_id: r.id, account_no: account.id, party_id: needs ? party.id : null, tax_code: taxed ? tax : null, label };
  const check = useCheck<Told>('line_entry', args ? JSON.stringify(args) : null, busy, 'bank', 150);
  const told = args ? check.answer : null;
  const why = refused ?? check.refused;
  const mine = (told?.lines ?? []).filter((l) => l.account_no !== bank);
  const [main, vat] = [mine.find((l) => l.account_no === account.id) ?? mine[0], mine.find((l) => l.account_no !== account.id && l.tax_code !== null)];
  const rates = form.tax_codes.flatMap((c) => { const name = usual(c.label); return name ? [{ code: c.code, name }] : []; }).sort((a, b) => parseInt(a.name, 10) - parseInt(b.name, 10));
  const others = form.tax_codes.filter((c) => usual(c.label) === null);
  const other = others.some((c) => c.code === tax);
  const taxName = (code: string | null) => { const l = form.tax_codes.find((c) => c.code === code)?.label ?? ''; return usual(l) ? l : tr`TVA ${code ?? ''}`; };
  const amount = formatAmount(r.amount, true);
  const even = whole && told !== null && check.refused === null;
  const sum = main ? formatAmount(amountOf(main)) : '\u00a0';
  return (
    <form className="st-card bk-entry" aria-label={tr`Entry for ${r.label}`} onSubmit={(e) => { e.preventDefault(); if (even && check.fresh && !busy) onSend(told.draft); }}>
      <i className="bk-mid-line" aria-hidden="true"></i>
      <h2 className="left">{tr('Statement')}</h2><h2 className="right">{tr('Your books')}</h2>
      <div className="bk-cutting">
        <div className="bk-why">{why ? <Refusal sentence={why.sentence} code={why.code} /> : null}</div>
        <div className="bk-block ink"><span><span>{formatDate(r.date)}</span><b>{r.label}</b></span><strong className={fit(amount, 9, 12)}>{amount}</strong></div>
        <span className={even ? 'bk-knot even' : 'bk-knot ne'} role="img" aria-label={even ? tr('In sync') : tr('Out of sync')}>{even ? '=' : '≠'}</span>
        <div className={check.fresh || !args ? 'bk-halves' : 'bk-halves old'}>
          {main ? <div className="bk-block half main"><span title={main.account}>{`${main.account_no} ${main.account}`}</span><strong className={fit(sum, 12, 15)}>{sum}</strong></div>
            : <div className="bk-block half asks"><span>{tr('Which account?')}</span></div>}
          {main && vat ? <div className="bk-block half vat" ref={vars({ '--h': `${taxHeight(amountOf(vat), r.amount)}px` })}><span>{`${vat.account_no} ${taxName(vat.tax_code)}`}</span><strong>{formatAmount(amountOf(vat))}</strong></div> : null}
        </div>
        <div className="bk-typing">
          <label htmlFor="bk-acc">{tr('Account')}</label>
          <Combo id="bk-acc" className="bk-line bk-no" value={account} options={accounts} autoFocus={account.id === null} onChange={(x) => { change({ account: x }); }} />
          <span className={known || account.text.trim() === '' ? 'bk-named' : 'bk-named wrong'}>{known?.label ?? (account.text.trim() === '' ? '' : tr('No account by that number'))}</span>
          <span className="st-gap"></span>
          {needs ? <><label htmlFor="bk-whose">{tr('Whose')}</label><Combo id="bk-whose" className="bk-line bk-word" value={party} options={parties} onChange={(x) => { change({ party: x }); }} /></> : null}
          {taxed ? <><span id="bk-tva">{tr('TVA in it')}</span>
            <div className="bk-rates" role="group" aria-labelledby="bk-tva">
              <button type="button" aria-pressed={tax === null} onClick={() => { change({ tax: null }); }}>{tr('None')}</button>
              {rates.map((c) => <button key={c.code} type="button" aria-pressed={tax === c.code} onClick={() => { change({ tax: c.code }); }}>{c.name}</button>)}
              {others.length ? <select aria-label={tr('Another TVA code')} className={other ? 'on' : undefined} value={other ? tax ?? '' : ''} onChange={(e) => { if (e.target.value !== '') change({ tax: e.target.value }); }}>
                <option value="" hidden>{tr('Other')}</option>{others.map((c) => <option key={c.code} value={c.code}>{`${c.code}, ${sayDb(c.label)}`}</option>)}</select> : null}
            </div></> : null}
          <span className="st-gap"></span>
          <label htmlFor="bk-label">{tr('Label')}</label>
          <input id="bk-label" className="bk-line bk-word" value={label} onChange={(e) => { change({ label: e.target.value }); }} />
        </div>
      </div>
      <div className="bk-send"><span><button type="submit" className="st-v" disabled={!even || !check.fresh || busy}>{tr('Submit the entry')}</button><button type="button" className="st-o" onClick={() => { entries.drop(key); onLeave(); }}>{tr('Cancel')}</button></span></div>
      <div className="bk-near">{near.map((n) => <Near key={`${n.side}${n.id}`} r={n} />)}</div>
    </form>
  );
}

/** A line beside the one being written, to know where it stands. */
function Near({ r }: { r: Row }) {
  const amount = formatAmount(r.amount, true);
  const said = (date: string, name: string) => <div><span>{date}</span><p><span>{name}</span><b>{amount}</b></p></div>;
  const m = r.side === 'statement' ? r.match : null;
  const likely = m?.kind === 'entry' || m?.kind === 'draft';
  return (
    <div className="bk-near-row">
      {r.side === 'statement' ? said(formatDate(r.date), r.label) : <div><em>{tr('Not on the statement yet')}</em></div>}
      <span className={likely || r.side === 'books' ? 'bk-dot-mark asks' : 'bk-dot-mark ne'} aria-hidden="true">{likely || r.side === 'books' ? '?' : '≠'}</span>
      {r.side === 'books' ? said(formatDate(r.date), r.ref) : m?.kind === 'entry' ? said(formatDate(m.date), m.ref) : m?.kind === 'draft' ? said(tr`${formatDate(m.date)}, draft`, m.ref ?? m.label)
        : <div><em>{m?.kind === 'invoice' ? tr`Pays ${m.ref}` : tr('Nothing in your books')}</em></div>}
    </div>
  );
}
