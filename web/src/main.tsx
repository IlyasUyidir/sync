import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { createBrowserRouter, Navigate, RouterProvider } from 'react-router';
import './core/tokens.css';
import './core/base.css';
import { Shell, useSession } from './core/Shell';
import { HomeScreen } from './plugins/home/HomeScreen';

function Home() {
  return <HomeScreen session={useSession()} />;
}

const router = createBrowserRouter([
  { path: '/', element: <Navigate to="/home" replace /> },
  { element: <Shell />, children: [{ path: '/home', element: <Home /> }] },
]);

const root = document.getElementById('app');
if (!root) throw new Error('index.html has no #app');
createRoot(root).render(<StrictMode><RouterProvider router={router} /></StrictMode>);
