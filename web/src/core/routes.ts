// P8.6, F1.6 to F1.10: every route, the roles that may open it, and each role's rail in its order.
import type { Role } from './session/session';

export type Screen =
  | 'home' | 'inbox' | 'journal' | 'invoices' | 'bank' | 'tva' | 'reports' | 'close' | 'settings' | 'users' | 'security'
  | 'audit' | 'integrity' | 'logs';

const BOOKS: Role[] = ['accountant', 'finance_manager'];
const READERS: Role[] = ['accountant', 'finance_manager', 'auditor'];

/** Who may open each screen. TVA opens from Close and the command bar for the book roles (F1.6, F1.7); the audit viewer
 * is the auditor's, and the sysadmin's for `security` and `admin` rows (F1.19). */
export const SCREENS: Record<Screen, { path: string; label: string; roles: Role[] }> = {
  home: { path: '/home', label: 'Home', roles: ['accountant', 'finance_manager', 'auditor', 'sysadmin'] },
  inbox: { path: '/inbox', label: 'Inbox', roles: BOOKS },
  journal: { path: '/journal', label: 'Journal', roles: READERS },
  invoices: { path: '/invoices', label: 'Invoices', roles: READERS },
  bank: { path: '/bank', label: 'Bank', roles: READERS },
  tva: { path: '/tva', label: 'TVA', roles: READERS },
  reports: { path: '/reports', label: 'Reports', roles: READERS },
  close: { path: '/close', label: 'Close', roles: READERS },
  settings: { path: '/settings', label: 'Settings', roles: BOOKS },
  users: { path: '/users', label: 'Users', roles: ['sysadmin'] },
  security: { path: '/security', label: 'Security', roles: ['sysadmin'] },
  audit: { path: '/audit', label: 'Audit', roles: ['auditor', 'sysadmin'] },
  integrity: { path: '/integrity', label: 'Integrity', roles: ['auditor'] },
  logs: { path: '/logs', label: 'Technical logs', roles: ['sysadmin'] },
};

const RAILS: Record<Role, Screen[]> = {
  accountant: ['home', 'inbox', 'journal', 'invoices', 'bank', 'reports', 'close'], // F1.6
  finance_manager: ['home', 'inbox', 'journal', 'invoices', 'bank', 'reports', 'close'], // F1.7
  auditor: ['home', 'journal', 'invoices', 'bank', 'tva', 'reports', 'close', 'audit', 'integrity'], // F1.8
  sysadmin: ['home', 'users', 'security', 'logs'], // F1.9
};

/** F1.14, F1.15: the parts of Settings each role may open. */
export const SETTINGS: Partial<Record<Role, string[]>> = {
  accountant: ['parties', 'accounts'],
  finance_manager: [
    'parties', 'accounts', 'company', 'journals', 'bank-accounts', 'tva', 'templates', 'bank-rules', 'checklist',
  ],
};

export function rail(role: Role): Screen[] {
  return RAILS[role];
}

/** The screen a path opens, or null when no route has it. */
export function screenOf(path: string): Screen | null {
  const first = `/${path.split('/')[1] ?? ''}`;
  return (Object.keys(SCREENS) as Screen[]).find((s) => SCREENS[s].path === first) ?? null;
}

/** F1.10: may this role open this path? A path no route has is nobody's. */
export function allowed(role: Role, path: string): boolean {
  const s = screenOf(path);
  if (!s || !SCREENS[s].roles.includes(role)) return false;
  if (s !== 'settings') return true;
  const part = path.split('/')[2];
  return part === undefined || part === '' || (SETTINGS[role] ?? []).includes(part);
}
