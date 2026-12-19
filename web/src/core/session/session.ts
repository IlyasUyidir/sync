import { rpc, setToken } from '../api/client';
import type { IsoDate } from '../format';

export type Role = 'accountant' | 'finance_manager' | 'auditor' | 'sysadmin';

export type Session = { fullName: string; role: Role; today: IsoDate; demo: boolean };

type Whoami = { user: { full_name: string }; role: Role; today: IsoDate; demo: boolean };

const ROLE_NAMES: Record<Role, string> = {
  accountant: 'Accountant', finance_manager: 'Finance manager', auditor: 'Auditor', sysadmin: 'System admin',
};

export function roleName(r: Role): string {
  return ROLE_NAMES[r];
}

// F1.3: on page load the UI asks core.refresh for an access token (the refresh cookie is httpOnly).
export async function resume(): Promise<Session | null> {
  try {
    const r = await rpc<{ access_token: string }>('core', 'refresh');
    setToken(r.access_token);
  } catch {
    setToken(null);
    return null;
  }
  const w = await rpc<Whoami>('core', 'whoami');
  return { fullName: w.user.full_name, role: w.role, today: w.today, demo: w.demo };
}
