import { Fragment, useMemo, useState, type ReactNode } from 'react';
import { NavLink, Navigate, useParams } from 'react-router';
import { Header } from '../header/Header';
import { SETTINGS } from '../routes';
import type { Session } from '../session/session';
import { Slot, type Slots } from './frame';
import '../page/stage.css';
import './settings.css';
import { msg, tr } from '../lang';

const NAMES: Record<string, string> = {
  company: msg('Company'), parties: msg('Customers and suppliers'), accounts: msg('Accounts'), journals: msg('Journals'), bank: msg('Bank'), tva: 'TVA', templates: msg('Templates'), checklist: msg('Checklist'),
};

/** F1.14, F1.15: the settings of the role, a part at a time. `parts`: what each opens; the router gives them, so the core knows no plugin (P8.2). */
export function SettingsScreen({ session, parts }: { session: Session; parts: Record<string, ReactNode> }) {
  const { part } = useParams();
  const mine = SETTINGS[session.role] ?? [];
  const [headline, say] = useState('');
  const [bar, setBar] = useState<HTMLElement | null>(null);
  const [under, setUnder] = useState<HTMLElement | null>(null);
  const [tools, setTools] = useState<HTMLElement | null>(null);
  const slots = useMemo<Slots>(() => ({ say, bar, under, tools }), [bar, under, tools]);
  if (!part && mine[0]) return <Navigate to={`/settings/${mine[0]}`} replace />;
  return (
    <Slot value={slots}>
      <Header title={tr('Settings')} headline={headline} tools={<div className="st-tools" ref={setTools}></div>} />
      <div className="st-bar">
        <nav className="st-tabs" aria-label={tr('Settings')}>{mine.map((p) => <NavLink key={p} to={`/settings/${p}`}>{tr(NAMES[p] ?? p)}</NavLink>)}</nav>
        <div className="st-acts" ref={setBar}></div>
      </div>
      <div className="st-why" ref={setUnder}></div>
      <Fragment key={part}>{part ? parts[part] : null}</Fragment>
    </Slot>
  );
}
