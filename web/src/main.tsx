import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { createBrowserRouter, Navigate, RouterProvider, useLocation, type RouteObject } from 'react-router';
import './core/tokens.css';
import './core/base.css';
import { JournalScreen, type At } from './core/journal/JournalScreen';
import type { ToInvoice } from './core/journal/rows';
import { Failed, Settings, Unbuilt } from './core/Pages';
import { PAGES, type Screen } from './core/routes';
import { Shell, useSession } from './core/Shell';
import { auth } from './core/session/session';
import { SignIn } from './core/signin/SignIn';
import { BankScreen } from './plugins/bank/BankScreen';
import { CloseScreen } from './plugins/close/CloseScreen';
import { RoleHome } from './plugins/home/Summaries';
import { InboxScreen } from './plugins/inbox/InboxScreen';
import { InvoicesScreen } from './plugins/inv/InvoicesScreen';
import { ReportsScreen } from './plugins/rep/ReportsScreen';

function Home() {
  return <RoleHome session={useSession()} />;
}

function Journal() {
  return <JournalScreen session={useSession()} at={useLocation().state as At | null} />;
}

function Inbox() {
  return <InboxScreen session={useSession()} />;
}

function Invoices() {
  return <InvoicesScreen session={useSession()} at={useLocation().state as ToInvoice | null} />;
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

// P8.6: every route; the shell lets each role open only its own (F1.10). A screen whose slice is not built shows its title.
const BUILT: Partial<Record<Screen, RouteObject>> = {
  bank: { element: <Bank /> },
  close: { element: <Close /> },
  home: { element: <Home /> },
  inbox: { element: <Inbox /> },
  invoices: { element: <Invoices /> },
  journal: { element: <Journal /> },
  reports: { element: <Reports /> },
  settings: { element: <Settings /> },
};

const pages: RouteObject[] = PAGES.map(({ path, screen }) =>
  ({ path, errorElement: <Failed />, element: <Unbuilt screen={screen} />, ...BUILT[screen] }));

const router = createBrowserRouter([
  { path: '/', element: <SignIn />, errorElement: <Failed /> },
  { element: <Shell />, errorElement: <Failed />, children: [...pages, { path: '*', element: <Navigate to="/home" replace /> }] },
]);

void auth.start(); // F1.3

const root = document.getElementById('app');
if (!root) throw new Error('index.html has no #app');
createRoot(root).render(<StrictMode><RouterProvider router={router} /></StrictMode>);
