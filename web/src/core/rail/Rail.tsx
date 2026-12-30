import { useEffect, useRef, useState, type KeyboardEvent, type ReactNode } from 'react';
import { NavLink, useNavigate } from 'react-router';
import { LangSwitch } from '../components/LangSwitch';
import type { Session } from '../session/session';
import { auth, firstName, initials, roleName } from '../session/session';
import {
  AuditIcon, BankIcon, CloseIcon, HomeIcon, InboxIcon, IntegrityIcon, InvoicesIcon, JournalIcon, Logo, LogsIcon,
  ReportsIcon, SecurityIcon, TvaIcon, UsersIcon,
} from '../icons';
import { rail, SCREENS, SETTINGS, type Screen } from '../routes';
import './rail.css';
import { tr } from '../lang';

type Item = { to: string; label: string; icon: ReactNode };

const ICONS: Partial<Record<Screen, ReactNode>> = {
  home: <HomeIcon />, inbox: <InboxIcon />, journal: <JournalIcon />, invoices: <InvoicesIcon />, bank: <BankIcon />,
  tva: <TvaIcon />, reports: <ReportsIcon />, close: <CloseIcon />, audit: <AuditIcon />, integrity: <IntegrityIcon />,
  users: <UsersIcon />, security: <SecurityIcon />, logs: <LogsIcon />,
};

// F1.6 to F1.9: each role's items, in its order (the mockup's seven for `accountant` and `finance_manager`).
export function railItems(session: Session): Item[] {
  return rail(session.role).map((s) => ({ to: SCREENS[s].path, label: tr(SCREENS[s].label), icon: ICONS[s] }));
}

export function Rail({ session }: { session: Session }) {
  const who = `${firstName(session.fullName)}, ${roleName(session.role)}`;
  return (
    <nav className="rail" aria-label={tr('Screens')}>
      <Logo />
      {railItems(session).map((it) => (
        <NavLink key={it.to} to={it.to} className="rail-item" aria-label={it.label}>{it.icon}</NavLink>
      ))}
      <i className="rail-rule" aria-hidden="true"></i>
      <LangSwitch />
      <Avatar session={session} who={who} />
    </nav>
  );
}

// P8.8: the avatar opens the account menu, as the mockup's does (the avatar a button, the menu its sign-out);
// its look is built from the tokens (P7.12: to approve).
function Avatar({ session, who }: { session: Session; who: string }) {
  const [open, setOpen] = useState(false);
  const go = useNavigate();
  const settings = SETTINGS[session.role]?.[0];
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
        aria-label={tr`Account menu, ${who}`} onClick={() => setOpen(!open)} onKeyDown={key}>{initials(session.fullName)}</span>
      {open ? (
        <div ref={menu} className="account" role="menu" aria-label={tr('Account')} onKeyDown={close}>
          <p className="account-who">{`${session.fullName} · ${roleName(session.role)}`}</p>
          {/* F1.6, F1.7: Settings from the avatar menu */}
          {settings ? (
            <button className="account-item" type="button" role="menuitem"
              onClick={() => { setOpen(false); void go(`/settings/${settings}`); }}>{tr('Settings')}</button>
          ) : null}
          <button className="account-out" type="button" role="menuitem" onClick={() => void auth.signOut()}>{tr('Sign out')}</button>
        </div>
      ) : null}
    </>
  );
}
