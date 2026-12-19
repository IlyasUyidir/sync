import type { ReactNode } from 'react';
import { NavLink } from 'react-router';
import type { Session } from '../session/session';
import { roleName } from '../session/session';
import {
  BankIcon, CloseIcon, HomeIcon, InboxIcon, InvoicesIcon, JournalIcon, Logo, ReportsIcon,
} from '../icons';
import './rail.css';

type Item = { to: string; label: string; icon: ReactNode };

// F1.6, F1.7: the mockup's seven items for `accountant` and `finance_manager`.
const BOOKS: Item[] = [
  { to: '/home', label: 'Home', icon: <HomeIcon /> },
  { to: '/inbox', label: 'Inbox', icon: <InboxIcon /> },
  { to: '/journal', label: 'Journal', icon: <JournalIcon /> },
  { to: '/invoices', label: 'Invoices', icon: <InvoicesIcon /> },
  { to: '/bank', label: 'Bank', icon: <BankIcon /> },
  { to: '/reports', label: 'Reports', icon: <ReportsIcon /> },
  { to: '/close', label: 'Close', icon: <CloseIcon /> },
];

export function railItems(session: Session): Item[] {
  return session.role === 'accountant' || session.role === 'finance_manager' ? BOOKS : [];
}

export function initials(fullName: string): string {
  return fullName.split(/\s+/).filter(Boolean).map((w) => w[0]?.toUpperCase() ?? '').join('').slice(0, 2);
}

export function Rail({ session }: { session: Session }) {
  const who = `${session.fullName.split(/\s+/)[0] ?? ''}, ${roleName(session.role)}`;
  return (
    <nav className="rail" aria-label="Screens">
      <Logo />
      {railItems(session).map((it) => (
        <NavLink key={it.to} to={it.to} className="rail-item" aria-label={it.label}>{it.icon}</NavLink>
      ))}
      <i className="rail-rule" aria-hidden="true"></i>
      <span className="avatar" title={who} role="img" aria-label={`Signed in as ${who}`}>{initials(session.fullName)}</span>
    </nav>
  );
}
