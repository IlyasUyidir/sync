// P8.5, P2.8: every call is POST /api/rpc/<name>, in the function's schema; the access token lives in memory (F1.2).
import { tr } from '../lang';
export type Schema = 'core' | 'inbox' | 'inv' | 'bank' | 'tva' | 'rep' | 'close' | 'home' | 'cmd';

/** G6.2: a refusal keeps the database's sentence and its code (`SYNC-AUTH-01`, the HINT of G6.3); `state` is PostgREST's
 * own code (`PT401`, `PGRST303`). */
export class ApiError extends Error {
  readonly code: string;
  constructor(readonly status: number, readonly state: string, message: string, hint: string | null) {
    super(message);
    this.code = hint && /^SYNC-[A-Z]+-\d+$/.test(hint) ? hint : '';
  }
}

let token: string | null = null;
// F1.5: a new session (from no token) or a dropped one starts a new epoch; an answer to a call of an earlier epoch never
// signs out, refreshes or repeats in the session of today.
let epoch = 0;

export function setToken(t: string | null): void {
  if (t === null || token === null) epoch++;
  token = t;
}

export function currentEpoch(): number {
  return epoch;
}

export function hasToken(): boolean {
  return token !== null;
}

/** The session's side of P8.5: `refresh` gets a new access token (true) or cannot (false); `signedOut` takes any other
 * 401. Set once by the session. */
type Hooks = { refresh: () => Promise<boolean>; signedOut: (e: ApiError) => void };
let hooks: Hooks = { refresh: () => Promise.resolve(false), signedOut: () => undefined };

export function onAuth(h: Hooks): void {
  hooks = h;
}

// PostgREST refuses a token it cannot accept (PGRST301: a bad signature, e.g. after `make rotate-jwt`, C1.52; PGRST303:
// expired) before the database sees it: those are refreshed. Any other 401 comes from the database (SYNC-AUTH-03), but for
// a wrong current password, which is the form's refusal and leaves the session as it is (C1.42).
const TOKEN_REFUSED = new Set(['PGRST301', 'PGRST303']);
const FORM_REFUSED = 'SYNC-AUTH-01';

async function send(schema: Schema, name: string, args: Record<string, unknown> | File, anon = false): Promise<Response> {
  const file = args instanceof File;
  const headers: Record<string, string> = {
    'Content-Type': file ? 'application/octet-stream' : 'application/json',
    'Accept-Profile': schema,
    'Content-Profile': schema,
    'Sync-Client': 'web', // C1.22
  };
  // C17.4
  if (file) headers['Sync-Filename'] = encodeURIComponent(args.name);
  if (token && !anon) headers.Authorization = `Bearer ${token}`;
  return fetch(`/api/rpc/${name}`, { method: 'POST', headers, body: file ? args : JSON.stringify(args), credentials: 'same-origin' });
}

async function read<T>(res: Response): Promise<T> {
  const text = await res.text();
  const body: unknown = text ? parseJson(text) : null;
  if (!res.ok) {
    const e = (body ?? {}) as { code?: string; message?: string; hint?: string | null };
    throw new ApiError(res.status, e.code ?? '', e.message ?? res.statusText, e.hint ?? null);
  }
  // P2.7: what may be longer comes as one value, or page by page; a list that reached the limit is not shown as whole
  if (Array.isArray(body) && body.length >= MOST_ROWS) throw new ApiError(res.status, '', tr('Too many lines to read at once: choose a shorter period'), null);
  return body as T;
}

/** C17.5: the bytes of a file; a refusal comes as JSON, as any other. */
async function bytes(res: Response): Promise<Blob> {
  return res.ok ? res.blob() : read<never>(res);
}

/** One call, as it is: no refresh, no sign-out. For login, refresh and logout. `anon` sends no token: `core.login` and
 * `core.refresh` are called as `anon` (C1.45, C1.46), and PostgREST would run them as the token's role. The request, with
 * the token it carries, is sent before this returns its promise. */
export async function call<T>(schema: Schema, name: string, args: Record<string, unknown> = {}, anon = false): Promise<T> {
  return read<T>(await send(schema, name, args, anon));
}

/** P8.5: on a refused token, one refresh and the call repeated once; any other 401 signs out with its reason. An answer
 * that comes after the session it was sent in ended (F1.5) is only returned. */
async function answer<T>(schema: Schema, name: string, args: Record<string, unknown> | File, take: (res: Response) => Promise<T>): Promise<T> {
  const sent = epoch;
  let res = await send(schema, name, args);
  if (res.status === 401 && token !== null && sent === epoch) {
    const state = await res.clone().json().then((b: { code?: string }) => b.code ?? '', () => '');
    if (TOKEN_REFUSED.has(state) && await hooks.refresh() && sent === epoch) res = await send(schema, name, args);
  }
  try {
    return await take(res);
  } catch (e) {
    if (e instanceof ApiError && e.status === 401 && e.code !== FORM_REFUSED && sent === epoch) hooks.signedOut(e);
    throw e;
  }
}

export async function rpc<T>(schema: Schema, name: string, args: Record<string, unknown> | File = {}): Promise<T> {
  return answer(schema, name, args, read<T>);
}

/** A function that answers with a file (C17.5). */
export async function rpcFile(schema: Schema, name: string, args: Record<string, unknown>): Promise<Blob> {
  return answer(schema, name, args, bytes);
}

/** P8.7: a write that answers with the id it made (an entry, a reminder). An answer without one (empty, null, another
 * shape) is not an acceptance: the call may or may not have been done, so it takes the path of a lost answer. A large id
 * comes as the text the database wrote (P8.3). */
export async function rpcId(schema: Schema, name: string, args: Record<string, unknown> = {}): Promise<number | string> {
  const id = await rpc<unknown>(schema, name, args);
  if ((typeof id === 'number' && Number.isSafeInteger(id) && id > 0) || (typeof id === 'string' && /^[1-9]\d*$/.test(id))) return id;
  throw new Error(`No id in the answer of ${name}`);
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** P8.7: the uuid of a draft or a document a write made; an answer that is not one takes the path of a lost answer. */
export function uuidOf(id: unknown, name: string): string {
  if (typeof id === 'string' && UUID.test(id)) return id;
  throw new Error(`No id in the answer of ${name}`);
}

/** P2.6: PostgREST stops an answer in rows at this many, without a word. */
export const MOST_ROWS = 5000;

type Reviver = (key: string, value: unknown, context?: { source?: string }) => unknown;

/** P8.3: a JSON number with decimals (an amount, 6790.20), or too large to be exact, stays the text the database wrote;
 * counts stay numbers. A whole amount (0) reads as a number until P8.9's types bind amounts by field: test for null,
 * never for a falsy value. */
export function parseJson(text: string): unknown {
  const reviver: Reviver = (_key, value, context) =>
    typeof value === 'number' && context?.source !== undefined && (/[.eE]/.test(context.source) || !Number.isSafeInteger(value))
      ? context.source : value;
  return JSON.parse(text, reviver as (this: unknown, key: string, value: unknown) => unknown);
}
