import { useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react';
import { Navigate, useLocation } from 'react-router';
import { ApiError } from '../api/client';
import { LangSwitch } from '../components/LangSwitch';
import { allowed, landing } from '../routes';
import { auth, useAuth, type Reason } from '../session/session';
import { startInk } from './drawing';
import './signin.css';
import { sayDb, tr, useLang } from '../lang';

// P9.8: the mockup's sign-in page, its markup unchanged; F1.1: sign-in, must-change-password, and the reason for
// being signed out. Each text node and element is the mockup's, so the still frame is the golden's to the pixel (P7-5).

function Said({ reason }: { reason: Reason | null }) {
  if (!reason) return null;
  return <p className="said" role="alert">{sayDb(reason.sentence)}{reason.code ? <small>{reason.code}</small> : null}</p>;
}

function Eye({ shown, onClick }: { shown: boolean; onClick: () => void }) {
  return (
    <button id="eye" aria-label={shown ? tr('Hide password') : tr('Show password')} aria-pressed={shown ? 'true' : 'false'} type="button"
      onClick={onClick}>
      <svg viewBox="0 0 24 24"><path d="M1.8 12S5.5 5.5 12 5.5 22.2 12 22.2 12 18.5 18.5 12 18.5 1.8 12 1.8 12Z" /><circle cx="12" cy="12" r="3" /><path className="cross" d="m3 3 18 18" /></svg>
    </button>
  );
}

function Submit({ children }: { children: string }) {
  return <button id="submit" type="submit">{children}<svg viewBox="0 0 24 24"><path d="M3 12h17m-7-7 7 7-7 7" /></svg></button>;
}

function Card({ title, label, onSubmit, children }: { title: string; label: string; onSubmit: (e: FormEvent) => void; children: ReactNode }) {
  return (
    <form aria-label={label} autoComplete="off" onSubmit={onSubmit}>
      <div className="head"><h1>{title}</h1><svg className="mark" viewBox="0 0 30 30" aria-hidden="true"><rect className="mark-a" x="2" y="8" width="18" height="5" rx="2.5" stroke="none" /><rect className="mark-b" x="10" y="17" width="18" height="5" rx="2.5" stroke="none" /></svg></div>
      {children}
    </form>
  );
}

function refusal(e: unknown): Reason {
  return e instanceof ApiError ? { sentence: e.message, code: e.code } : { sentence: tr('The server cannot be reached, try again'), code: '' };
}

// C1.2: no field cuts what is typed; a value the database refuses is refused with its reason (exported for the tests)
export function SignInForm({ reason }: { reason: Reason | null }) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [shown, setShown] = useState(false);
  const [said, setSaid] = useState<Reason | null>(null);
  const [busy, setBusy] = useState(false);
  async function submit(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    setShown(false);
    try {
      await auth.signIn(email, password);
    } catch (err) {
      setSaid(refusal(err));
      setPassword('');
    } finally {
      setBusy(false);
    }
  }
  return (
    <Card title={tr('Sign in')} label={tr('Sign in')} onSubmit={(e) => void submit(e)}>
      <div className="row"><label htmlFor="email">{tr('Email')}</label>
        <input id="email" type="email" autoComplete="username" required spellCheck={false} autoCapitalize="none"
          value={email} onChange={(e) => setEmail(e.target.value)} />
      </div>
      <div className="row"><label htmlFor="password">{tr('Password')}</label>
        <input id="password" type={shown ? 'text' : 'password'} autoComplete="current-password" required
          value={password} onChange={(e) => setPassword(e.target.value)} />
        <Eye shown={shown} onClick={() => setShown(!shown)} />
      </div>
      <Said reason={said ?? reason} />
      <div className="foot"><Submit>{tr('Sign in')}</Submit></div>
    </Card>
  );
}

// F1.1, C1.41: a temporary password is changed before anything else (P7.12: its look is to approve)
export function ChangeForm({ reason }: { reason: Reason | null }) {
  const [old, setOld] = useState('');
  const [next, setNext] = useState('');
  const [said, setSaid] = useState<Reason | null>(null);
  const [busy, setBusy] = useState(false);
  async function submit(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    try {
      await auth.changePassword(old, next);
    } catch (err) {
      setSaid(refusal(err));
    } finally {
      setBusy(false);
    }
  }
  return (
    <Card title={tr('New password')} label={tr('Change your password')} onSubmit={(e) => void submit(e)}>
      <div className="row"><label htmlFor="old">{tr('Current password')}</label>
        <input id="old" type="password" autoComplete="current-password" required value={old}
          onChange={(e) => setOld(e.target.value)} />
      </div>
      <div className="row"><label htmlFor="new">{tr('New password, 12 to 72 bytes')}</label>
        <input id="new" type="password" autoComplete="new-password" required value={next}
          onChange={(e) => setNext(e.target.value)} />
      </div>
      <Said reason={said ?? reason} />
      <div className="foot"><Submit>{tr('Change password')}</Submit></div>
    </Card>
  );
}

function Page({ children }: { children: ReactNode }) {
  const lang = useLang();
  useEffect(() => { document.title = tr('Sync — Sign in'); }, [lang]);
  const page = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const root = page.current;
    const q = <T extends Element>(s: string) => root?.querySelector<T>(s) ?? null;
    const parts = {
      page: root, login: q<HTMLElement>('#login'), canvas: q<HTMLCanvasElement>('#ink'), movie: q<HTMLVideoElement>('video'),
      still: q<HTMLImageElement>('#still'), nav: q<HTMLElement>('nav'), toggle: q<HTMLButtonElement>('#toggle'),
      again: q<HTMLButtonElement>('#again'),
    };
    const { page: p, login, canvas, movie, still, nav, toggle, again } = parts;
    if (!p || !login || !canvas || !movie || !still || !nav || !toggle || !again) return undefined;
    return startInk({ page: p, login, canvas, movie, still, nav, toggle, again });
  }, []);
  return (
    <div className="signin" ref={page}>
      <main id="login" aria-label="Sync">
        <div id="wall" role="img" aria-label={tr('Graphite ink forming the word sync')}>
          <canvas id="ink" aria-hidden="true"></canvas>
          <video hidden muted playsInline preload="none" aria-hidden="true"></video>
          <img id="still" alt="" hidden src="/signin/still.png" />
        </div>
        <LangSwitch />
        {children}
        <nav aria-label={tr('Ink animation')}>
          <button id="again" title={tr('Replay ink (R)')} aria-label={tr('Replay animation')}><svg viewBox="0 0 24 24"><path d="M3.5 10a8.5 8.5 0 1 1 1.7 7M3.5 4v6h6" /></svg></button>
          <button id="toggle" title={tr('Pause (Space)')} aria-label={tr('Pause')}><svg id="pause" viewBox="0 0 24 24" strokeWidth="3"><path d="M8 5v14M16 5v14" /></svg><svg id="play" viewBox="0 0 24 24"><path d="M7 4l13 8-13 8Z" fill="currentColor" /></svg></button>
        </nav>
      </main>
    </div>
  );
}

/** P8.6: `/`. Signed in, it goes on to the page the user came for, when the role may open it (F1.10); else where the role lands. */
export function SignIn() {
  const state = useAuth();
  useLang();
  const from = (useLocation().state as { from?: string } | null)?.from;
  if (state.kind === 'loading') return null;
  if (state.kind === 'in') return <Navigate to={from && allowed(state.session.role, from) ? from : landing(state.session.role)} replace />;
  return <Page>{state.kind === 'change' ? <ChangeForm reason={state.reason} /> : <SignInForm reason={state.reason} />}</Page>;
}
