import { useEffect, useRef, useState, type KeyboardEvent, type ReactNode } from 'react';
import { NavLink } from 'react-router';
import type { Session } from '../session/session';
import { auth, firstName, initials, roleName } from '../session/session';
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

export function Rail({ session }: { session: Session }) {
  const who = `${firstName(session.fullName)}, ${roleName(session.role)}`;
  return (
    <nav className="rail" aria-label="Screens">
      <Logo />
      {railItems(session).map((it) => (
        <NavLink key={it.to} to={it.to} className="rail-item" aria-label={it.label}>{it.icon}</NavLink>
      ))}
      <i className="rail-rule" aria-hidden="true"></i>
      <Avatar session={session} who={who} />
    </nav>
  );
}

// P8.8: the avatar opens the account menu, as the mockup's does (the avatar a button, the menu its sign-out);
// its look is built from the tokens (P7.12: to approve).
function Avatar({ session, who }: { session: Session; who: string }) {
  const [open, setOpen] = useState(false);
  const avatar = useRef<HTMLSpanElement>(null);
  const menu = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return undefined;
    menu.current?.querySelector('button')?.focus();
    const away = (e: PointerEvent) => {
      if (e.target instanceof Node && !menu.current?.contains(e.target) && !avatar.current?.contains(e.target)) setOpen(false);
    };
    document.addEventListener('pointerdown', away);
    return () => document.removeEventListener('pointerdown', away);
  }, [open]);
  const key = (e: KeyboardEvent) => {
    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpen(!open); }
  };
  const close = (e: KeyboardEvent) => {
    if (e.key === 'Escape') { setOpen(false); avatar.current?.focus(); }
  };
  return (
    <>
      <span ref={avatar} className="avatar" title={who} role="button" tabIndex={0} aria-haspopup="menu" aria-expanded={open}
        aria-label={`Account menu, ${who}`} onClick={() => setOpen(!open)} onKeyDown={key}>{initials(session.fullName)}</span>
      {open ? (
        <div ref={menu} className="account" role="menu" aria-label="Account" onKeyDown={close}>
          <p className="account-who">{`${session.fullName} · ${roleName(session.role)}`}</p>
          <button className="account-out" type="button" role="menuitem" onClick={() => void auth.signOut()}>Sign out</button>
        </div>
      ) : null}
    </>
  );
}
