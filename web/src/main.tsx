import { StrictMode, type ComponentType } from 'react';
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
import { useLang } from './core/lang';
import type { ToMonth } from './core/month';
import { Failed, Unbuilt } from './core/Pages';
import { PAGES, type Screen } from './core/routes';
import { Accounts } from './core/settings/Accounts';
import { Company } from './core/settings/Company';
import { Journals } from './core/settings/Journals';
import { Parties } from './core/settings/Parties';
import { Rates } from './core/settings/Rates';
import { SettingsScreen } from './core/settings/SettingsScreen';
import { Changes } from './core/settings/frame';
import { Templates } from './core/settings/Templates';
import { Shell, useSession } from './core/Shell';
import { auth } from './core/session/session';
import { SignIn } from './core/signin/SignIn';
import { BankScreen } from './plugins/bank/BankScreen';
import { BankSettings } from './plugins/bank/BankSettings';
import { CloseScreen } from './plugins/close/CloseScreen';
import { CloseItems } from './plugins/close/ItemsPart';
import { HomeScreen } from './plugins/home/HomeScreen';
import { CommandBar } from './plugins/cmd/CommandBar';
import { InboxScreen } from './plugins/inbox/InboxScreen';
import { InvoicesScreen } from './plugins/inv/InvoicesScreen';
import { Sample } from './plugins/inv/Sample';
import { ReportsScreen } from './plugins/rep/ReportsScreen';
import { TvaScreen } from './plugins/tva/TvaScreen';
import { TvaSettings } from './plugins/tva/TvaSettings';

function Home() {
  return <HomeScreen session={useSession()} />;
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
      company: <Company sample={<Sample />} />, parties: <Parties session={session} />, accounts: <Accounts session={session} />, journals: <Journals />, bank: <BankSettings />, templates: <Templates />, checklist: <CloseItems />,
      tva: <><Changes types={['tva_rate', 'tva_setting', 'tva_deadline_rule', 'tva_cash_limit', 'tva_nondeductible_prefix']} /><Rates /><TvaSettings /></>,
    }} />
  );
}

/** The router keeps its elements as they are: a screen is drawn again, in the other language, from here. */
function Page({ of: Of }: { of: ComponentType }) {
  useLang();
  return <Of />;
}

// P8.6: every route; the shell lets each role open only its own (F1.10). A screen whose slice is not built shows its title.
const BUILT: Partial<Record<Screen, RouteObject>> = {
  audit: { element: <Page of={Audit} /> },
  bank: { element: <Page of={Bank} /> },
  close: { element: <Page of={Close} /> },
  home: { element: <Page of={Home} /> },
  inbox: { element: <Page of={Inbox} /> },
  integrity: { element: <Page of={IntegrityScreen} /> },
  invoices: { element: <Page of={Invoices} /> },
  journal: { element: <Page of={Journal} /> },
  logs: { element: <Page of={LogsScreen} /> },
  reports: { element: <Page of={Reports} /> },
  security: { element: <Page of={SecurityScreen} /> },
  settings: { element: <Page of={Settings} /> },
  tva: { element: <Page of={Tva} /> },
  users: { element: <Page of={UsersScreen} /> },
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
