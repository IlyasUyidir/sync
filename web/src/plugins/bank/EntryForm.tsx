import { useMemo, useState } from 'react';
import type { Said } from '../../core/api/action';
import { useRpc } from '../../core/api/useRpc';
import { Combo } from '../../core/journal/Combo';
import { Cell } from '../../core/journal/DraftEditor';
import { accountText, NONE, type Chosen, type Form, type Option } from '../../core/journal/draft';
import { LineRows, type Line } from '../../core/journal/rows';
import { useCheck } from '../../core/journal/useCheck';
import { Refusal } from '../../core/Pages';
import type { StatementRow } from './types';

/** F5.45: bank.line_entry(): `draft`, as core.draft_save takes it. */
type Told = { needs_party: boolean; draft: unknown; lines: Omit<Line, 'label'>[] };

/** F5.45: an entry for a line nothing explains: the account it goes to, whose, its TVA; the bank's side is known already. */
export function EntryForm({ r, busy, refused, onSend, onLeave }: { r: StatementRow; busy: boolean; refused: Said | null; onSend: (draft: unknown) => void; onLeave: () => void }) {
  const form = useRpc<Form>('core', 'draft_form');
  if (!form) return <section className="bk-form" aria-busy="true" aria-label="Opening"></section>;
  return <Fields r={r} form={form} busy={busy} refused={refused} onSend={onSend} onLeave={onLeave} />;
}

function Fields({ r, form, busy, refused, onSend, onLeave }: { r: StatementRow; form: Form; busy: boolean; refused: Said | null; onSend: (draft: unknown) => void; onLeave: () => void }) {
  const accounts = useMemo<Option[]>(() => form.accounts.map((a) => ({ id: a.number, text: accountText(a.number, a.label) })), [form]);
  const parties = useMemo<Option[]>(() => form.parties.map((p) => ({ id: p.id, text: p.name })), [form]);
  const taxes = useMemo<Option[]>(() => form.tax_codes.map((c) => ({ id: c.code, text: c.code, hint: c.label })), [form]);
  // F5.44: what a line like it went to
  const like = r.match?.kind === 'like' ? r.match : null;
  const pick = (list: Option[], id: string | null | undefined): Chosen => list.find((o) => o.id === id) ?? NONE;
  const [account, setAccount] = useState<Chosen>(() => pick(accounts, like?.account_no));
  const [party, setParty] = useState<Chosen>(() => pick(parties, like?.party_id));
  const [tax, setTax] = useState<Chosen>(() => pick(taxes, like?.tax_code));
  const [label, setLabel] = useState(r.label);
  const needs = form.accounts.find((a) => a.number === account.id)?.needs_party ?? false;
  const taxed = account.id !== null && /^[67]/.test(account.id);
  const whole = account.id !== null && (!needs || party.id !== null) && (!taxed || tax.text.trim() === '' || tax.id !== null);
  const args = account.id === null ? null : { statement_line_id: r.id, account_no: account.id, party_id: needs ? party.id : null, tax_code: taxed ? tax.id : null, label };
  const check = useCheck<Told>('line_entry', args ? JSON.stringify(args) : null, busy, 'bank');
  const told = args ? check.answer : null;
  const why = refused ?? check.refused;
  return (
    <form className="bk-form" aria-label={`Entry for ${r.label}`} onSubmit={(e) => { e.preventDefault(); if (whole && told && check.fresh && !busy) onSend(told.draft); }}>
      <div className="bk-fields">
        <Cell label="Account" size="ed-w">{(id) => <Combo id={id} className="ed-pick" value={account} options={accounts} autoFocus={account.id === null} placeholder="6147 or bank" onChange={setAccount} />}</Cell>
        {needs ? <Cell label="Whose" size="ed-w">{(id) => <Combo id={id} className="ed-pick" value={party} options={parties} onChange={setParty} />}</Cell> : null}
        {taxed ? <Cell label="TVA in it" size="ed-s">{(id) => <Combo id={id} className="ed-pick" value={tax} options={taxes} placeholder="none" onChange={setTax} />}</Cell> : null}
        <Cell label="Label" size="ed-w">{(id) => <input id={id} value={label} onChange={(e) => { setLabel(e.target.value); }} />}</Cell>
      </div>
      {told ? <div className={check.fresh ? 'bk-t' : 'bk-t ed-old'}><LineRows lines={told.lines.map((l) => ({ ...l, label: null }))} /></div> : null}
      {why ? <Refusal sentence={why.sentence} code={why.code} /> : null}
      <div className="bk-ends">
        <button type="button" className="j-out" onClick={onLeave}>Cancel</button>
        <button type="submit" className="bk-act" disabled={!whole || told === null || !check.fresh || check.refused !== null || busy}>Submit the entry</button>
      </div>
    </form>
  );
}
