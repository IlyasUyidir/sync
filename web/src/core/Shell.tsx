import { useEffect, useState } from 'react';
import { Outlet, useOutletContext } from 'react-router';
import { Rail } from './rail/Rail';
import { resume, type Session } from './session/session';
import './shell.css';

export function Shell() {
  const [session, setSession] = useState<Session | null | undefined>(undefined);
  useEffect(() => {
    let live = true;
    void resume().then((s) => { if (live) setSession(s); });
    return () => { live = false; };
  }, []);
  if (session === undefined) return null;
  if (session === null) return null; // the sign-in page comes with F1.1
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
