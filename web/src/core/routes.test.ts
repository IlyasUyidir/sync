// @vitest-environment node
// P8.6, F1.6 to F1.10: the rails and the route rights, role by role.
import { describe, expect, it } from 'vitest';
import { allowed, landing, rail, SCREENS, screenOf } from './routes';
import type { Role } from './session/session';

const labels = (r: Role) => rail(r).map((s) => SCREENS[s].label);

describe('F1.6 to F1.9', () => {
  it('each role has exactly its rail, in its order', () => {
    const books = ['Home', 'Inbox', 'Journal', 'Invoices', 'Bank', 'Reports', 'Close'];
    expect(labels('accountant')).toEqual(books);
    expect(labels('finance_manager')).toEqual(books);
    expect(labels('auditor')).toEqual(['Journal', 'Invoices', 'Bank', 'TVA', 'Reports', 'Close', 'Audit', 'Integrity']);
    expect(labels('sysadmin')).toEqual(['Users', 'Security', 'Technical logs']);
  });
});

describe('F1.10, F1.23', () => {
  it('each role lands on a page of its own; Home is for who keeps the books', () => {
    const roles: Role[] = ['accountant', 'finance_manager', 'auditor', 'sysadmin'];
    expect(roles.map(landing)).toEqual(['/home', '/home', '/audit', '/security']);
    for (const r of roles) expect(allowed(r, landing(r))).toBe(true);
    expect(roles.map((r) => allowed(r, '/home'))).toEqual([true, true, false, false]);
  });
  it('a role opens its rail, TVA and Settings as the rules say, and nothing of another role', () => {
    for (const r of ['accountant', 'finance_manager', 'auditor', 'sysadmin'] as Role[]) {
      for (const s of rail(r)) expect(allowed(r, SCREENS[s].path)).toBe(true);
    }
    expect(allowed('accountant', '/tva')).toBe(true);
    expect(allowed('accountant', '/users')).toBe(false);
    expect(allowed('auditor', '/inbox')).toBe(false);
    expect(allowed('auditor', '/settings/parties')).toBe(false);
    expect(allowed('sysadmin', '/audit')).toBe(true);
    for (const p of ['/inbox', '/journal', '/invoices', '/bank', '/tva', '/reports', '/close', '/settings/parties', '/integrity']) {
      expect(allowed('sysadmin', p)).toBe(false);
    }
    expect(allowed('accountant', '/settings/accounts')).toBe(true);
    expect(allowed('accountant', '/settings/company')).toBe(false); // F1.14
    expect(allowed('finance_manager', '/settings/company')).toBe(true); // F1.15
    expect(allowed('finance_manager', '/settings/bank')).toBe(true);
    expect(allowed('accountant', '/settings/bank')).toBe(false);
    expect(allowed('finance_manager', '/nowhere')).toBe(false);
  });
});

describe('P8.6', () => {
  it('the guard reads a path as the router does: any case, decoded, whole', () => {
    expect(screenOf('/Journal')).toBe('journal'); // the router matches without case
    expect(allowed('sysadmin', '/Journal')).toBe(false);
    expect(allowed('accountant', '/Settings/company')).toBe(false);
    expect(allowed('accountant', '/settings/%70arties')).toBe(true); // the router decodes the part
    expect(screenOf('/users/other')).toBeNull(); // no page has it: the router's wildcard opens Home
    expect(screenOf('/settings/parties/other')).toBeNull();
    expect(screenOf('/settings')).toBe('settings');
  });
});
