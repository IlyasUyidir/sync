// P8.6, F1.6 to F1.10: every route, the roles that may open it, and each role's rail in its order.
import { matchRoutes } from 'react-router';
import type { Role } from './session/session';
import { msg } from './lang';

export type Screen =
  | 'home' | 'inbox' | 'journal' | 'invoices' | 'bank' | 'tva' | 'reports' | 'close' | 'settings' | 'users' | 'security'
  | 'audit' | 'integrity' | 'logs';

const BOOKS: Role[] = ['accountant', 'finance_manager'];
const READERS: Role[] = ['accountant', 'finance_manager', 'auditor'];

/** Who may open each screen. TVA opens from Close and the command bar for the book roles (F1.6, F1.7); the audit viewer
 * is the auditor's, and the sysadmin's for `security` and `admin` rows (F1.19). */
export const SCREENS: Record<Screen, { path: string; label: string; roles: Role[] }> = {
  home: { path: '/home', label: msg('Home'), roles: BOOKS },
  inbox: { path: '/inbox', label: msg('Inbox'), roles: BOOKS },
  journal: { path: '/journal', label: msg('Journal'), roles: READERS },
  invoices: { path: '/invoices', label: msg('Invoices'), roles: READERS },
  bank: { path: '/bank', label: msg('Bank'), roles: READERS },
  tva: { path: '/tva', label: 'TVA', roles: READERS },
  reports: { path: '/reports', label: msg('Reports'), roles: READERS },
  close: { path: '/close', label: msg('Close'), roles: READERS },
  settings: { path: '/settings', label: msg('Settings'), roles: BOOKS },
  users: { path: '/users', label: msg('Users'), roles: ['sysadmin'] },
  security: { path: '/security', label: msg('Security'), roles: ['sysadmin'] },
  audit: { path: '/audit', label: msg('Audit'), roles: ['auditor', 'sysadmin'] },
  integrity: { path: '/integrity', label: msg('Integrity'), roles: ['auditor'] },
  logs: { path: '/logs', label: msg('Technical logs'), roles: ['sysadmin'] },
};

const RAILS: Record<Role, Screen[]> = {
  accountant: ['home', 'inbox', 'journal', 'invoices', 'bank', 'reports', 'close'], // F1.6
  finance_manager: ['home', 'inbox', 'journal', 'invoices', 'bank', 'reports', 'close'], // F1.7
  auditor: ['journal', 'invoices', 'bank', 'tva', 'reports', 'close', 'audit', 'integrity'], // F1.8
  sysadmin: ['users', 'security', 'logs'], // F1.9
};

/** F1.14, F1.15: the parts of Settings each role may open. */
export const SETTINGS: Partial<Record<Role, string[]>> = {
  accountant: ['parties', 'accounts'],
  finance_manager: ['company', 'parties', 'accounts', 'journals', 'bank', 'tva', 'templates', 'checklist'],
};

export function rail(role: Role): Screen[] {
  return RAILS[role];
}

/** Where each role lands: who keeps the books on Home, the auditor on Audit, the administrator on Security. */
export function landing(role: Role): string {
  return SCREENS[role === 'auditor' ? 'audit' : role === 'sysadmin' ? 'security' : 'home'].path;
}

/** P8.6: the pages, as the router has them; the guard and the sign-in page match paths through the same list, so all
 * three read a path alike (any case, decoded, whole). */
export const PAGES: { path: string; screen: Screen }[] = (Object.keys(SCREENS) as Screen[]).flatMap((s): { path: string; screen: Screen }[] =>
  s === 'settings'
    ? [{ path: '/settings', screen: s }, { path: '/settings/:part', screen: s }]
    : [{ path: SCREENS[s].path, screen: s }]);

function match(path: string): { screen: Screen; part: string | undefined } | null {
  const m = matchRoutes(PAGES, path)?.[0];
  return m ? { screen: m.route.screen, part: m.params.part } : null;
}

/** The screen a path opens, or null when no page has it (the router then opens Home). */
export function screenOf(path: string): Screen | null {
  return match(path)?.screen ?? null;
}

/** F1.10: may this role open this path? A path no page has is nobody's. */
export function allowed(role: Role, path: string): boolean {
  const m = match(path);
  if (!m || !SCREENS[m.screen].roles.includes(role)) return false;
  return m.screen !== 'settings' || m.part === undefined || (SETTINGS[role] ?? []).includes(m.part);
}
