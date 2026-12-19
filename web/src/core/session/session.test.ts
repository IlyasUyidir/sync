// F1.2 to F1.5, P8.5, G6.2: the session against a fake server, one tab or two.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ApiError, rpc } from '../api/client';
import { createAuth, REASONS, type Env } from './session';

const b64 = (o: object) => btoa(JSON.stringify(o)).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');
const jwt = (sub: string, role: string, n: number) =>
  `${b64({ alg: 'HS256' })}.${b64({ sub, role, sid: 's', exp: Math.floor(Date.now() / 1000) + 600 })}.sig${n}`;

type Answer = { status: number; body: unknown };
const ok = (body: unknown): Answer => ({ status: 200, body });
const refused = (status: number, code: string, message: string, hint: string | null = null): Answer =>
  ({ status, body: { code, message, details: null, hint } });

/** A server whose answers are queued per function; every call is recorded with its token. */
function server(answers: Record<string, Answer[]>) {
  const calls: { fn: string; token: string | null }[] = [];
  vi.stubGlobal('fetch', async (url: string, init: RequestInit) => {
    const fn = url.split('/').at(-1) ?? '';
    const auth = (init.headers as Record<string, string>).Authorization ?? null;
    calls.push({ fn, token: auth?.replace('Bearer ', '') ?? null });
    const a = answers[fn]?.shift() ?? refused(404, 'PGRST202', `no answer for ${fn}`);
    return new Response(JSON.stringify(a.body), { status: a.status });
  });
  return calls;
}

const WHO = { user: { id: 'u-ilyas', full_name: 'Ilyas Bouazza' }, role: 'finance_manager', today: '2025-06-29', demo: true };
const token = (n: number, sub = 'u-ilyas', role = 'finance_manager') => ({ access_token: jwt(sub, role, n), expires_in: 600 });

type Heard = (m: { kind: 'token'; token: string } | { kind: 'signout' }) => void;

function env(over: Partial<Env> = {}) {
  let listener: Heard = () => undefined;
  const posted: unknown[] = [];
  const e: Env = {
    now: () => Date.now(),
    lock: (run) => run(),
    channel: { post: (m) => posted.push(m), listen: (f) => { listener = f; } },
    onActivity: () => undefined,
    cookies: () => true,
    ...over,
  };
  return { env: e, posted, tell: (m: Parameters<Heard>[0]) => listener(m) };
}

beforeEach(() => { vi.useFakeTimers(); });
afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals(); localStorage.clear(); sessionStorage.clear(); });

describe('F1.3, F1-2', () => {
  it('on page load the token comes from core.refresh, called as anon, and no storage holds it', async () => {
    const calls = server({ refresh: [ok(token(1))], whoami: [ok(WHO)] });
    const a = createAuth(env().env);
    await a.start();
    expect(a.get()).toMatchObject({ kind: 'in', session: { userId: 'u-ilyas', role: 'finance_manager' } });
    expect(calls).toEqual([{ fn: 'refresh', token: null }, { fn: 'whoami', token: jwt('u-ilyas', 'finance_manager', 1) }]);
    expect(localStorage.length + sessionStorage.length).toBe(0);
  });

  it('F1-7 with cookies blocked, the sign-in page says why after a reload', async () => {
    server({ refresh: [refused(401, 'PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04')] });
    const a = createAuth(env({ cookies: () => false }).env);
    await a.start();
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.cookies });
  });
});

describe('P8-3', () => {
  it('an expired access token → one refresh and the call repeated once', async () => {
    const calls = server({
      refresh: [ok(token(1)), ok(token(2))], whoami: [ok(WHO)],
      board: [refused(401, 'PGRST303', 'JWT expired'), ok({ n: 1 })],
    });
    const a = createAuth(env().env);
    await a.start();
    await expect(rpc('home', 'board')).resolves.toEqual({ n: 1 });
    expect(calls.map((c) => c.fn)).toEqual(['refresh', 'whoami', 'board', 'refresh', 'board']);
    expect(calls.at(-1)?.token).toBe(jwt('u-ilyas', 'finance_manager', 2));
  });

  it('refused again after the refresh → no second refresh, signed out', async () => {
    const calls = server({
      refresh: [ok(token(1)), ok(token(2))], whoami: [ok(WHO)],
      board: [refused(401, 'PGRST303', 'JWT expired'), refused(401, 'PGRST303', 'JWT expired')],
    });
    const a = createAuth(env().env);
    await a.start();
    await expect(rpc('home', 'board')).rejects.toBeInstanceOf(ApiError);
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(2);
    expect(a.get().kind).toBe('out');
  });

  it('a revoked session → the sign-in page with its reason, no refresh (G6.2: the sentence and the code)', async () => {
    const calls = server({
      refresh: [ok(token(1))], whoami: [ok(WHO)],
      board: [refused(401, 'PT401', 'Session ended, sign in again', 'SYNC-AUTH-03')],
    });
    const a = createAuth(env().env);
    await a.start();
    await expect(rpc('home', 'board')).rejects.toMatchObject({ code: 'SYNC-AUTH-03', state: 'PT401' });
    expect(a.get()).toEqual({ kind: 'out', reason: { sentence: 'Session ended, sign in again', code: 'SYNC-AUTH-03' } });
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(1);
  });

  it('a 403 is shown, never retried and never signs out', async () => {
    const calls = server({ refresh: [ok(token(1))], whoami: [ok(WHO)], board: [refused(403, 'PT403', 'Not allowed for your role', 'SYNC-PERM-01')] });
    const a = createAuth(env().env);
    await a.start();
    await expect(rpc('home', 'board')).rejects.toMatchObject({ code: 'SYNC-PERM-01', message: 'Not allowed for your role' });
    expect(calls.map((c) => c.fn)).toEqual(['refresh', 'whoami', 'board']);
    expect(a.get().kind).toBe('in');
  });
});

describe('F1.4, F1-3', () => {
  it('refreshes about a minute before expiry while the user acts; 30 minutes without action → signed out as idle', async () => {
    const calls = server({ refresh: [ok(token(1)), ok(token(2)), ok(token(3)), ok(token(4))], whoami: [ok(WHO)] });
    const a = createAuth(env().env);
    await a.start();
    await vi.advanceTimersByTimeAsync(8 * 60_000);
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(1);
    await vi.advanceTimersByTimeAsync(60_000); // 9 minutes: 1 before expiry
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(2);
    await vi.advanceTimersByTimeAsync(18 * 60_000); // 27 minutes, the action at 0 still counts
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(4);
    await vi.advanceTimersByTimeAsync(9 * 60_000); // 36: no action for 36 minutes → no refresh
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(4);
    expect(a.get().kind).toBe('in');
    await vi.advanceTimersByTimeAsync(60_000); // the token runs out
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.idle });
  });

  it('an action keeps the session going', async () => {
    let act: () => void = () => undefined;
    const calls = server({ refresh: [ok(token(1)), ok(token(2)), ok(token(3)), ok(token(4)), ok(token(5))], whoami: [ok(WHO)] });
    const a = createAuth(env({ onActivity: (f) => { act = f; } }).env);
    await a.start();
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    act();
    await vi.advanceTimersByTimeAsync(24 * 60_000); // 44: the action at 20 still counts at 36
    expect(a.get().kind).toBe('in');
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(5);
  });
});

describe('F1.5, F1-8', () => {
  async function signedIn(e: ReturnType<typeof env>) {
    server({ refresh: [ok(token(1))], whoami: [ok(WHO)] });
    const a = createAuth(e.env);
    await a.start();
    return a;
  }

  it('the refresh runs inside the lock and its token goes to the other tabs', async () => {
    const e = env();
    const held: string[] = [];
    e.env.lock = async (run) => { held.push('lock'); return run(); };
    await signedIn(e);
    expect(held).toEqual(['lock']);
    expect(e.posted).toEqual([{ kind: 'token', token: jwt('u-ilyas', 'finance_manager', 1) }]);
  });

  it('a token another tab got while this one waited for the lock is used, not refreshed again', async () => {
    const e = env();
    let release: () => void = () => undefined;
    const a = await signedIn(e);
    e.env.lock = (run) => new Promise((resolve) => { release = () => { void run().then(resolve); }; });
    const calls = server({ board: [refused(401, 'PGRST303', 'JWT expired'), ok({ n: 2 })] });
    const pending = rpc('home', 'board');
    await vi.advanceTimersByTimeAsync(0);
    e.tell({ kind: 'token', token: jwt('u-ilyas', 'finance_manager', 7) });
    release();
    await expect(pending).resolves.toEqual({ n: 2 });
    expect(calls.map((c) => c.fn)).toEqual(['board', 'board']);
    expect(calls[1]?.token).toBe(jwt('u-ilyas', 'finance_manager', 7));
    expect(a.get().kind).toBe('in');
  });

  it('a token of another user from another tab → "Signed in as someone else in this browser"', async () => {
    const e = env();
    const a = await signedIn(e);
    e.tell({ kind: 'token', token: jwt('u-aya', 'accountant', 2) });
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.other });
  });

  it('the same user with another role → "role changed"; a sign-out in another tab signs this one out', async () => {
    const e = env();
    const a = await signedIn(e);
    e.tell({ kind: 'token', token: jwt('u-ilyas', 'auditor', 2) });
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.role });
    const f = env();
    const c = await signedIn(f);
    f.tell({ kind: 'signout' });
    expect(c.get()).toEqual({ kind: 'out', reason: null });
  });

  it('a signed-out tab stays signed out when another tab signs in', async () => {
    server({ refresh: [refused(401, 'PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04')] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    e.tell({ kind: 'token', token: jwt('u-aya', 'accountant', 2) });
    expect(a.get()).toEqual({ kind: 'out', reason: null });
  });
});

describe('F1.1', () => {
  it('a refused sign-in throws its sentence and code; a temporary password asks for a new one first', async () => {
    server({
      refresh: [refused(401, 'PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04')],
      login: [refused(401, 'PT401', 'Email or password is wrong', 'SYNC-AUTH-01'),
        ok({ ...token(1), user: { id: 'u-ilyas', role: 'finance_manager', must_change_password: true } })],
      change_password: [ok(null)], whoami: [ok(WHO)],
    });
    const a = createAuth(env().env);
    await a.start();
    await expect(a.signIn('ilyas@sync-demo.ma', 'nope')).rejects.toMatchObject({ code: 'SYNC-AUTH-01', message: 'Email or password is wrong' });
    expect(a.get().kind).toBe('out');
    await a.signIn('ilyas@sync-demo.ma', 'Temporary-pass-1');
    expect(a.get()).toEqual({ kind: 'change', reason: null });
    await a.changePassword('Temporary-pass-1', 'A-new-password-2');
    expect(a.get().kind).toBe('in');
  });

  it('sign-out calls core.logout, drops the token and tells the other tabs', async () => {
    const calls = server({ refresh: [ok(token(1))], whoami: [ok(WHO)], logout: [ok(null)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await a.signOut();
    expect(calls.at(-1)).toEqual({ fn: 'logout', token: jwt('u-ilyas', 'finance_manager', 1) });
    expect(a.get()).toEqual({ kind: 'out', reason: null });
    expect(e.posted.at(-1)).toEqual({ kind: 'signout' });
    server({ board: [refused(401, 'PT401', 'Session ended, sign in again', 'SYNC-AUTH-03')] });
    await expect(rpc('home', 'board')).rejects.toBeInstanceOf(ApiError);
  });
});
