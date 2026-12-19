import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { createBrowserRouter, Navigate, RouterProvider, type RouteObject } from 'react-router';
import './core/tokens.css';
import './core/base.css';
import { Failed, Settings, Unbuilt } from './core/Pages';
import { SCREENS, type Screen } from './core/routes';
import { Shell, useSession } from './core/Shell';
import { auth } from './core/session/session';
import { SignIn } from './core/signin/SignIn';
import { RoleHome } from './plugins/home/Summaries';

function Home() {
  return <RoleHome session={useSession()} />;
}

// P8.6: every route; the shell lets each role open only its own (F1.10). A screen whose slice is not built shows its title.
const BUILT: Partial<Record<Screen, RouteObject>> = {
  home: { element: <Home /> },
  settings: { element: <Settings /> },
};

const pages: RouteObject[] = (Object.keys(SCREENS) as Screen[]).flatMap((s) => {
  const route = { errorElement: <Failed />, element: <Unbuilt screen={s} />, ...BUILT[s] };
  return s === 'settings'
    ? [{ ...route, path: '/settings' }, { ...route, path: '/settings/:part' }]
    : [{ ...route, path: SCREENS[s].path }];
});

const router = createBrowserRouter([
  { path: '/', element: <SignIn />, errorElement: <Failed /> },
  { element: <Shell />, errorElement: <Failed />, children: [...pages, { path: '*', element: <Navigate to="/home" replace /> }] },
]);

void auth.start(); // F1.3

const root = document.getElementById('app');
if (!root) throw new Error('index.html has no #app');
createRoot(root).render(<StrictMode><RouterProvider router={router} /></StrictMode>);
