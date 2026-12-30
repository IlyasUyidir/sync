import { useSyncExternalStore } from 'react';
import { ApiError, call, currentEpoch, onAuth, rpc, setToken } from '../api/client';
import { invalidate, onBooksChanged, reread } from '../api/useRpc';
import type { IsoDate } from '../format';
import { msg, tr } from '../lang';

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
type Claims = { sub: string; role: Role; sid: string; exp: number };
/** F1.5: a new token; a session ended (`sid` null: the user signed out, every tab; else that session's tabs only); an action
 * in another tab of the session (F1.4); the books changed in another tab of that session (P8.7). */
type Message =
  | { kind: 'token'; token: string }
  | { kind: 'signout'; sid: string | null; reason: Reason | null }
  | { kind: 'acted'; sid: string; at: number }
  | { kind: 'books'; sid: string };

// F1.1: the reasons the UI knows itself; a refusal of the database comes with its own sentence and code.
export const REASONS = {
  idle: { sentence: msg('Signed out after 30 minutes without activity'), code: '' },
  other: { sentence: msg('Signed in as someone else in this browser'), code: '' },
  role: { sentence: msg('Your role changed: sign in again'), code: '' },
  cookies: { sentence: msg('Cookies are blocked in this browser: a reload signs you out'), code: '' },
  unreachable: { sentence: msg('The server cannot be reached, try again'), code: '' },
} satisfies Record<string, Reason>;

const IDLE_MS = 30 * 60_000; // F1.4
const EARLY_MS = 60_000; // F1.4: about 1 minute before expiry
const TOLD_MS = 10_000; // F1.4: the other tabs hear of this tab's actions at most this often

const ROLE_NAMES: Record<Role, string> = {
  accountant: msg('Accountant'), finance_manager: msg('Finance manager'), auditor: msg('Auditor'), sysadmin: msg('System admin'),
};

export function roleName(r: Role): string {
  return tr(ROLE_NAMES[r]);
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
  return e instanceof ApiError ? { sentence: e.message, code: e.code } : { sentence: tr('Sign-in failed, try again'), code: '' };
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
  /** F1.4: the page is being hidden or closed: what this tab has not told yet goes now. */
  onHide?: (f: () => void) => void;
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
    onHide: (f) => { addEventListener('pagehide', f); },
    cookies: () => navigator.cookieEnabled,
  };
}

export function createAuth(env: Env) {
  let state: AuthState = { kind: 'loading' };
  let token: string | null = null; // F1.2: memory only
  let claims: Claims | null = null;
  let expiresAt = 0;
  let acted = env.now();
  let told = -Infinity;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let idleTimer: ReturnType<typeof setTimeout> | undefined;
  let tellTimer: ReturnType<typeof setTimeout> | undefined;
  // F9.1: the latest read of the books' day; an older answer that comes after it changes nothing
  let daySeq = 0;
  // F1.13: why the page load found no session, when the server failed rather than had none
  let loadFailed: Reason | null = null;
  const subs = new Set<() => void>();

  function set(next: AuthState) {
    const user = (s: AuthState) => (s.kind === 'in' ? s.session.userId : s.kind === 'change' ? 'change' : null);
    // P8.7: nothing from the books outlives the session
    if (user(next) !== user(state)) invalidate();
    state = next;
    subs.forEach((f) => f());
  }

  /** This tab only; also starts a new epoch, so the answers still on their way change nothing (F1.5). */
  function drop(reason: Reason | null) {
    clearTimeout(timer);
    clearTimeout(idleTimer);
    clearTimeout(tellTimer);
    tellTimer = undefined;
    token = null;
    claims = null;
    setToken(null);
    set({ kind: 'out', reason });
  }

  /** F1.5: the database ended this session: its other tabs drop too, with the same reason, and tell no one. */
  function ended(reason: Reason) {
    const sid = claims?.sid ?? null;
    drop(reason);
    if (sid) env.channel?.post({ kind: 'signout', sid, reason });
  }

  /** C1.34, C1.47: the session ends on the server. A token PostgREST refuses, or a session already ended, leaves the
   * cookie: the call is made again without the token. Never rejects; the tab is signed out either way. */
  async function logout(): Promise<void> {
    try {
      await call('core', 'logout');
    } catch (e) {
      if (e instanceof ApiError && e.status === 401) await call('core', 'logout', {}, true).catch(() => undefined);
    }
  }

  const idle = () => env.now() - acted >= IDLE_MS;

  // F1.4: 30 minutes after the last action in any tab of the session, it ends here and on the server.
  function signOutIdle() {
    const done = logout(); // sent with the token before the token is dropped
    const sid = claims?.sid ?? null;
    drop(REASONS.idle);
    env.channel?.post({ kind: 'signout', sid, reason: REASONS.idle });
    void done;
  }

  function watchIdle() {
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => { if (idle()) signOutIdle(); else watchIdle(); }, Math.max(0, acted + IDLE_MS - env.now()));
  }

  /** An action here (`mine`) or in another tab, at the time it was made; one made 30 minutes or more after the last (a
   * computer that slept) comes too late. An older action than the last one known changes nothing. */
  function act(mine: boolean, at = env.now()) {
    const signedIn = state.kind === 'in' || state.kind === 'change';
    if (signedIn && at - acted >= IDLE_MS) {
      signOutIdle();
      return;
    }
    if (at > acted) acted = at;
    else if (!mine) return;
    if (mine && signedIn) tell();
  }

  function told_(at: number) {
    told = at;
    if (claims?.sid) env.channel?.post({ kind: 'acted', sid: claims.sid, at });
  }

  /** F1.4: the other tabs hear of this tab's actions at most every TOLD_MS, and of the last one of a burst too, at the end
   * of its window: so they never count this tab idle before it is. */
  function tell() {
    const wait = told + TOLD_MS - acted;
    if (wait <= 0) {
      clearTimeout(tellTimer);
      tellTimer = undefined;
      told_(acted);
    } else {
      tellTimer ??= setTimeout(flush, wait);
    }
  }

  /** The last action not told yet, with its own time: at the end of its window, or when the page hides. */
  function flush() {
    if (tellTimer === undefined) return;
    clearTimeout(tellTimer);
    tellTimer = undefined;
    if (state.kind !== 'in' && state.kind !== 'change') return;
    told_(acted);
  }

  function adopt(t: string, expiresIn: number) {
    token = t;
    claims = claimsOf(t);
    expiresAt = env.now() + expiresIn * 1000;
    setToken(t);
    schedule();
    watchIdle();
  }

  // F1.4: refresh about a minute before expiry while the user is active; else the idle deadline ends the session.
  function schedule() {
    clearTimeout(timer);
    timer = setTimeout(() => { if (!idle()) void refresh(); }, Math.max(0, expiresAt - EARLY_MS - env.now()));
  }

  /** P8.5, F1.5: a new access token, unless another tab got one while this one waited for the lock. */
  async function refresh(): Promise<boolean> {
    if (state.kind !== 'loading' && idle()) {
      signOutIdle();
      return false;
    }
    const before = token;
    const epoch = currentEpoch();
    return env.lock(async () => {
      if (epoch !== currentEpoch()) return false;
      if (token !== before) return token !== null;
      try {
        const r = await call<Token>('core', 'refresh', {}, true);
        if (epoch !== currentEpoch()) return false;
        // on page load the tab has no session yet: the refresh gives it one
        if (state.kind === 'loading' || !claims) adopt(r.access_token, r.expires_in);
        else if (!take(r.access_token, r.expires_in)) return false;
        env.channel?.post({ kind: 'token', token: r.access_token });
        return true;
      } catch (e) {
        if (epoch !== currentEpoch()) return false;
        if (state.kind === 'loading') {
          // F1.13: no session (a refused cookie) is the plain sign-in page; a server that failed says so
          if (!(e instanceof ApiError)) loadFailed = REASONS.unreachable;
          // a failure with no sentence (an empty 503) says the server cannot be reached
          else if (e.status !== 401) loadFailed = e.message ? reasonOf(e) : { ...REASONS.unreachable, code: e.code };
          return false;
        }
        if (e instanceof ApiError && e.status === 401) ended(reasonOf(e));
        else drop(reasonOf(e));
        return false;
      }
    });
  }

  async function enter(): Promise<void> {
    const epoch = currentEpoch();
    daySeq += 1;
    try {
      const w = await rpc<Whoami>('core', 'whoami');
      if (epoch !== currentEpoch()) return;
      set({ kind: 'in', session: { userId: w.user.id, fullName: w.user.full_name, role: w.role, today: w.today, demo: w.demo } });
    } catch (e) {
      if (epoch !== currentEpoch()) return;
      if (e instanceof ApiError && e.code === 'SYNC-AUTH-05') set({ kind: 'change', reason: null });
      else drop(reasonOf(e));
    }
  }

  /** F1.5: a token for a tab that has a session, from its own refresh or from another tab: another user or role signs out;
   * another session of the same user replaces this one; the same session is renewed. False when the tab signed out. */
  function take(t: string, expiresIn: number): boolean {
    const c = claimsOf(t);
    if (!c || !claims || c.sub !== claims.sub) drop(REASONS.other);
    else if (c.role !== claims.role) drop(REASONS.role);
    else if (c.sid !== claims.sid) replace(t, expiresIn);
    else adopt(t, expiresIn);
    return token === t;
  }

  /** F1.5, P8.7: a new session of the same user (from another tab, or the tab's own refresh): not a renewal. Nothing of the old session outlives it:
   * a new epoch (its answers on their way change nothing), no books or outcome read before, and the session read again. */
  function replace(t: string, expiresIn: number) {
    setToken(null);
    invalidate();
    // F1.4: a new session starts its own idle time; nothing of the old one's activity is told
    acted = env.now();
    told = -Infinity;
    clearTimeout(tellTimer);
    tellTimer = undefined;
    adopt(t, expiresIn);
    void enter();
  }

  /** F9.1: the books' day can move (midnight, the demo's date); it is read again with the books. A failure here changes
   * nothing: the books' own read shows it. */
  async function reday(): Promise<void> {
    const epoch = currentEpoch();
    const seq = ++daySeq;
    try {
      const w = await rpc<Whoami>('core', 'whoami');
      if (epoch !== currentEpoch() || seq !== daySeq || state.kind !== 'in') return;
      const s = state.session;
      if (w.today !== s.today || w.demo !== s.demo) set({ kind: 'in', session: { ...s, today: w.today, demo: w.demo } });
    } catch {
      // nothing to do
    }
  }

  function heard(m: Message) {
    if (m.kind === 'signout') {
      if (state.kind !== 'out' && (m.sid === null || m.sid === claims?.sid)) drop(m.reason);
      return;
    }
    if (m.kind === 'acted') {
      if ((state.kind === 'in' || state.kind === 'change') && m.sid === claims?.sid) act(false, m.at);
      return;
    }
    // P8.7: what this tab shows was read before that change; read again, and tell no one
    if (m.kind === 'books') {
      if (state.kind === 'in' && m.sid === claims?.sid) {
        void reread();
        void reday();
      }
      return;
    }
    // a tab that is signed out stays so until its user signs in
    if (state.kind === 'out' || state.kind === 'loading' || m.token === token) return;
    take(m.token, Math.max(0, (claimsOf(m.token)?.exp ?? 0) - env.now() / 1000));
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
      env.onActivity(() => act(true));
      env.onHide?.(flush);
      onBooksChanged(() => {
        if (state.kind !== 'in' || !claims?.sid) return;
        env.channel?.post({ kind: 'books', sid: claims.sid });
        void reday();
      });
      onAuth({
        refresh,
        signedOut: (e) => { if (state.kind !== 'out') ended(reasonOf(e)); },
      });
      const resumed = await refresh();
      if (state.kind !== 'loading') return; // a sign-out heard meanwhile (F1.5)
      if (!resumed) drop(loadFailed ?? (env.cookies() ? null : REASONS.cookies));
      else await enter();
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

    /** C1.42: then the session goes on (C1.32 no longer holds it). A wrong current password stays on the form (P8.5). */
    async changePassword(old: string, next: string): Promise<void> {
      await rpc('core', 'change_password', { old, new: next });
      await enter();
    },

    /** F1.5: every tab signs out; never rejects. */
    async signOut(): Promise<void> {
      const done = logout(); // sent with the token before the token is dropped
      drop(null);
      env.channel?.post({ kind: 'signout', sid: null, reason: null });
      await done;
    },
  };
}

export type Auth = ReturnType<typeof createAuth>;

export const auth: Auth = createAuth(browserEnv());

export function useAuth(): AuthState {
  return useSyncExternalStore(auth.subscribe, auth.get);
}
