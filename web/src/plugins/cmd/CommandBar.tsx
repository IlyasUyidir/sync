import { useEffect, useId, useRef, useState, type ReactNode } from 'react';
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
import { formsIn, key, parse, type Action, type Words } from './grammar';
import { chosenOf, OTHERS, says, type Candidate, type Choice, type Hit, type Reading } from './slip';
import './cmd.css';
import { msg, tr, useLang } from '../../core/lang';

type Proposal = { action: Action; template: string | null; amount: Amount; date: IsoDate; cash: boolean; code: string | null; readings: Reading[] };
type Open = { id: string; reference: string; due_date: IsoDate; open_amount: Amount; same: boolean; pays: Amount };
/** F10.20: cmd.slip(). */
type Told = { bank: { name: string; account_no: string } | null; tax: { code: string; rate: string; amount: Amount; total: Amount } | null; open: Open[] };
type Party = { id: string; name: string };
/** One thing the arrows reach and Enter or a click takes. `picks`: a click only picks it, the slip's button takes it. */
type Option = { key: string; go: () => void; look: string; picks?: boolean; body: ReactNode };

const VERBS: Record<Action, string> = { supplier_payment: msg('Paid'), customer_payment: msg('Received'), bank_fee: msg('Bank fee'), sale_invoice: msg('Invoice') };
const TAKES: Record<Action, string> = { supplier_payment: msg('Open the payment'), customer_payment: msg('Open the payment'), bank_fee: msg('Open the entry'), sale_invoice: msg('Open the sale') };
/** How long the slip takes to come off the bar, before what it opens shows. */
const TORN = 420;
const still = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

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
  const lang = useLang();
  const navigate = useNavigate();
  const list = useId();
  const box = useRef<HTMLDivElement>(null);
  // F10.14: its party added, whatever it was named in the end, the command goes on with it
  const [resumed] = useState(waiting);
  const [text, setText] = useState(waiting?.text ?? '');
  const [at, setAt] = useState(-1);
  const [picked, setPicked] = useState<Choice | null>(null);
  const [state, setState] = useState<{ busy: boolean; refused: Said | null }>({ busy: false, refused: null });
  const [torn, setTorn] = useState(false);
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

  const parsed = text.trim() === '' || (commands && !words) ? { kind: 'empty' as const } : commands && words ? parse(text, words) : { kind: 'search' as const, text: text.trim() };
  // F10.7; the bar reads, and never writes (F10.2)
  const command = parsed.kind === 'command' ? parsed : null;
  const written = parsed.kind === 'command' || parsed.kind === 'part' ? parsed : null;
  const pays = written?.action === 'supplier_payment' || written?.action === 'customer_payment';
  const fee = written?.action === 'bank_fee';
  const proposed = useCheck<Proposal>('propose', command ? JSON.stringify({ action: command.action, party_text: command.party_text, amount: command.amount, date: command.date, cash: command.cash, code: command.code }) : null, false, 'cmd');
  // whose it is shows before the amount is written
  const early = useCheck<Candidate[]>('party_candidates', parsed.kind === 'part' && !fee && parsed.party_text !== null ? JSON.stringify({ action: parsed.action, typed: parsed.party_text }) : null, false, 'cmd');
  const found = useCheck<Hit[]>('search', parsed.kind === 'search' && books ? JSON.stringify({ text: parsed.text }) : null, false, 'cmd');
  const proposal = command && proposed.fresh ? proposed.answer : null;
  const added = command && resumed?.text === text ? resumed.party : null;
  const who = chosenOf(proposal?.readings ?? (written?.kind === 'part' && early.fresh ? [{ party_text: written.party_text ?? '', amount: null, party_candidates: early.answer ?? [] }] : null), added, picked);
  const party = who.kind === 'one' ? who.choice : null;
  const amount = party?.amount ?? proposal?.amount ?? null;
  const asks = !written || (pays && (party === null || amount === null)) || (written.action === 'sale_invoice' && amount === null) ? null
    // the bank of a fee shows before its amount is written
    : { action: written.action, party_id: pays ? party?.id : null, amount: amount === null ? '1' : String(amount), date: proposal?.date ? formatDate(proposal.date) : null, code: proposal?.code ?? null };
  const slip = useCheck<Told>('slip', asks ? JSON.stringify(asks) : null, false, 'cmd', 0);
  const told = asks ? slip.answer : null;
  const hits = parsed.kind === 'search' && found.fresh ? found.answer ?? [] : [];

  const leave = (path: string, to?: unknown) => { showBar(false); void navigate(path, to === undefined ? {} : { state: to }); };
  // P9.6: the slip comes off the bar, then what it opens shows, filled in
  const tear = (path: string, hand: () => void) => {
    if (torn) return;
    drop();
    const mine = turn;
    const go = () => { if (mine === turn && epoch === currentEpoch()) { hand(); leave(path); } };
    if (still()) go(); else { setTorn(true); setTimeout(go, TORN); }
  };
  useEffect(() => drop, []);
  const place = (h: Hit) => {
    if (h.kind === 'account') { give({ to: 'account', number: h.id, label: h.label.slice(h.id.length + 1) }); leave('/reports'); return; }
    if (h.kind === 'party') {
      if (role && SETTINGS[role]?.includes('parties')) { give({ to: 'party', id: h.id, name: h.label }); leave('/settings/parties'); } else leave('/invoices');
      return;
    }
    if (state.busy) return;
    drop();
    const mine = turn;
    const live = () => mine === turn && epoch === currentEpoch();
    setState({ busy: true, refused: null });
    rpc<{ row: string; date: IsoDate } | { invoice: string } | null>('cmd', 'place', { kind: h.kind, id: h.id }).then(
      (to) => { if (!live()) return; setState({ busy: false, refused: null }); if (to) leave('invoice' in to ? '/invoices' : '/journal', to); },
      (e: unknown) => { if (live()) setState({ busy: false, refused: said(e, tr('No answer from the server')) }); });
  };
  const type = (v: string) => { drop(); setText(v); setAt(-1); setPicked(null); setTorn(false); setState({ busy: false, refused: null }); };

  // F10.12
  const toPayment = (p: Proposal, x: Choice, chosen: Open | null) => {
    const invoice = (chosen ?? told?.open[0])?.id;
    if (invoice === undefined || x.amount === null) return;
    const total = formatAmount(x.amount);
    const open = told?.open ?? [];
    tear('/invoices', () => { give({ to: 'payment', invoice, amount: total, date: formatDate(p.date), cash: p.cash, lines: Object.fromEntries(open.map((o) => [o.id, { pay: o.id === chosen?.id, amount: o.id === chosen?.id ? formatAmount(o.pays) : null }])) }); });
  };
  const byHand = (p: Proposal, x: Party | null, sum: Amount, tax?: string) => {
    tear('/journal', () => { give({ to: 'template', code: p.template ?? '', date: formatDate(p.date), amount: formatAmount(sum), party: x ? { id: x.id, text: x.name } : null, tax }); });
  };
  const addCard = (name: string) => {
    const was = text;
    const kind = written?.action === 'supplier_payment' ? 'supplier' as const : 'customer' as const;
    tear('/settings/parties', () => { give({ to: 'new-party', kind, name, then: (id, as) => { waiting = { text: was, party: { id, name: as } }; showBar(true); } }); });
  };

  const options: Option[] = [];
  let action: { label: string; go: (() => void) | null } | null = null;
  if (written) {
    action = { label: tr(TAKES[written.action]), go: null };
    if (who.kind === 'none') action = { label: tr('Add the card first'), go: proposal ? () => { addCard(who.typed); } : null };
    else if (who.kind === 'several') {
      const amounts = new Set(who.choices.map((c) => String(c.amount))).size > 1;
      for (const c of who.choices) {
        options.push({ key: `${c.typed}|${c.id}`, look: 'cb-pay', picks: true, go: () => { setPicked(c); setAt(-1); },
          body: <><b>{c.name}</b><span>{c.city ?? ''}</span>{amounts && c.amount !== null ? <strong>{formatAmount(c.amount)}</strong> : null}</> });
      }
      action = { label: tr('This one'), go: null };
    } else if (proposal && fee) {
      if (told && slip.fresh) action.go = () => { byHand(proposal, null, proposal.amount, told.tax?.code); };
    } else if (proposal && party && party.amount !== null) {
      const { amount: sum } = party;
      if (written.action === 'sale_invoice') action.go = () => { tear('/invoices', () => { give({ to: 'sale', party: { id: party.id, text: party.name }, amount: formatAmount(sum), code: proposal.code }); }); };
      else if (told && slip.fresh) {
        for (const o of told.open.slice(0, OTHERS)) options.push({ key: o.id, look: o.same ? 'cb-pay same' : 'cb-pay', picks: true, go: () => { toPayment(proposal, party, o); },
          body: <><b>{o.reference}</b><span>{tr`due ${formatDate(o.due_date)}`}</span><strong>{formatAmount(o.open_amount)}</strong></> });
        // F10.11
        if (told.open.length) options.push({ key: 'other', look: 'cb-pay', picks: true, go: () => { toPayment(proposal, party, null); }, body: <b>{tr('Another, or several')}</b> });
        else action = { label: tr('Write it in the Journal'), go: () => { byHand(proposal, party, sum); } };
      }
    }
  } else if (session && role) {
    const empty = parsed.kind === 'empty';
    if (empty && commands) {
      for (const f of formsIn(lang)) options.push({ key: f.word, look: 'cb-form', go: () => { type(f.example); },
        body: <><b>{f.word}</b>{f.holes.map((h) => <span key={h} className={h.length > 7 ? 'wide' : undefined}>{tr(h)}</span>)}</> });
    }
    for (const h of hits) {
      const s = says(h);
      options.push({ key: `${h.kind}|${h.id}`, look: 'cb-hit', go: () => { place(h); }, body: <><span>{s.kind}</span><b>{h.label}</b><small>{s.more}</small></> });
    }
    // F10.15, F10.16: the pages, by name; TVA and Settings are off the rail (F1.6)
    const pages: Screen[] = [...rail(role), ...(role === 'accountant' || role === 'finance_manager' ? ['tva', 'settings'] as const : [])];
    const q = key(text);
    for (const s of pages) {
      if (!key(SCREENS[s].label).includes(q) && !key(tr(SCREENS[s].label)).includes(q)) continue;
      const name = tr(SCREENS[s].label);
      options.push({ key: s, look: empty ? 'cb-page' : 'cb-hit', go: () => { leave(SCREENS[s].path); }, body: empty ? name : <><span>{tr('Page')}</span><b>{name}</b><small></small></> });
    }
  }
  // nothing is picked under an empty bar until the arrows do
  const on = parsed.kind === 'empty' ? Math.min(at, options.length - 1) : Math.min(Math.max(at, 0), options.length - 1);
  const refused = state.refused ?? (command && proposed.refused) ?? (parsed.kind === 'part' ? early.refused : null) ?? (asks ? slip.refused : null) ?? (parsed.kind === 'search' ? found.refused : null);
  const waits = state.busy || (command !== null && (!proposed.fresh || (asks !== null && !slip.fresh))) || (parsed.kind === 'search' && books && !found.fresh);
  const take = (o: Option | undefined) => { if (!waits && !torn) o?.go(); };
  const takeAll = options.length > 0 && written ? options[on]?.go ?? null : action?.go ?? null;
  const press = (e: React.KeyboardEvent) => {
    if (e.key === 'Escape') { e.preventDefault(); if (picked) { setPicked(null); setAt(-1); } else showBar(false); return; }
    if (e.key === 'Enter') { e.preventDefault(); if (written) { if (!waits && !torn) takeAll?.(); } else take(options[on]); return; }
    if (e.key === 'Tab') { e.preventDefault(); return; }
    if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
    e.preventDefault();
    if (options.length) setAt((Math.max(on, e.key === 'ArrowDown' ? -1 : 0) + (e.key === 'ArrowDown' ? 1 : options.length - 1)) % options.length);
  };
  useEffect(() => { box.current?.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: 'nearest' }); }, [on]);

  const rows = (from: Option[], first = 0) => from.map((o, i) => {
    const n = first + i;
    return (
      <div key={o.key} id={`${list}-${n}`} role="option" aria-selected={n === on} className={`cb-o ${o.look}`} onMouseMove={() => { if (n !== on && !o.picks && parsed.kind !== 'empty') setAt(n); }}
        onClick={() => { if (o.picks) setAt(n); else take(o); }}>{o.body}</div>
    );
  });
  const forms = options.filter((o) => o.look === 'cb-form');
  const sum = amount !== null ? formatAmount(amount) : written?.amount ?? null;
  const off = (e: React.MouseEvent) => { if (e.target instanceof Element && e.target.hasAttribute('data-off')) showBar(false); };

  const listbox = (body: ReactNode, look: string) => <div className={waits ? `${look} old` : look} role="listbox" id={list} aria-label={tr('What it can be')} aria-busy={waits}>{body}</div>;
  return (
    <div className="cb-back" data-off="" onMouseDown={off}>
      <div className="cb" role="dialog" aria-modal="true" aria-label={tr('Search or do anything')} ref={box} onKeyDown={press}>
        <div className="cb-in"><SearchIcon />
          <input autoFocus value={text} role="combobox" aria-expanded={options.length > 0} aria-controls={list} aria-activedescendant={options[on] ? `${list}-${on}` : undefined} aria-label={tr('Search or do anything')} autoComplete="off" spellCheck={false}
            placeholder={commands ? tr('Search, or write what happened') : session ? tr('Search') : tr('Sign in first')} onChange={(e) => { type(e.target.value); }} />
          <button type="button" tabIndex={-1} aria-label={tr('Close#window')} onClick={() => { showBar(false); }}>esc</button><i aria-hidden="true"></i></div>
        {/* the focus stays where the command is typed */}
        {session ? (
          <div className="cb-out" data-off="" onMouseDown={(e) => { e.preventDefault(); }}>
            <div className={torn ? 'cb-paper torn' : `cb-paper ${written ? 'printed' : `is-${parsed.kind}`}`} key={written ? 'printed' : parsed.kind}>
              {written ? (
                <>
                  <div className="cb-top"><h2>{tr(VERBS[written.action])}</h2>
                    <div><span>{proposal ? formatDate(proposal.date) : written.date ?? formatDate(session.today)}</span>{written.cash ? <span className="cb-cash">{tr('Cash')}</span> : null}</div></div>
                  <div className={fee || party ? 'cb-who' : 'cb-who asks'}>{fee ? told?.bank?.name ?? tr('Your bank') : party ? party.name : who.kind === 'several' ? tr('Which one?') : written.party_text ?? tr('Who?')}</div>
                  <div className="cb-city">{fee ? (told?.bank ? tr`Account ${told.bank.account_no}` : '') : party ? party.city ?? '' : who.kind === 'none' ? tr('Not in your cards yet') : ''}</div>
                  <div className="cb-cut"></div>
                  <div className="cb-sum"><span>{pays ? tr('Amount') : tr('Before TVA')}</span><b className={`${sum === null ? 'none' : ''}${(sum ?? '').length > 14 ? ' longest' : (sum ?? '').length > 11 ? ' long' : ''}`}>{sum ?? '0,00'}</b></div>
                  {told?.tax && proposal ? <dl className={slip.fresh ? 'cb-tax' : 'cb-tax old'}><div><dt>{tr`TVA ${told.tax.rate} %`}</dt><dd>{formatAmount(told.tax.amount)}</dd></div><div><dt>{tr('To pay')}</dt><dd>{formatAmount(told.tax.total)}</dd></div></dl> : null}
                  {refused && !waits ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
                  {parsed.kind === 'part' && fee && parsed.party_text !== null ? <Refusal sentence={tr`Write it like: ${formsIn(lang).find((f) => f.action === 'bank_fee')?.example ?? ''}`} code="SYNC-CMD-02" /> : null}
                  {options.length ? <><div className="cb-cut"></div>{listbox(rows(options), 'cb-list')}</> : null}
                  {action ? <button type="button" tabIndex={-1} className="cb-take" disabled={waits || torn || takeAll === null} onClick={() => { takeAll?.(); }}>{action.label}</button> : null}
                </>
              ) : (
                <>
                  {refused && !waits ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
                  {listbox(<>{rows(forms)}{forms.length ? <div className="cb-cut" role="presentation"></div> : null}<div className={parsed.kind === 'empty' ? 'cb-pages' : 'cb-list'} role="presentation">{rows(options.slice(forms.length), forms.length)}</div></>, 'cb-list')}
                  {parsed.kind === 'search' && !waits && !refused && options.length === 0 ? <p className="cb-none">{tr('Nothing by that name')}</p> : null}
                </>
              )}
              <i className="cb-tear" aria-hidden="true"></i>
            </div>
          </div>
        ) : null}
      </div>
    </div>
  );
}
