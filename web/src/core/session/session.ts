import { useSyncExternalStore } from 'react';
import { ApiError, call, onAuth, rpc, setToken } from '../api/client';
import { invalidate } from '../api/useRpc';
import type { IsoDate } from '../format';

export type Role = 'accountant' | 'finance_manager' | 'auditor' | 'sysadmin';

export type Session = { userId: string; fullName: string; role: Role; today: IsoDate; demo: boolean };

/** Why the sign-in page shows: a sentence, and the database's code when it gave one (G6.2). */
export type Reason = { sentence: string; code: string };

export type AuthState =
  | { kind: 'loading' }
  | { kind: 'out'; reason: Reason | null }
  | { kind: 'change'; reason: Reason | null }
  | { kind: 'in'; session: Session };

type Whoami = { user: { id: string; full_name: string }; role: Role; today: IsoDate; demo: boolean };
type Token = { access_token: string; expires_in: number };
type Login = Token & { user: { id: string; role: Role; must_change_password: boolean } };
type Claims = { sub: string; role: Role; exp: number };
type Message = { kind: 'token'; token: string } | { kind: 'signout' };

// F1.1: the reasons the UI knows itself; a refusal of the database comes with its own sentence and code.
export const REASONS = {
  idle: { sentence: 'Signed out after 30 minutes without activity', code: '' },
  other: { sentence: 'Signed in as someone else in this browser', code: '' },
  role: { sentence: 'Your role changed: sign in again', code: '' },
  cookies: { sentence: 'Cookies are blocked in this browser: a reload signs you out', code: '' },
} satisfies Record<string, Reason>;

const IDLE_MS = 30 * 60_000; // F1.4
const EARLY_MS = 60_000; // F1.4: about 1 minute before expiry

const ROLE_NAMES: Record<Role, string> = {
  accountant: 'Accountant', finance_manager: 'Finance manager', auditor: 'Auditor', sysadmin: 'System admin',
};

export function roleName(r: Role): string {
  return ROLE_NAMES[r];
}

export function firstName(fullName: string): string {
  return fullName.split(/\s+/)[0] ?? '';
}

export function initials(fullName: string): string {
  return fullName.split(/\s+/).filter(Boolean).map((w) => w[0]?.toUpperCase() ?? '').join('').slice(0, 2);
}

function claimsOf(token: string): Claims | null {
  try {
    const part = (token.split('.')[1] ?? '').replace(/-/g, '+').replace(/_/g, '/');
    return JSON.parse(atob(part.padEnd(part.length + ((4 - (part.length % 4)) % 4), '='))) as Claims;
  } catch {
    return null;
  }
}

function reasonOf(e: unknown): Reason {
  return e instanceof ApiError ? { sentence: e.message, code: e.code } : { sentence: 'Sign-in failed, try again', code: '' };
}

/** What the store needs from the browser; the tests give their own. */
export type Env = {
  now: () => number;
  /** F1.5: one tab refreshes at a time. */
  lock: <T>(run: () => Promise<T>) => Promise<T>;
  /** F1.5: the new token goes to the other tabs. */
  channel: { post: (m: Message) => void; listen: (f: (m: Message) => void) => void } | null;
  /** F1.4: the user acted. */
  onActivity: (f: () => void) => void;
  cookies: () => boolean;
};

export function browserEnv(): Env {
  let ch: BroadcastChannel | undefined;
  const open = () => (ch ??= new BroadcastChannel('sync-session'));
  return {
    now: () => Date.now(),
    lock: (run) => (navigator.locks ? navigator.locks.request('sync-refresh', run) : run()),
    channel: typeof BroadcastChannel === 'undefined' ? null : {
      post: (m) => open().postMessage(m),
      listen: (f) => { open().onmessage = (e: MessageEvent<Message>) => f(e.data); },
    },
    onActivity: (f) => { for (const t of ['pointerdown', 'keydown', 'wheel']) addEventListener(t, f, { passive: true }); },
    cookies: () => navigator.cookieEnabled,
  };
}

export function createAuth(env: Env) {
  let state: AuthState = { kind: 'loading' };
  let token: string | null = null; // F1.2: memory only
  let claims: Claims | null = null;
  let expiresAt = 0;
  let acted = env.now();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const subs = new Set<() => void>();

  function set(next: AuthState) {
    const user = (s: AuthState) => (s.kind === 'in' ? s.session.userId : s.kind === 'change' ? 'change' : null);
    // P8.7: nothing from the books outlives the session
    if (user(next) !== user(state)) invalidate();
    state = next;
    subs.forEach((f) => f());
  }

  function drop(reason: Reason | null) {
    clearTimeout(timer);
    token = null;
    claims = null;
    setToken(null);
    set({ kind: 'out', reason });
  }

  function adopt(t: string, expiresIn: number) {
    token = t;
    claims = claimsOf(t);
    expiresAt = env.now() + expiresIn * 1000;
    setToken(t);
    schedule();
  }

  // F1.4: refresh about a minute before expiry while the user is active; else let it lapse and sign out as idle.
  function schedule() {
    clearTimeout(timer);
    const held = token;
    timer = setTimeout(() => {
      if (env.now() - acted < IDLE_MS) {
        void refresh();
        return;
      }
      timer = setTimeout(() => { if (token === held) drop(REASONS.idle); }, Math.max(0, expiresAt - env.now()));
    }, Math.max(0, expiresAt - EARLY_MS - env.now()));
  }

  /** P8.5, F1.5: a new access token, unless another tab got one while this one waited for the lock. */
  async function refresh(): Promise<boolean> {
    const before = token;
    return env.lock(async () => {
      if (token !== before) return token !== null;
      try {
        const r = await call<Token>('core', 'refresh', {}, true);
        adopt(r.access_token, r.expires_in);
        env.channel?.post({ kind: 'token', token: r.access_token });
        return true;
      } catch (e) {
        if (state.kind !== 'loading') drop(reasonOf(e));
        return false;
      }
    });
  }

  async function enter(): Promise<void> {
    try {
      const w = await rpc<Whoami>('core', 'whoami');
      set({ kind: 'in', session: { userId: w.user.id, fullName: w.user.full_name, role: w.role, today: w.today, demo: w.demo } });
    } catch (e) {
      if (e instanceof ApiError && e.code === 'SYNC-AUTH-05') set({ kind: 'change', reason: null });
      else drop(reasonOf(e));
    }
  }

  function heard(m: Message) {
    if (m.kind === 'signout') {
      if (state.kind !== 'out') drop(null);
      return;
    }
    // a tab that is signed out stays so until its user signs in
    if (state.kind === 'out' || state.kind === 'loading' || m.token === token) return;
    const c = claimsOf(m.token);
    if (!c || !claims || c.sub !== claims.sub) drop(REASONS.other);
    else if (c.role !== claims.role) drop(REASONS.role);
    else adopt(m.token, Math.max(0, c.exp - env.now() / 1000));
  }

  return {
    get: () => state,
    subscribe(f: () => void) {
      subs.add(f);
      return () => { subs.delete(f); };
    },

    /** F1.3: on page load, a token from the refresh cookie. */
    async start(): Promise<void> {
      env.channel?.listen(heard);
      env.onActivity(() => { acted = env.now(); });
      onAuth({
        refresh,
        signedOut: (e) => { if (state.kind !== 'out') drop(reasonOf(e)); },
      });
      if (!(await refresh())) {
        drop(env.cookies() ? null : REASONS.cookies);
        return;
      }
      await enter();
    },

    /** F1.1: throws the refusal (sentence and code) for the form to show. */
    async signIn(email: string, password: string): Promise<void> {
      const r = await call<Login>('core', 'login', { email, password }, true);
      acted = env.now();
      adopt(r.access_token, r.expires_in);
      env.channel?.post({ kind: 'token', token: r.access_token });
      if (r.user.must_change_password) set({ kind: 'change', reason: null });
      else await enter();
    },

    /** C1.42: then the session goes on (C1.32 no longer holds it). */
    async changePassword(old: string, next: string): Promise<void> {
      await call('core', 'change_password', { old, new: next });
      await enter();
    },

    async signOut(): Promise<void> {
      try {
        await call('core', 'logout');
      } finally {
        drop(null);
        env.channel?.post({ kind: 'signout' });
      }
    },
  };
}

export type Auth = ReturnType<typeof createAuth>;

export const auth: Auth = createAuth(browserEnv());

export function useAuth(): AuthState {
  return useSyncExternalStore(auth.subscribe, auth.get);
}
