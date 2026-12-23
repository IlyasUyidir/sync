import { useEffect, useId, useRef, useState } from 'react';
import { useNavigate } from 'react-router';
import { said, type Said } from '../../core/api/action';
import { currentEpoch, rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { showBar, useBar } from '../../core/bar';
import { formatAmount, formatDate, type Amount, type IsoDate } from '../../core/format';
import { give } from '../../core/hand';
import { SearchIcon } from '../../core/icons';
import { useCheck } from '../../core/journal/useCheck';
import { Refusal } from '../../core/Pages';
import { rail, SCREENS, SETTINGS, type Screen } from '../../core/routes';
import { useAuth, type Session } from '../../core/session/session';
import { EXAMPLES, key, parse, type Action, type Words } from './grammar';
import './cmd.css';

type Candidate = { id: string; name: string; kind: string; ice: string | null; city: string | null; exact: boolean };
type Proposal = { action: Action; template: string | null; amount: Amount; date: IsoDate; cash: boolean; code: string | null; readings: { party_text: string; amount: Amount; party_candidates: Candidate[] }[] };
type Hit = { kind: 'entry' | 'invoice' | 'party' | 'account'; id: string; label: string; detail: string | null };
type Match = { id: string; reference: string; due_date: IsoDate; open_amount: Amount };
type Party = { id: string; name: string };
type Option = { key: string; label: string; detail?: string | undefined; group?: string; go: () => void };
/** F10.11: a payment whose party is chosen, and what is open for it. */
type Paying = { p: Proposal; party: Party; amount: Amount; matches: Match[]; open: string[] };

const VERBS: Record<Action, string> = { supplier_payment: 'Pay', customer_payment: 'Received from', bank_fee: 'Bank fee', sale_invoice: 'Invoice' };
const GROUPS: Record<Hit['kind'], string> = { entry: 'Entries', invoice: 'Invoices', party: 'Customers and suppliers', account: 'Accounts' };

/** F10.14: the command that waits while its party is added. */
let waiting: { text: string; party: Party } | null = null;

// what is asked for a line is of no use once another is typed or the bar is closed
let turn = 0;
const drop = () => { turn += 1; };

/** F10.1: ⌘K or Ctrl K, on every page. */
export function CommandBar() {
  const open = useBar();
  const auth = useAuth();
  useEffect(() => {
    const press = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'k') { e.preventDefault(); showBar(!open); }
    };
    document.addEventListener('keydown', press);
    return () => { document.removeEventListener('keydown', press); };
  }, [open]);
  const session = auth.kind === 'in' ? auth.session : null;
  return open ? <Bar key={session?.role ?? 'out'} session={session} /> : null;
}

function Bar({ session }: { session: Session | null }) {
  const navigate = useNavigate();
  const list = useId();
  const box = useRef<HTMLDivElement>(null);
  // F10.14: its party added, whatever it was named in the end, the command goes on with it
  const [resumed] = useState(waiting);
  const [text, setText] = useState(waiting?.text ?? '');
  const [at, setAt] = useState(0);
  const [paying, setPaying] = useState<Paying | null>(null);
  const [state, setState] = useState<{ busy: boolean; refused: Said | null }>({ busy: false, refused: null });
  const role = session?.role;
  const commands = role === 'accountant';
  const books = commands || role === 'finance_manager' || role === 'auditor';
  const words = useRpc<Words>('cmd', 'words', commands ? undefined : null);
  const epoch = currentEpoch();

  // the page behind keeps its place, and the control that had the focus takes it back
  useEffect(() => {
    const before = document.activeElement;
    waiting = null;
    return () => { if (before instanceof HTMLElement && before.isConnected) before.focus(); };
  }, []);

  const parsed = !books || (commands && !words) ? { kind: 'empty' as const } : commands && words ? parse(text, words) : text.trim() === '' ? { kind: 'empty' as const } : { kind: 'search' as const, text: text.trim() };
  // F10.7; the bar reads, and never writes (F10.2)
  const command = parsed.kind === 'command' ? parsed : null;
  const proposed = useCheck<Proposal>('propose', command ? JSON.stringify({ action: command.action, party_text: command.party_text, amount: command.amount, date: command.date, cash: command.cash, code: command.code }) : null, false, 'cmd');
  const found = useCheck<Hit[]>('search', parsed.kind === 'search' ? JSON.stringify({ text: parsed.text }) : null, false, 'cmd');
  const proposal = command && proposed.fresh ? proposed.answer : null;
  const hits = parsed.kind === 'search' && found.fresh ? found.answer ?? [] : [];

  const leave = (path: string, to?: unknown) => { showBar(false); void navigate(path, to === undefined ? {} : { state: to }); };
  useEffect(() => drop, []);
  const ask = (call: (live: () => boolean) => Promise<void>) => {
    if (state.busy) return;
    drop();
    const mine = turn;
    const live = () => mine === turn && epoch === currentEpoch();
    setState({ busy: true, refused: null });
    call(live).then(() => { if (live()) setState({ busy: false, refused: null }); }, (e: unknown) => { if (live()) setState({ busy: false, refused: said(e, 'No answer from the server') }); });
  };

  // F10.12
  const toPayment = (x: Paying, chosen: string | null) => {
    const invoice = chosen ?? x.open[0];
    if (invoice === undefined) return;
    const amount = formatAmount(x.amount);
    give({ to: 'payment', invoice, amount, date: formatDate(x.p.date), cash: x.p.cash, lines: Object.fromEntries(x.open.map((id) => [id, { pay: id === chosen, amount: id === chosen ? amount : null }])) });
    leave('/invoices');
  };
  const choose = (p: Proposal, party: Party, amount: Amount) => {
    if (p.action === 'sale_invoice') { give({ to: 'sale', party: { id: party.id, text: party.name }, amount: formatAmount(amount), code: p.code }); leave('/invoices'); return; }
    ask(async (live) => {
      const [matches, open] = await Promise.all([rpc<Match[]>('cmd', 'payment_candidates', { action: p.action, party_id: party.id, amount: String(amount) }), rpc<string[]>('cmd', 'open_invoices', { action: p.action, party_id: party.id })]);
      const x = { p, party, amount, matches, open };
      if (!live()) return;
      // F10.11: with none of that amount, the form opens with none picked
      if (open.length && !matches.length) toPayment(x, null); else { setPaying(x); setAt(0); }
    });
  };
  const place = (h: Hit) => {
    if (h.kind === 'account') { give({ to: 'account', number: h.id, label: h.label.slice(h.id.length + 1) }); leave('/reports'); return; }
    if (h.kind === 'party') {
      if (role && SETTINGS[role]?.includes('parties')) { give({ to: 'party', id: h.id, name: h.label }); leave('/settings/parties'); } else leave('/invoices');
      return;
    }
    ask(async (live) => {
      const to = await rpc<{ row: string; date: IsoDate } | { invoice: string } | null>('cmd', 'place', { kind: h.kind, id: h.id });
      if (to && live()) leave('invoice' in to ? '/invoices' : '/journal', to);
    });
  };

  const options: Option[] = [];
  let line = '';
  if (paying) {
    line = `${VERBS[paying.p.action]} ${paying.party.name}, ${formatAmount(paying.amount)}, on ${formatDate(paying.p.date)}${paying.p.cash ? ', in cash' : ''}`;
    for (const m of paying.matches) options.push({ key: m.id, label: m.reference, detail: `${formatAmount(m.open_amount)} open, due ${formatDate(m.due_date)}`, group: 'It pays', go: () => { toPayment(paying, m.id); } });
    if (paying.open.length) options.push({ key: 'other', label: 'Another invoice, or several', detail: 'Picked on the next page', group: 'It pays', go: () => { toPayment(paying, null); } });
    else options.push({ key: 'hand', label: 'Write it by hand in the Journal', detail: `${paying.party.name} has no open invoice`, go: () => {
      give({ to: 'template', code: paying.p.template ?? '', date: formatDate(paying.p.date), amount: formatAmount(paying.amount), party: { id: paying.party.id, text: paying.party.name } });
      leave('/journal');
    } });
  } else if (proposal) {
    if (proposal.action === 'bank_fee') options.push({ key: 'fee', label: `Bank fee of ${formatAmount(proposal.amount)} before TVA`, detail: `on ${formatDate(proposal.date)}`, go: () => {
      give({ to: 'template', code: 'BANK_FEE', date: formatDate(proposal.date), amount: formatAmount(proposal.amount), party: null });
      leave('/journal');
    } });
    for (const [n, r] of proposal.readings.entries()) {
      const added = n === 0 && resumed?.text === text ? resumed.party : null;
      const known = added && !r.party_candidates.some((c) => c.id === added.id);
      const what = `${VERBS[proposal.action]}, ${formatAmount(r.amount)}${proposal.action === 'sale_invoice' ? ` before TVA${proposal.code ? `, ${proposal.code}` : ''}` : `, on ${formatDate(proposal.date)}${proposal.cash ? ', in cash' : ''}`}`;
      if (known) options.push({ key: `${r.party_text}|${added.id}`, label: added.name, detail: 'Just added', group: what, go: () => { choose(proposal, added, r.amount); } });
      for (const c of r.party_candidates) options.push({ key: `${r.party_text}|${c.id}`, label: c.name, detail: [c.city, c.ice ? `ICE ${c.ice}` : null].filter(Boolean).join(', ') || undefined, group: what, go: () => { choose(proposal, c, r.amount); } });
      const kind = proposal.action === 'supplier_payment' ? 'supplier' as const : 'customer' as const;
      if (r.party_candidates.length === 0 && !known) options.push({ key: `new|${r.party_text}`, label: `Add “${r.party_text}” as a ${kind}`, detail: 'Then the command goes on', group: what, go: () => {
        const was = text;
        give({ to: 'new-party', kind, name: r.party_text, then: (id, name) => { waiting = { text: was, party: { id, name } }; showBar(true); } });
        leave('/settings/parties');
      } });
    }
  } else if (session && role && parsed.kind !== 'command' && parsed.kind !== 'part') {
    for (const h of hits) options.push({ key: `${h.kind}|${h.id}`, label: h.label, detail: h.detail ?? undefined, group: GROUPS[h.kind], go: () => { place(h); } });
    // F10.15, F10.16: the pages, by name; TVA and Settings are off the rail (F1.6)
    const pages: Screen[] = [...rail(role), ...(role === 'accountant' || role === 'finance_manager' ? ['tva', 'settings'] as const : [])];
    const q = key(text);
    for (const s of pages) if (key(SCREENS[s].label).includes(q)) options.push({ key: s, label: SCREENS[s].label, group: 'Pages', go: () => { leave(SCREENS[s].path); } });
  }
  const on = Math.min(at, options.length - 1);
  const refused = state.refused ?? (command && proposed.refused) ?? (parsed.kind === 'search' ? found.refused : null);
  const waits = state.busy || (command !== null && !proposed.fresh) || (parsed.kind === 'search' && !found.fresh);
  const type = (v: string) => { drop(); setText(v); setAt(0); setPaying(null); setState({ busy: false, refused: null }); };
  const press = (e: React.KeyboardEvent) => {
    if (e.key === 'Escape') { e.preventDefault(); if (paying) setPaying(null); else showBar(false); return; }
    if (e.key === 'Enter') { e.preventDefault(); if (!waits) options[on]?.go(); return; }
    if (e.key === 'Tab') { e.preventDefault(); return; }
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
    e.preventDefault();
    if (options.length) setAt((on + (e.key === 'ArrowDown' ? 1 : options.length - 1)) % options.length);
  };
  useEffect(() => { box.current?.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: 'nearest' }); }, [on]);

  return (
    <div className="cb-back" onMouseDown={(e) => { if (e.target === e.currentTarget) showBar(false); }}>
      <div className="cb" role="dialog" aria-modal="true" aria-label="Search or do anything" ref={box} onKeyDown={press}>
        <div className="cb-in"><SearchIcon />
          <input autoFocus value={text} role="combobox" aria-expanded={options.length > 0} aria-controls={list} aria-activedescendant={options[on] ? `${list}-${on}` : undefined} aria-label="Search or do anything" autoComplete="off" spellCheck={false}
            placeholder={commands ? 'Search, or write what happened' : session ? 'Search' : 'Sign in first'} onChange={(e) => { type(e.target.value); }} />
          <kbd>esc</kbd></div>
        {line ? <p className="cb-line">{line}</p> : null}
        {refused && !waits ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
        {parsed.kind === 'part' ? <p className="cb-line">{`Write it like: ${EXAMPLES[parsed.action]}`}<small>SYNC-CMD-02</small></p> : null}
        <div className={waits ? 'cb-list old' : 'cb-list'} role="listbox" id={list} aria-label="What it can be" aria-busy={waits}>{options.map((o, n) => (
          <div key={o.key} role="presentation">
            {o.group !== undefined && o.group !== options[n - 1]?.group ? <div className="cb-group" role="presentation">{o.group}</div> : null}
            <div id={`${list}-${n}`} role="option" aria-selected={n === on} className="cb-o" onMouseMove={() => { if (n !== on) setAt(n); }} onClick={() => { if (!waits) o.go(); }}><b>{o.label}</b>{o.detail ? <span>{o.detail}</span> : null}</div>
          </div>
        ))}</div>
        {session && parsed.kind === 'search' && !waits && !refused && options.length === 0 ? <p className="cb-line">Nothing found.</p> : null}
        {commands && parsed.kind === 'empty' ? <div className="cb-ex" aria-label="Examples">{Object.values(EXAMPLES).map((x) => <button key={x} type="button" tabIndex={-1} onClick={() => { type(x); box.current?.querySelector('input')?.focus(); }}>{x}</button>)}</div> : null}
      </div>
    </div>
  );
}
