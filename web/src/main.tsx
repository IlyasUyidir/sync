import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { createBrowserRouter, Navigate, Outlet, RouterProvider, useLocation, type RouteObject } from 'react-router';
import './core/tokens.css';
import './core/base.css';
import { AuditScreen } from './core/admin/AuditScreen';
import { IntegrityScreen } from './core/admin/IntegrityScreen';
import { LogsScreen } from './core/admin/LogsScreen';
import { SecurityScreen } from './core/admin/SecurityScreen';
import { UsersScreen } from './core/admin/UsersScreen';
import { JournalScreen, type At } from './core/journal/JournalScreen';
import type { ToInvoice } from './core/journal/rows';
import type { ToMonth } from './core/month';
import { Failed, Unbuilt } from './core/Pages';
import { PAGES, type Screen } from './core/routes';
import { Accounts } from './core/settings/Accounts';
import { Company } from './core/settings/Company';
import { Journals } from './core/settings/Journals';
import { Parties } from './core/settings/Parties';
import { Rates } from './core/settings/Rates';
import { History, SettingsScreen } from './core/settings/SettingsScreen';
import { Templates } from './core/settings/Templates';
import { Shell, useSession } from './core/Shell';
import { auth } from './core/session/session';
import { SignIn } from './core/signin/SignIn';
import { BankScreen } from './plugins/bank/BankScreen';
import { BankAccounts, BankRules } from './plugins/bank/BankSettings';
import { CloseScreen } from './plugins/close/CloseScreen';
import { CloseItems } from './plugins/close/ItemsPart';
import { RoleHome } from './plugins/home/Summaries';
import { CommandBar } from './plugins/cmd/CommandBar';
import { InboxScreen } from './plugins/inbox/InboxScreen';
import { InvoicesScreen } from './plugins/inv/InvoicesScreen';
import { ReportsScreen } from './plugins/rep/ReportsScreen';
import { TvaScreen } from './plugins/tva/TvaScreen';
import { TvaSettings } from './plugins/tva/TvaSettings';

function Home() {
  return <RoleHome session={useSession()} />;
}

function Journal() {
  const { state, key } = useLocation();
  // F10.19: opened on a row from the page itself, it starts again on that row
  const to = state as At | ToMonth | null;
  return <JournalScreen key={state === null ? 'plain' : key} session={useSession()} at={to && 'row' in to ? to : null} on={to && 'month' in to ? to.month : null} />;
}

function Inbox() {
  return <InboxScreen session={useSession()} />;
}

function Invoices() {
  const { state, key } = useLocation();
  return <InvoicesScreen key={state === null ? 'plain' : key} session={useSession()} at={state as ToInvoice | null} />;
}

function Close() {
  return <CloseScreen session={useSession()} />;
}

function Bank() {
  return <BankScreen session={useSession()} />;
}

function Reports() {
  return <ReportsScreen session={useSession()} />;
}

function Audit() {
  return <AuditScreen session={useSession()} />;
}

function Tva() {
  return <TvaScreen session={useSession()} />;
}

// F1.14, F1.15: the core's parts and the plugins'
function Settings() {
  const session = useSession();
  return (
    <SettingsScreen session={session} parts={{
      parties: <Parties session={session} />, accounts: <Accounts />, company: <Company />, journals: <Journals />, templates: <Templates />, 'bank-accounts': <BankAccounts />, 'bank-rules': <BankRules />, checklist: <CloseItems />,
      tva: <div className="pg pg-two"><div className="pg-side"><TvaSettings /></div><div className="pg-side"><Rates /><History types={['tva_setting', 'tva_deadline_rule', 'tva_cash_limit', 'tva_nondeductible_prefix', 'tva_rate']} /></div></div>,
    }} />
  );
}

// P8.6: every route; the shell lets each role open only its own (F1.10). A screen whose slice is not built shows its title.
const BUILT: Partial<Record<Screen, RouteObject>> = {
  audit: { element: <Audit /> },
  bank: { element: <Bank /> },
  close: { element: <Close /> },
  home: { element: <Home /> },
  inbox: { element: <Inbox /> },
  integrity: { element: <IntegrityScreen /> },
  invoices: { element: <Invoices /> },
  journal: { element: <Journal /> },
  logs: { element: <LogsScreen /> },
  reports: { element: <Reports /> },
  security: { element: <SecurityScreen /> },
  settings: { element: <Settings /> },
  tva: { element: <Tva /> },
  users: { element: <UsersScreen /> },
};

const pages: RouteObject[] = PAGES.map(({ path, screen }) =>
  ({ path, errorElement: <Failed />, element: <Unbuilt screen={screen} />, ...BUILT[screen] }));

// F10.1: the bar opens on every page, the sign-in page included
const router = createBrowserRouter([{
  element: <><Outlet /><CommandBar /></>,
  children: [
    { path: '/', element: <SignIn />, errorElement: <Failed /> },
    { element: <Shell />, errorElement: <Failed />, children: [...pages, { path: '*', element: <Navigate to="/home" replace /> }] },
  ],
}]);

void auth.start(); // F1.3

const root = document.getElementById('app');
if (!root) throw new Error('index.html has no #app');
createRoot(root).render(<StrictMode><RouterProvider router={router} /></StrictMode>);
