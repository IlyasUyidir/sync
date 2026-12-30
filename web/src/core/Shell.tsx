import { useEffect } from 'react';
import { Navigate, Outlet, useLocation, useNavigate, useOutletContext } from 'react-router';
import { onMonth, type ToMonth } from './month';
import { NotAllowed } from './Pages';
import { Rail } from './rail/Rail';
import { allowed, landing, screenOf } from './routes';
import { useAuth, type Session } from './session/session';
import './shell.css';
import { useLang } from './lang';

/** P8.6, F1.1: a signed-in page; signed out, the sign-in page with the reason, and back here after. F1.10: another role's
 * page shows "not allowed" and calls nothing (F1.23). */
export function Shell() {
  const state = useAuth();
  useLang();
  const { pathname } = useLocation();
  const go = useNavigate();
  useEffect(() => { onMonth((month) => { void go('/journal', { state: { month } satisfies ToMonth }); }); }, [go]);
  if (state.kind === 'loading') return null;
  if (state.kind !== 'in') return <Navigate to="/" replace state={{ from: pathname }} />;
  const session = state.session;
  const screen = screenOf(pathname);
  // a page nobody has, and Home for who has none: their own first page
  if (screen === null || (screen === 'home' && !allowed(session.role, pathname))) return <Navigate to={landing(session.role)} replace />;
  return (
    <div className="shell">
      <Rail session={session} />
      <main className={screen === 'home' ? 'shell-main home' : 'shell-main'}><div className="shell-page">
        {!allowed(session.role, pathname) ? <NotAllowed session={session} screen={screen} /> : <Outlet context={session} />}
      </div></main>
    </div>
  );
}

export function useSession(): Session {
  return useOutletContext<Session>();
}
