/** An action on the strip: its row, its category, what was done, whether a field moved. */
import { msg } from '../lang';
export type Bar = [number, string, string, boolean];
/** core.audit_strip(). */
export type Strip = { counts: Record<string, number>; bars: Bar[]; before: number | null; after: number | null };

/** The tabs; `admin`: those the administrator has rows of (F1.19). */
export const GROUPS: { key: string; name: string; categories: string[]; admin?: true }[] = [
  { key: 'all', name: msg('All'), categories: [], admin: true }, { key: 'drafts', name: msg('Drafts'), categories: ['draft'] }, { key: 'plugins', name: msg('Invoices, bank, TVA'), categories: ['plugin'] },
  { key: 'entries', name: msg('Entries'), categories: ['ledger'] }, { key: 'security', name: msg('Security'), categories: ['security'], admin: true },
  { key: 'others', name: msg('Others'), categories: ['admin', 'export', 'period', 'referential', 'refusal', 'rule'], admin: true },
];

const FAILED = new Set(['login_failure', 'login_lock', 'login_locked', 'refresh_reuse']);
const LOOKS: Record<string, { tall: number; tone: string }> = {
  ledger: { tall: 110, tone: 'ink' }, period: { tall: 110, tone: 'dark' }, draft: { tall: 70, tone: 'mid' }, plugin: { tall: 70, tone: 'pale' }, admin: { tall: 50, tone: 'grey' }, security: { tall: 34, tone: 'soft' },
};
/** An entry stands as tall as a month closed; what was refused or turned away is orange. */
export const look = ([, category, action]: Bar) => (category === 'refusal' || FAILED.has(action) ? { tall: 110, tone: 'bad' } : LOOKS[category] ?? { tall: 50, tone: 'soft' });

/** How far apart the bars stand, and how wide each is: they fill the strip, and never grow into blocks. */
export function slots(n: number, wide: number): { pitch: number; wide: number } {
  const pitch = Math.min(12, wide / Math.max(1, n));
  return { pitch, wide: pitch * .65 };
}
/** The bar nearest to a place on the strip. */
export const barAt = (x: number, n: number, wide: number) => { const s = slots(n, wide); return Math.min(n - 1, Math.max(0, Math.round((x - s.wide / 2) / s.pitch))); };
