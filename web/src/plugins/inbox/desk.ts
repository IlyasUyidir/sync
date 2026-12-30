// F2.28: what is typed for each paper, as its accountant types it and as the database takes it. It is kept outside the
// screen, paper by paper, while another paper or page shows, and goes with the session (F1.5).
import { useSyncExternalStore } from 'react';
import { currentEpoch } from '../../core/api/client';
import { formatAmount, type Amount, type IsoDate } from '../../core/format';
import { accountText, hasLines, itemsFor, paramsOf, templateStep, type Form, type Template, type TypedTemplate } from '../../core/journal/draft';
import { amountArg } from '../../core/journal/JournalList';
import type { NewParty } from '../../core/journal/NewParty';
import { msg, sayDb, tr } from '../../core/lang';

/** F2.19: inbox.suggest(). */
export type Suggestion = { template_code: string | null; account_no: string | null; based_on: number };

/** `like`: the suggestion the fields were filled from (F2.9), `from` the kind before it; `chosen`: the kind was picked by hand;
 * `filled`: the account is still the suggestion's own, not typed since or before; `total`: the paper's own total (F2.29); `adding`: the party being made for it (F2.8). */
export type Typed = {
  step: TypedTemplate; total: string; chosen: boolean; like: { code: string; from: string; account: string | null; n: number; filled: boolean } | null; adding: NewParty | null;
};

const NOTHING: ReadonlyMap<string, Typed> = new Map();
let desk: { epoch: number; papers: ReadonlyMap<string, Typed> } = { epoch: -1, papers: NOTHING };
const subs = new Set<() => void>();
const current = () => (desk.epoch === currentEpoch() ? desk.papers : NOTHING);

function put(papers: ReadonlyMap<string, Typed>): void {
  desk = { epoch: currentEpoch(), papers };
  subs.forEach((s) => { s(); });
}

export function putPaper(id: string, typed: Typed): void {
  put(new Map(current()).set(id, typed));
}

/** Changes what is typed for a paper: what it holds now, else `blank`; without either, nothing. */
export function changePaper(id: string, f: (t: Typed) => Typed, blank?: Typed): void {
  const t = current().get(id) ?? blank;
  if (t) putPaper(id, f(t));
}

export function clearPaper(id: string): void {
  if (!current().has(id)) return;
  const papers = new Map(current());
  papers.delete(id);
  put(papers);
}

export function usePapers(): ReadonlyMap<string, Typed> {
  return useSyncExternalStore((f) => { subs.add(f); return () => { subs.delete(f); }; }, current);
}

export function isStarted(t: Typed | undefined): boolean {
  if (!t) return false;
  const { step: s, adding: p } = t;
  return t.chosen || hasLines(s) || [s.party.text, s.piece, s.label, s.date, t.total, p?.name ?? '', p?.ice ?? '', p?.city ?? ''].some((x) => x.trim() !== '');
}

// a page closed or reloaded would lose what was typed: the browser asks first
window.addEventListener('beforeunload', (e) => {
  if ([...current().values()].some(isStarted)) e.preventDefault();
});

/** F2.25: the kinds an item can make, in the database's order, as core.draft_form() describes them. */
export function kindsOf(form: Form, codes: string[]): Template[] {
  return codes.flatMap((c) => form.templates.filter((t) => t.code === c));
}

const NAMES: Record<string, string> = { PUR_EXP: msg('On credit'), PUR_CASH: msg('In cash'), PUR_ASSET: msg('Equipment'), BANK_FEE: msg('Bank fee') };
/** F2.11: the kind that is an invoice; the others are plain drafts. */
export const isInvoice = (t: Template) => t.code === 'PUR_EXP';
export const kindName = (t: Template) => tr(NAMES[t.code] ?? '') || sayDb(t.label);

export function blankPaper(kind: Template, form: Form): Typed {
  return { step: templateStep(kind, form, { date: '', label: '', piece: '' }), total: '', chosen: false, like: null, adding: null };
}

/** F2.28: another kind keeps what it shares with the one before: the paper's own words, its amounts, and an account it takes. */
export function toKind(t: Typed, kind: Template, form: Form): Typed {
  if (t.step.code === kind.code) return t;
  return { ...t, step: { ...t.step, code: kind.code, journal: kind.journal, initialJournal: kind.journal, items: itemsFor(kind, form, t.step.items) } };
}

/** F2.9: the suggestion fills the kind, unless one was picked by hand, and the first amount's account, unless one was typed;
 * what an earlier supplier's suggestion filled gives way, its kind to the one before it. */
export function applyLike(t: Typed, s: Suggestion, kinds: Template[], form: Form): Typed {
  const kind = kinds.find((k) => k.code === s.template_code);
  const [first, ...rest] = t.step.items;
  const ours = t.like?.filled ? t.like.account : null;
  const emptied: Typed = {
    ...t, like: null,
    step: { ...t.step, items: first ? [{ ...first, accounts: Object.fromEntries(Object.entries(first.accounts).map(([k, a]) => [k, ours !== null && a.id === ours ? { text: '', id: null } : a])) }, ...rest] : [] },
  };
  const before = t.like !== null && !t.chosen && t.step.code === t.like.code ? kinds.find((k) => k.code === t.like?.from) : undefined;
  const cleared = before ? toKind(emptied, before, form) : emptied;
  if (!kind || s.based_on < 1 || (t.chosen && t.step.code !== kind.code)) return cleared;
  const next = toKind(cleared, kind, form);
  const [item, ...others] = next.step.items;
  const param = kind.accounts[0]?.param;
  const account = form.accounts.find((a) => a.number === s.account_no);
  const free = item !== undefined && param !== undefined && account !== undefined && (item.accounts[param]?.text ?? '').trim() === '';
  const items = free ? [{ ...item, accounts: { ...item.accounts, [param]: { id: account.number, text: accountText(account.number, account.label) } } }, ...others] : next.step.items;
  return { ...next, step: { ...next.step, items }, like: { code: kind.code, from: cleared.step.code, account: account?.number ?? null, n: s.based_on, filled: free } };
}

/** Whether the paper is still filled as the suggestion says. */
export function isLike(t: Typed): boolean {
  const account = Object.values(t.step.items[0]?.accounts ?? {})[0]?.id ?? null;
  return t.like !== null && t.like.code === t.step.code && (t.like.account === null || t.like.account === account);
}

/** The call that makes the draft; `params`: what core.template_check takes to show its lines first (F2.10). */
export type Call = { name: 'make_draft' | 'make_invoice'; args: Record<string, unknown>; params: unknown; date: IsoDate };

/** F2.11, F2.20, F2.21: null while a field the draft needs is empty or cannot be read. */
export function makeCall(kind: Template, t: Typed, form: Form, document: string): Call | null {
  const { step } = t;
  const text = paramsOf(kind, step, null);
  if (text === null) return null;
  const params = JSON.parse(text) as { date: IsoDate };
  const { date } = params;
  if (!isInvoice(kind)) return { name: 'make_draft', args: { document_id: document, template_code: kind.code, params }, params, date };
  if (step.party.id === null) return null;
  const items = step.items.map((i) => {
    const account = i.accounts[kind.accounts[0]?.param ?? '']?.id ?? null;
    return {
      // F4.6: an item says what it is; left empty, it is its account
      description: step.label.trim() || (form.accounts.find((a) => a.number === account)?.label ?? ''),
      quantity: 1, unit_price: amountArg(i.amount), tva_code: i.tax.id, account_no: account,
    };
  });
  return { name: 'make_invoice', args: { document_id: document, invoice: { party_id: step.party.id, invoice_date: date, supplier_number: step.piece.trim() || null, items } }, params, date };
}

/** F2.29: whether the paper's total is the draft's, as both are written; null while there is none to compare. */
export function totalMatches(total: string, draft: Amount | null): boolean | null {
  const read = amountArg(total);
  return typeof read !== 'string' || draft === null ? null : formatAmount(read as unknown as Amount) === formatAmount(draft);
}
