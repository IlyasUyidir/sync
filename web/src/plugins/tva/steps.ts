import { formatAmount, isZero, monthName, type IsoDate } from '../../core/format';
import { firstName, type Role } from '../../core/session/session';
import { dayMonth } from './geometry';
import type { Page, Signers } from './types';
import { tr } from '../../core/lang';

/** May, or May to June for a quarter. */
export const nameOf = (p: { period_from: IsoDate; period_to: IsoDate }) => (p.period_from.slice(0, 7) === p.period_to.slice(0, 7) ? monthName(p.period_from) : tr`${monthName(p.period_from)} to ${monthName(p.period_to)}`);

export type Act = 'prepare' | 'refresh' | 'submit' | 'withdraw' | 'approve' | 'pay-submit' | 'pay-approve';
export type Ask = 'file' | 'pay';
export type Next = { act: Act; label: string } | { ask: Ask; label: string } | { wait: string };
/** F6.66: what the return waits for: the one button of the user who can now, or whom it waits for; what else they can do; why it came back. */
export type Now = { next: Next | null; also: { act: Act; label: string } | null; back: string | null };

export type Who = { accountant: string | null; finance_manager: string | null };
export function people(signers: Signers | null): Who {
  const first = (n: string | null | undefined) => (n ? firstName(n) : null);
  return { accountant: first(signers?.accountant), finance_manager: first(signers?.finance_manager) };
}

/** Whether each step is taken: prepared, stamped, filed, paid (or nothing to pay, once filed). */
export function taken(page: Page): [boolean, boolean, boolean, boolean] {
  const filed = page.filed_on !== null;
  return [page.id !== null && (page.validated || page.settlement !== null), page.validated, filed, page.paid_on !== null || (filed && isZero(page.due))];
}

export function now(page: Page, role: Role, who: Who): Now {
  const { settlement: s, payment: p } = page;
  const writes = role === 'accountant';
  const stamps = role === 'finance_manager';
  const say = (next: Next | null, also: Now['also'] = null, back: string | null = null): Now => ({ next, also, back });
  const accountant = { wait: tr`Waits for ${who.accountant ?? tr('the accountant')}` };
  const manager = { wait: tr`Waits for ${who.finance_manager ?? tr('the stamp')}` };
  const [prepared, stamped, filed, paid] = taken(page);
  if (!prepared) {
    if (page.status === 'running') return say({ wait: tr`${nameOf(page)} is not over` });
    if (page.waits_for) return say({ wait: tr`${monthName(page.waits_for)} comes first` });
    return say(writes ? { act: 'prepare', label: page.period_from.slice(0, 7) === page.period_to.slice(0, 7) ? tr`Prepare ${nameOf(page)}` : tr('Prepare it') } : accountant);
  }
  if (!stamped && s) {
    // F6.34
    const mine = s.mine && writes;
    if (s.status === 'submitted') return stamps ? say({ act: 'approve', label: tr('Validate') }) : say(manager, mine ? { act: 'withdraw', label: tr('Take it back') } : null);
    const back = s.status === 'rejected' ? tr`Sent back: ${s.reason ?? ''}` : null;
    return mine ? say({ act: 'submit', label: tr('Submit it') }, { act: 'refresh', label: tr('Refresh the figures') }, back) : say(s.maker ? { wait: tr`Waits for ${firstName(s.maker)}` } : accountant, null, back);
  }
  if (!filed) return say(writes ? { ask: 'file', label: tr('Record the filing') } : accountant);
  if (paid) return say(null);
  if (!p) return say(writes ? { ask: 'pay', label: tr`Pay ${formatAmount(page.due)}` } : accountant);
  if (p.status === 'submitted') return say(stamps ? { act: 'pay-approve', label: tr('Validate the payment') } : manager);
  const back = p.status === 'rejected' ? tr`Sent back: ${p.reason ?? ''}` : null;
  return p.mine && writes ? say({ act: 'pay-submit', label: tr('Submit the payment') }, null, back) : say(p.maker ? { wait: tr`Waits for ${firstName(p.maker)}` } : accountant, null, back);
}

export type Stage = { name: string; person: string | null; under: string; done: boolean; now: boolean };
/** The four steps as the State's side says them: who takes each, and once taken, by whom and when. */
export function stages(page: Page, signers: Signers | null): Stage[] {
  const done = taken(page);
  const waits = done.indexOf(false);
  const can = page.id !== null || (page.status !== 'running' && page.waits_for === null);
  const nil = isZero(page.due);
  const step = (n: number, name: string, by: string | null | undefined, on: IsoDate | null | undefined, role: string | null, word: string) => {
    const did = done[n] === true;
    const full = did ? by ?? null : role;
    const first = full ? firstName(full) : null;
    return { name, person: full, done: did, now: can && waits === n, under: did ? [first, on ? dayMonth(on) : null].filter(Boolean).join(', ') : first ?? word };
  };
  const { accountant = null, finance_manager = null } = signers ?? {};
  return [
    step(0, tr('Prepare'), signers?.prepared?.by ?? page.settlement?.maker, signers?.prepared?.on, accountant, tr('Accountant')),
    step(1, tr('Stamp'), signers?.stamped?.by, signers?.stamped?.on, finance_manager, tr('Finance manager')),
    step(2, tr('File'), signers?.filed?.by, page.filed_on, accountant, tr('Accountant')),
    nil ? { name: isZero(page.new_credit) ? tr('Nothing to pay') : tr('Carry over'), person: null, done: done[3], now: false, under: isZero(page.new_credit) ? '' : tr('to the next return') }
      : { name: tr('Pay'), person: null, done: done[3], now: waits === 3, under: page.paid_on ? dayMonth(page.paid_on) : tr`by ${page.deadline.slice(8)}/${page.deadline.slice(5, 7)}/${page.deadline.slice(0, 4)}` },
  ];
}
