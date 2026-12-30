import type { Amount } from '../../core/format';
import { msg, tr } from '../../core/lang';

export type Candidate = { id: string; name: string; kind: string; ice: string | null; city: string | null; exact: boolean };
/** F10.5: one way to read a command: whose it is, and how much; `amount` null while none is written. */
export type Reading = { party_text: string; amount: Amount | null; party_candidates: Candidate[] };
export type Choice = { typed: string; id: string; name: string; city: string | null; amount: Amount | null };
export type Hit = { kind: 'entry' | 'invoice' | 'party' | 'account'; id: string; label: string; detail: string | null };
type Who = { kind: 'unknown' } | { kind: 'none'; typed: string } | { kind: 'one'; choice: Choice } | { kind: 'several'; choices: Choice[] };

/** The invoices a slip shows before "Another, or several". */
export const OTHERS = 5;

/** Whose the slip is: the one picked, the card just added for it (F10.14), the only one it can be, or the one of that very name; else it asks. */
export function chosenOf(readings: Reading[] | null, added: { id: string; name: string } | null, picked: Choice | null): Who {
  const first = readings?.[0];
  if (!readings || !first || first.party_text === '') return { kind: 'unknown' };
  const all = readings.flatMap((r) => r.party_candidates.map((c) => ({ typed: r.party_text, id: c.id, name: c.name, city: c.city, amount: r.amount, exact: c.exact })));
  if (picked) return { kind: 'one', choice: picked };
  if (added) return { kind: 'one', choice: all.find((c) => c.id === added.id) ?? { typed: first.party_text, ...added, city: null, amount: first.amount } };
  const exact = readings.length === 1 ? all.filter((c) => c.exact) : [];
  const [only] = exact.length === 1 ? exact : all.length === 1 ? all : [];
  if (only) return { kind: 'one', choice: only };
  return all.length ? { kind: 'several', choices: all } : { kind: 'none', typed: first.party_text };
}

const KINDS: Record<string, string> = { customer: msg('Customer'), supplier: msg('Supplier'), both: msg('Customer') };
/** A hit in the slip's words: what it is, and the little that tells it from another. */
export function says(h: Hit): { kind: string; more: string } {
  const parts = (h.detail ?? '').split(' · ').filter((x) => x !== '');
  if (h.kind === 'party') return { kind: tr(KINDS[parts[0] ?? ''] ?? 'Customer'), more: parts.slice(1).findLast((x) => !/^\d+$/.test(x)) ?? '' };
  if (h.kind === 'invoice') return { kind: tr('Invoice'), more: parts.slice(0, -1).join(', ') };
  if (h.kind === 'entry') return { kind: tr('Entry'), more: parts.slice(1).join(', ') };
  return { kind: tr('Account'), more: '' };
}
