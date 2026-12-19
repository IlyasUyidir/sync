import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { createBrowserRouter, RouterProvider } from 'react-router';
import './core/tokens.css';
import './core/base.css';
import { Shell, useSession } from './core/Shell';
import { auth } from './core/session/session';
import { SignIn } from './core/signin/SignIn';
import { HomeScreen } from './plugins/home/HomeScreen';

function Home() {
  return <HomeScreen session={useSession()} />;
}

function Failed() {
  return <p className="failed">Something went wrong. Reload the page.</p>;
}

const router = createBrowserRouter([
  { path: '/', element: <SignIn />, errorElement: <Failed /> },
  { element: <Shell />, errorElement: <Failed />, children: [{ path: '/home', element: <Home /> }] },
]);

void auth.start(); // F1.3

const root = document.getElementById('app');
if (!root) throw new Error('index.html has no #app');
createRoot(root).render(<StrictMode><RouterProvider router={router} /></StrictMode>);
