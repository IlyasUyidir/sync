// F1.2 to F1.5, P8.5, G6.2: the session against a fake server, one tab or two.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ApiError, currentEpoch, hasToken, rpc } from '../api/client';
import { refetch, reread } from '../api/useRpc';
import { createAuth, REASONS, type Env } from './session';

// P8.7: whether a tab read its books again, without a screen holding any query
vi.mock('../api/useRpc', async (original) => {
  const m = await original<typeof import('../api/useRpc')>();
  return { ...m, reread: vi.fn(m.reread) };
});

const b64 = (o: object) => btoa(JSON.stringify(o)).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');
const jwt = (sub: string, role: string, n: number, sid = 's') =>
  `${b64({ alg: 'HS256' })}.${b64({ sub, role, sid, exp: Math.floor(Date.now() / 1000) + 600 })}.sig${n}`;

type Answer = { status: number; body: unknown };
const ok = (body: unknown): Answer => ({ status: 200, body });
const refused = (status: number, code: string, message: string, hint: string | null = null): Answer =>
  ({ status, body: { code, message, details: null, hint } });

/** An answer the test gives later: the call waits for it. */
function held() {
  let give: (a: Answer) => void = () => undefined;
  const answer = new Promise<Answer>((resolve) => { give = resolve; });
  return { answer, give };
}

/** A server whose answers are queued per function; every call is recorded with its token. */
function server(answers: Record<string, (Answer | Promise<Answer>)[]>) {
  const calls: { fn: string; token: string | null }[] = [];
  vi.stubGlobal('fetch', async (url: string, init: RequestInit) => {
    const fn = url.split('/').at(-1) ?? '';
    const auth = (init.headers as Record<string, string>).Authorization ?? null;
    calls.push({ fn, token: auth?.replace('Bearer ', '') ?? null });
    const a = await (answers[fn]?.shift() ?? refused(404, 'PGRST202', `no answer for ${fn}`));
    return new Response(JSON.stringify(a.body), { status: a.status });
  });
  return calls;
}

const WHO = { user: { id: 'u-ilyas', full_name: 'Ilyas Bouazza' }, role: 'finance_manager', today: '2025-06-29', demo: true };
const token = (n: number, sub = 'u-ilyas', role = 'finance_manager', sid = 's') =>
  ({ access_token: jwt(sub, role, n, sid), expires_in: 600 });
const AYA = { user: { id: 'u-aya', full_name: 'Aya Alami' }, role: 'accountant', today: '2025-06-29', demo: true };
const SAID_03 = { sentence: 'Session ended, sign in again', code: 'SYNC-AUTH-03' };
const SAID_04 = { sentence: 'Refresh refused (expired, idle, reused)', code: 'SYNC-AUTH-04' };

type Heard = Parameters<NonNullable<Env['channel']>['listen']>[0];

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
    const calls = server({ refresh: [ok(token(1)), ok(token(2)), ok(token(3)), ok(token(4))], whoami: [ok(WHO)], logout: [ok(null)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await vi.advanceTimersByTimeAsync(8 * 60_000);
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(1);
    await vi.advanceTimersByTimeAsync(60_000); // 9 minutes: 1 before expiry
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(2);
    await vi.advanceTimersByTimeAsync(18 * 60_000); // 27 minutes, the action at 0 still counts
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(4);
    await vi.advanceTimersByTimeAsync(3 * 60_000 - 1000); // 29:59
    expect(a.get().kind).toBe('in');
    await vi.advanceTimersByTimeAsync(1000); // 30:00, though the token runs to 37
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.idle });
    // the session ends on the server too, so a reload cannot resume it; the other tabs of the session are told
    expect(calls.at(-1)).toMatchObject({ fn: 'logout', token: expect.stringMatching(/\.sig4$/) as unknown });
    expect(e.posted.at(-1)).toEqual({ kind: 'signout', sid: 's', reason: REASONS.idle });
  });

  it('an action in another tab of the session keeps this one going; its own actions are told to the others', async () => {
    let act: () => void = () => undefined;
    server({ refresh: [1, 2, 3, 4, 5, 6].map((n) => ok(token(n))), whoami: [ok(WHO)] });
    const e = env({ onActivity: (f) => { act = f; } });
    const a = createAuth(e.env);
    await a.start();
    act();
    expect(e.posted.at(-1)).toEqual({ kind: 'acted', sid: 's', at: Date.now() });
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    e.tell({ kind: 'acted', sid: 's', at: Date.now() });
    await vi.advanceTimersByTimeAsync(29 * 60_000); // 49: the other tab's action at 20 still counts
    expect(a.get().kind).toBe('in');
  });

  it('back after a sleep of 31 minutes: the first action, or a refused call, signs out as idle and refreshes nothing', async () => {
    let act: () => void = () => undefined;
    const calls = server({
      refresh: [ok(token(1)), ok(token(2))], whoami: [ok(WHO), ok(WHO)], logout: [ok(null), ok(null)],
      board: [refused(401, 'PGRST303', 'JWT expired')],
    });
    const a = createAuth(env({ onActivity: (f) => { act = f; } }).env);
    await a.start();
    vi.setSystemTime(Date.now() + 31 * 60_000); // timers held while the computer slept
    act();
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.idle });

    const b = createAuth(env().env);
    await b.start();
    vi.setSystemTime(Date.now() + 31 * 60_000);
    await expect(rpc('home', 'board')).rejects.toBeInstanceOf(ApiError);
    expect(b.get()).toEqual({ kind: 'out', reason: REASONS.idle });
    expect(calls.filter((c) => c.fn === 'refresh')).toHaveLength(2);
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
    f.tell({ kind: 'signout', sid: null, reason: null });
    expect(c.get()).toEqual({ kind: 'out', reason: null });
  });

  it('a session the database ended signs out the other tabs of that session, with its reason; another session ignores it', async () => {
    const e = env();
    const a = await signedIn(e);
    server({ board: [refused(401, 'PT401', 'Session ended, sign in again', 'SYNC-AUTH-03')] });
    await expect(rpc('home', 'board')).rejects.toBeInstanceOf(ApiError);
    expect(a.get()).toEqual({ kind: 'out', reason: SAID_03 });
    const said = e.posted.at(-1);
    expect(said).toEqual({ kind: 'signout', sid: 's', reason: SAID_03 });

    const f = env();
    const b = await signedIn(f);
    f.tell(said as Parameters<Heard>[0]);
    expect(b.get()).toEqual({ kind: 'out', reason: SAID_03 });
    expect(f.posted.filter((m) => (m as { kind: string }).kind === 'signout')).toHaveLength(0); // told once, not again

    const g = env();
    const c = await signedIn(g);
    g.tell({ kind: 'signout', sid: 'another', reason: SAID_03 });
    expect(c.get().kind).toBe('in');
  });

  it('a refresh the database refuses signs out the other tabs too', async () => {
    server({ refresh: [ok(token(1)), refused(401, 'PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04')], whoami: [ok(WHO)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await vi.advanceTimersByTimeAsync(9 * 60_000);
    expect(a.get()).toEqual({ kind: 'out', reason: SAID_04 });
    expect(e.posted.at(-1)).toEqual({ kind: 'signout', sid: 's', reason: SAID_04 });
  });

  it('a whoami answered after a sign-out heard meanwhile leaves the tab signed out', async () => {
    const who = held();
    server({ refresh: [ok(token(1))], whoami: [who.answer] });
    const e = env();
    const a = createAuth(e.env);
    const started = a.start();
    await vi.advanceTimersByTimeAsync(0);
    e.tell({ kind: 'signout', sid: null, reason: null });
    who.give(ok(WHO));
    await started;
    expect(a.get()).toEqual({ kind: 'out', reason: null });
    expect(hasToken()).toBe(false);
  });

  it('a refresh answered after a sign-out heard meanwhile keeps no token and tells no tab', async () => {
    const next = held();
    server({ refresh: [ok(token(1)), next.answer], whoami: [ok(WHO)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await vi.advanceTimersByTimeAsync(9 * 60_000); // the refresh is on its way
    e.tell({ kind: 'signout', sid: null, reason: null });
    next.give(ok(token(2)));
    await vi.advanceTimersByTimeAsync(0);
    expect(a.get()).toEqual({ kind: 'out', reason: null });
    expect(hasToken()).toBe(false);
    expect(e.posted).not.toContainEqual({ kind: 'token', token: jwt('u-ilyas', 'finance_manager', 2) });
  });

  it('a 401 answering a call of an earlier sign-in does not sign out the user who signed in since', async () => {
    const board = held();
    server({
      refresh: [ok(token(1))], whoami: [ok(WHO), ok(AYA)], board: [board.answer], logout: [ok(null)],
      login: [ok({ ...token(2, 'u-aya', 'accountant', 't'), user: { id: 'u-aya', role: 'accountant', must_change_password: false } })],
    });
    const a = createAuth(env().env);
    await a.start();
    const pending = rpc('home', 'board');
    await vi.advanceTimersByTimeAsync(0);
    await a.signOut();
    await a.signIn('aya@sync-demo.ma', 'Aya-demo-2025');
    board.give(refused(401, 'PT401', 'Session ended, sign in again', 'SYNC-AUTH-03'));
    await expect(pending).rejects.toBeInstanceOf(ApiError);
    expect(a.get()).toMatchObject({ kind: 'in', session: { userId: 'u-aya' } });
    expect(hasToken()).toBe(true);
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

  it('change_password: a refused token is refreshed and the change sent again; a wrong current password stays on the form', async () => {
    const calls = server({
      refresh: [refused(401, 'PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04'), ok(token(2))],
      login: [ok({ ...token(1), user: { id: 'u-ilyas', role: 'finance_manager', must_change_password: true } })],
      change_password: [refused(401, 'PT401', 'Email or password is wrong', 'SYNC-AUTH-01'), refused(401, 'PGRST303', 'JWT expired'), ok(null)],
      whoami: [ok(WHO)],
    });
    const a = createAuth(env().env);
    await a.start();
    await a.signIn('ilyas@sync-demo.ma', 'Temporary-pass-1');
    await expect(a.changePassword('wrong-current-1', 'A-new-password-2')).rejects.toMatchObject({ code: 'SYNC-AUTH-01' });
    expect(a.get()).toEqual({ kind: 'change', reason: null });
    await a.changePassword('Temporary-pass-1', 'A-new-password-2');
    expect(a.get().kind).toBe('in');
    expect(calls.map((c) => c.fn)).toEqual(['refresh', 'login', 'change_password', 'change_password', 'refresh', 'change_password', 'whoami']);
  });

  it('change_password in an ended session → the sign-in page with its reason', async () => {
    server({
      refresh: [refused(401, 'PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04')],
      login: [ok({ ...token(1), user: { id: 'u-ilyas', role: 'finance_manager', must_change_password: true } })],
      change_password: [refused(401, 'PT401', 'Session ended, sign in again', 'SYNC-AUTH-03')],
    });
    const a = createAuth(env().env);
    await a.start();
    await a.signIn('ilyas@sync-demo.ma', 'Temporary-pass-1');
    await expect(a.changePassword('Temporary-pass-1', 'A-new-password-2')).rejects.toBeInstanceOf(ApiError);
    expect(a.get()).toEqual({ kind: 'out', reason: SAID_03 });
  });

  it('sign-out with a token the API refuses ends the session through the cookie, and never rejects', async () => {
    const calls = server({ refresh: [ok(token(1))], whoami: [ok(WHO)], logout: [refused(401, 'PGRST301', 'JWSInvalidSignature'), ok(null)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await expect(a.signOut()).resolves.toBeUndefined();
    expect(calls.slice(-2)).toEqual([{ fn: 'logout', token: jwt('u-ilyas', 'finance_manager', 1) }, { fn: 'logout', token: null }]);
    expect(a.get()).toEqual({ kind: 'out', reason: null });
    expect(e.posted.at(-1)).toEqual({ kind: 'signout', sid: null, reason: null });
  });

  it('sign-out calls core.logout, drops the token and tells the other tabs', async () => {
    const calls = server({ refresh: [ok(token(1))], whoami: [ok(WHO)], logout: [ok(null)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await a.signOut();
    expect(calls.at(-1)).toEqual({ fn: 'logout', token: jwt('u-ilyas', 'finance_manager', 1) });
    expect(a.get()).toEqual({ kind: 'out', reason: null });
    expect(e.posted.at(-1)).toEqual({ kind: 'signout', sid: null, reason: null });
    server({ board: [refused(401, 'PT401', 'Session ended, sign in again', 'SYNC-AUTH-03')] });
    await expect(rpc('home', 'board')).rejects.toBeInstanceOf(ApiError);
  });
});

describe('P8.7 the other tabs of the session', () => {
  it('a change of the books here is told to the other tabs of this session, once, with its id', async () => {
    server({ refresh: [ok(token(1, 'u-ilyas', 'finance_manager', 's1'))], whoami: [ok(WHO)] });
    const t = env();
    const a = createAuth(t.env);
    await a.start();
    t.posted.length = 0;
    await refetch();
    expect(t.posted).toEqual([{ kind: 'books', sid: 's1' }]);
  });

  it('a tab of the same session reads its books again; another session, a signed-out tab, and a read on hearing tell no one', async () => {
    server({ refresh: [ok(token(1, 'u-ilyas', 'finance_manager', 's1'))], whoami: [ok(WHO)] });
    const t = env();
    const a = createAuth(t.env);
    await a.start();
    vi.mocked(reread).mockClear();
    t.posted.length = 0;
    t.tell({ kind: 'books', sid: 's2' });
    expect(reread).not.toHaveBeenCalled();
    t.tell({ kind: 'books', sid: 's1' });
    expect(reread).toHaveBeenCalledTimes(1);
    await Promise.resolve();
    expect(t.posted).toEqual([]);
    await a.signOut();
    vi.mocked(reread).mockClear();
    t.tell({ kind: 'books', sid: 's1' });
    expect(reread).not.toHaveBeenCalled();
  });
});

describe('session edges', () => {
  it('F1.4 the last action of a short burst is told too: actions at 0 and 9 s are told at 0 and 10 s', async () => {
    let act: () => void = () => undefined;
    server({ refresh: [ok(token(1))], whoami: [ok(WHO)] });
    const e = env({ onActivity: (f) => { act = f; } });
    await createAuth(e.env).start();
    e.posted.length = 0;
    const t0 = Date.now();
    act();
    await vi.advanceTimersByTimeAsync(9_000);
    act();
    expect(e.posted).toEqual([{ kind: 'acted', sid: 's', at: t0 }]);
    await vi.advanceTimersByTimeAsync(1_000);
    // told at 10 s, with the time of the action itself
    expect(e.posted).toEqual([{ kind: 'acted', sid: 's', at: t0 }, { kind: 'acted', sid: 's', at: t0 + 9_000 }]);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(e.posted).toHaveLength(2);
  });

  it('F1.4 the last action is told when the page hides, before its window ends; a tab counts an action from when it was made', async () => {
    let act: () => void = () => undefined;
    let hide: () => void = () => undefined;
    server({ refresh: [ok(token(1))], whoami: [ok(WHO)] });
    const e = env({ onActivity: (f) => { act = f; }, onHide: (f) => { hide = f; } });
    await createAuth(e.env).start();
    e.posted.length = 0;
    const t0 = Date.now();
    act();
    await vi.advanceTimersByTimeAsync(9_000);
    act();
    hide(); // the tab closes at 9 s
    expect(e.posted).toEqual([{ kind: 'acted', sid: 's', at: t0 }, { kind: 'acted', sid: 's', at: t0 + 9_000 }]);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(e.posted).toHaveLength(2);
  });

  it('F1.4 an action heard from another tab counts from its own time; one of another session, or older, changes nothing', async () => {
    const calls = server({ refresh: [1, 2, 3, 4, 5].map((n) => ok(token(n))), whoami: [ok(WHO)], logout: [ok(null)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    const t0 = Date.now();
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    e.tell({ kind: 'acted', sid: 'other', at: Date.now() }); // another session: ignored
    e.tell({ kind: 'acted', sid: 's', at: t0 + 10 * 60_000 }); // made at 10 min, heard at 20
    e.tell({ kind: 'acted', sid: 's', at: t0 + 5 * 60_000 }); // older: changes nothing
    await vi.advanceTimersByTimeAsync(20 * 60_000 - 1000); // 39:59, 29:59 after the action at 10
    expect(a.get().kind).toBe('in');
    await vi.advanceTimersByTimeAsync(1000);
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.idle });
    expect(calls.filter((c) => c.fn === 'logout')).toHaveLength(1);
  });

  it('F1.5 a refresh that returns another session of the same user is not a renewal: new epoch, session read again', async () => {
    const calls = server({
      refresh: [ok(token(1, 'u-ilyas', 'finance_manager', 's1')), ok(token(2, 'u-ilyas', 'finance_manager', 's2'))],
      whoami: [ok(WHO), ok(WHO)],
    });
    let act: () => void = () => undefined;
    const e = env({ onActivity: (f) => { act = f; } });
    const a = createAuth(e.env);
    await a.start();
    const before = currentEpoch();
    act();
    await vi.advanceTimersByTimeAsync(9 * 60_000); // the refresh before expiry gets s2
    expect(currentEpoch()).toBeGreaterThan(before);
    expect(calls.map((c) => c.fn)).toEqual(['refresh', 'whoami', 'refresh', 'whoami']);
    expect(calls.at(-1)?.token).toMatch(/\.sig2$/);
    expect(a.get().kind).toBe('in');
  });

  it('F1.5 a refresh that returns another user\'s token signs this tab out', async () => {
    server({ refresh: [ok(token(1)), ok(token(2, 'u-aya', 'accountant'))], whoami: [ok(WHO)] });
    let act: () => void = () => undefined;
    const e = env({ onActivity: (f) => { act = f; } });
    const a = createAuth(e.env);
    await a.start();
    act();
    await vi.advanceTimersByTimeAsync(9 * 60_000);
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.other });
  });

  it('F9.1 a day read answered late never puts back an older day over a newer one', async () => {
    const late = held();
    server({ refresh: [ok(token(1))], whoami: [ok(WHO), late.answer, ok({ ...WHO, today: '2025-07-01' })] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    void refetch(); // the day read for a write here: held
    await vi.advanceTimersByTimeAsync(0);
    e.tell({ kind: 'books', sid: 's' }); // another tab's change: 01/07
    await vi.advanceTimersByTimeAsync(0);
    expect(a.get()).toMatchObject({ kind: 'in', session: { today: '2025-07-01' } });
    late.give(ok({ ...WHO, today: '2025-06-30' }));
    await vi.advanceTimersByTimeAsync(0);
    expect(a.get()).toMatchObject({ kind: 'in', session: { today: '2025-07-01' } });
  });

  it('F1.5 P8.7 a new session of the same user is not a renewal: new epoch, books read before dropped, session read again', async () => {
    const calls = server({ refresh: [ok(token(1))], whoami: [ok(WHO), ok({ ...WHO, today: '2025-07-01' })] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    const before = currentEpoch();
    e.tell({ kind: 'token', token: jwt('u-ilyas', 'finance_manager', 8) }); // same session: a renewal
    expect(currentEpoch()).toBe(before);
    e.tell({ kind: 'token', token: jwt('u-ilyas', 'finance_manager', 9, 's2') }); // another session
    expect(currentEpoch()).toBeGreaterThan(before);
    await vi.advanceTimersByTimeAsync(0);
    expect(calls.filter((c) => c.fn === 'whoami').at(-1)?.token).toBe(jwt('u-ilyas', 'finance_manager', 9, 's2'));
    expect(a.get()).toMatchObject({ kind: 'in', session: { userId: 'u-ilyas', today: '2025-07-01' } });
  });

  it('F1.4 F1.5 a new session heard at 29:59 without action starts its own 30 minutes', async () => {
    const calls = server({ refresh: [1, 2, 3, 4, 5, 6, 7, 8].map((n) => ok(token(n, 'u-ilyas', 'finance_manager', n < 5 ? 's' : 's2'))), whoami: [ok(WHO), ok(WHO)], logout: [ok(null)] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await vi.advanceTimersByTimeAsync(30 * 60_000 - 1000); // 29:59 without action
    e.tell({ kind: 'token', token: jwt('u-ilyas', 'finance_manager', 9, 's2') });
    await vi.advanceTimersByTimeAsync(1000);
    expect(a.get().kind).toBe('in');
    expect(calls.filter((c) => c.fn === 'logout')).toHaveLength(0);
    await vi.advanceTimersByTimeAsync(30 * 60_000 - 2000); // 29:59 of the new session
    expect(a.get().kind).toBe('in');
    await vi.advanceTimersByTimeAsync(1000);
    expect(a.get()).toEqual({ kind: 'out', reason: REASONS.idle });
  });

  it('F1.13 a server that fails on page load says so; no session at all is the plain sign-in page', async () => {
    server({ refresh: [refused(503, 'PGRST001', 'Temporarily unavailable')] });
    const a = createAuth(env().env);
    await a.start();
    expect(a.get()).toEqual({ kind: 'out', reason: { sentence: 'Temporarily unavailable', code: '' } });

    vi.stubGlobal('fetch', () => Promise.reject(new TypeError('Failed to fetch')));
    const b = createAuth(env().env);
    await b.start();
    expect(b.get()).toEqual({ kind: 'out', reason: { sentence: 'The server cannot be reached, try again', code: '' } });

    server({ refresh: [refused(401, 'PT401', 'Refresh refused (expired, idle, reused)', 'SYNC-AUTH-04')] });
    const c = createAuth(env().env);
    await c.start();
    expect(c.get()).toEqual({ kind: 'out', reason: null });

    // a 503 with no body and no status text: never a blank alert
    server({ refresh: [{ status: 503, body: undefined }] });
    const d = createAuth(env().env);
    await d.start();
    expect(d.get()).toEqual({ kind: 'out', reason: REASONS.unreachable });
  });

  it('F9.1 the session\'s day is read again when the books change, here or in another tab', async () => {
    server({ refresh: [ok(token(1))], whoami: [ok(WHO), ok({ ...WHO, today: '2025-06-30' }), ok({ ...WHO, today: '2025-07-01' })] });
    const e = env();
    const a = createAuth(e.env);
    await a.start();
    await refetch();
    await vi.advanceTimersByTimeAsync(0);
    expect(a.get()).toMatchObject({ kind: 'in', session: { today: '2025-06-30' } });
    e.tell({ kind: 'books', sid: 's' });
    await vi.advanceTimersByTimeAsync(0);
    expect(a.get()).toMatchObject({ kind: 'in', session: { today: '2025-07-01' } });
  });
});
