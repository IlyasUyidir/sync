import { Navigate, Outlet, useLocation, useOutletContext } from 'react-router';
import { Rail } from './rail/Rail';
import { useAuth, type Session } from './session/session';
import './shell.css';

/** P8.6, F1.1: a signed-in page; signed out, the sign-in page with the reason, and back here after. */
export function Shell() {
  const state = useAuth();
  const { pathname } = useLocation();
  if (state.kind === 'loading') return null;
  if (state.kind !== 'in') return <Navigate to="/" replace state={{ from: pathname }} />;
  const session = state.session;
  return (
    <div className="shell">
      <Rail session={session} />
      <main className="shell-main"><div className="shell-page"><Outlet context={session} /></div></main>
    </div>
  );
}

export function useSession(): Session {
  return useOutletContext<Session>();
}
