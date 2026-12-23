// Stand-in for the api service until it exists: each /api/rpc call runs the real database function the way PostgREST
// does it (request settings, the token's claims, SET ROLE, core.check_request, the response status and headers a function
// sets), on this state's own copy of a checkpoint (P7.13). PostgREST's own refusal of an expired token (PGRST303) is
// played here, since the database never sees such a token.
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import type { Page, Request } from '@playwright/test';

function env(): NodeJS.ProcessEnv {
  const e: NodeJS.ProcessEnv = { ...process.env, PGUSER: 'postgres', PGOPTIONS: '-c client_min_messages=warning' };
  e.PGHOST ??= 'localhost';
  if (!e.PGPASSWORD && e.SYNC_SECRETS) e.PGPASSWORD = readFileSync(`${e.SYNC_SECRETS}/postgres_password`, 'utf8');
  return e;
}

// SYNC_PSQL runs psql elsewhere, e.g. in the db container: `docker compose -f ../compose.yaml exec -T db psql -U postgres`.
function psqlRun(db: string, sql: string, stopOnError = true): { out: string; err: string } {
  const [cmd = 'psql', ...pre] = (process.env.SYNC_PSQL ?? 'psql').split(' ').filter(Boolean);
  const r = spawnSync(cmd, [...pre, '-X', '-q', '-At', '-v', `ON_ERROR_STOP=${stopOnError ? 1 : 0}`, '-d', db],
    { input: sql, env: env() });
  if (stopOnError && r.status !== 0) throw new Error(`psql failed: ${r.stderr.toString()}`);
  return { out: r.stdout.toString().trim(), err: r.stderr.toString() };
}

export function psql(db: string, sql: string): string {
  return psqlRun(db, sql).out;
}

const q = (s: string) => `'${s.replaceAll("'", "''")}'`;

/** A fresh copy of a checkpoint, for one state (P7.13). */
export function freshCopy(checkpoint: string, name: string): string {
  const db = `sync_state_${name.replace(/\W/g, '_')}`.slice(0, 60);
  psql('postgres', `DROP DATABASE IF EXISTS ${db} WITH (FORCE); CREATE DATABASE ${db} TEMPLATE ${checkpoint};`);
  return db;
}

type Claims = { role: string; sub: string; sid: string; exp: number };

function claimsOf(token: string): Claims {
  return JSON.parse(Buffer.from(token.split('.')[1] ?? '', 'base64url').toString('utf8')) as Claims;
}

type Reply = { status: number; body: string; cookie: string | null; file?: { type: string; bytes: Buffer } };

type Shape = { set: boolean; raw: boolean; arrays: Set<string> };
const shapes = new Map<string, Shape>();

/** How PostgREST answers a function: a set as a JSON array, a file as its bytes under the headers it sets (C17.5), any other
 * as its value. Asked once for each function: with Docker, every question to the database starts a process. */
function shapeOf(db: string, schema: string, fn: string): Shape {
  const name = `${schema}.${fn}`;
  let shape = shapes.get(name);
  if (!shape) {
    const found = psql(db, `SELECT proretset, format_type(prorettype, NULL) LIKE '%"*/*"',
        (SELECT coalesce(string_agg(a.n, ',' ORDER BY a.o), '') FROM unnest(proargnames, proargtypes::oid[]) WITH ORDINALITY a(n, t, o) JOIN pg_type t ON t.oid = a.t WHERE t.typcategory = 'A')
      FROM pg_proc WHERE oid = ${q(name)}::regproc;`).split('|');
    shape = { set: found[0] === 't', raw: found[1] === 't', arrays: new Set((found[2] ?? '').split(',')) };
    shapes.set(name, shape);
  }
  return shape;
}

/** One request, as PostgREST runs it: a transaction with the request's settings, the pre-request check, the call. */
function run(db: string, schema: string, fn: string, args: Record<string, unknown> | Buffer, claims: Claims | null,
  cookies: Record<string, string>, client: string | undefined, filename?: string): Reply {
  const { set, raw, arrays } = shapeOf(db, schema, fn);
  // C17.4: a file is the function's one unnamed bytea; an object is given to a json argument as its text
  // an array goes to an array argument as one, to a json one as its text
  const text = (k: string, v: unknown) => (Array.isArray(v) && arrays.has(k) ? `{${v.join(',')}}` : typeof v === 'object' ? JSON.stringify(v) : String(v));
  const named = Buffer.isBuffer(args) ? `'\\x${args.toString('hex')}'::bytea`
    : Object.entries(args).map(([k, v]) => `${k} => ${v === null ? 'NULL' : q(text(k, v))}`).join(', ');
  const value = raw ? `encode(${schema}.${fn}(${named})::bytea, 'base64')` : set ? `(SELECT coalesce(json_agg(x), '[]') FROM (SELECT x FROM ${schema}.${fn}(${named}) x LIMIT 5000) y)` : `to_json(${schema}.${fn}(${named}))`;
  // C1.22: the request's own Sync-Client, absent when the app left it out
  const headers = { 'x-forwarded-for': '10.77.0.20', 'user-agent': 'sync-e2e', ...(client === undefined ? {} : { 'sync-client': client }),
    ...(filename === undefined ? {} : { 'sync-filename': filename }) };
  // json_agg breaks lines between rows; a newline is never inside a JSON string (it is escaped there), so join them.
  const { out, err } = psqlRun(db, `\\set VERBOSITY verbose
\\o /dev/null
BEGIN;
SELECT set_config('request.headers', ${q(JSON.stringify(headers))}, true),
       set_config('request.cookies', ${q(JSON.stringify(cookies))}, true),
       set_config('request.path', ${q(`/rpc/${fn}`)}, true),
       set_config('request.jwt.claims', ${q(claims ? JSON.stringify(claims) : '')}, true);
SET LOCAL ROLE ${claims ? claims.role : 'anon'};
SELECT core.check_request();
\\o
SELECT coalesce(replace(${value}::text, E'\\n', ' '), 'null');
SELECT coalesce(current_setting('response.headers', true), '');
SELECT coalesce(current_setting('response.status', true), '');
COMMIT;`, false);
  // the first error is the call's; the statements after it fail because the transaction is aborted
  const at = err.indexOf('ERROR:');
  const first = at < 0 ? '' : err.slice(at, err.indexOf('ERROR:', at + 6) >>> 0);
  const error = /^ERROR:\s+(\w{5}):\s+(.*)/.exec(first);
  if (error) {
    const [, state = '', message = ''] = error;
    const hint = /\nHINT:\s+(.*)/.exec(first)?.[1] ?? null;
    // PostgREST's statuses: PTnnn as written; 42501 is 403 for a signed-in role, 401 for anon (F9.8)
    const status = /^PT\d{3}$/.test(state) ? Number(state.slice(2)) : state === 'P0002' ? 404
      : state === '42501' ? (claims ? 403 : 401) : 400;
    return { status, body: JSON.stringify({ code: state, message, details: null, hint }), cookie: null };
  }
  const [body = 'null', hdrs = '', status = ''] = out.split('\n').slice(-3);
  if (raw) {
    const type = (JSON.parse(hdrs) as Record<string, string>[]).map((h) => h['Content-Type']).find(Boolean) ?? 'application/octet-stream';
    return { status: 200, body: '', cookie: null, file: { type, bytes: Buffer.from(body, 'base64') } };
  }
  const cookie = hdrs ? (JSON.parse(hdrs) as Record<string, string>[]).map((h) => h['Set-Cookie']).find(Boolean) ?? null : null;
  return { status: status ? Number(status) : 200, body, cookie };
}

/** A call by another user, in a session of their own (no cookie: this browser's session is untouched), as PostgREST runs
 * it; its status and body. */
export function callAs(db: string, [email, password]: readonly [string, string], schema: string, fn: string,
  args: Record<string, unknown>): { status: number; body: string } {
  const login = run(db, 'core', 'login', { email, password }, null, {}, 'web');
  const token = (JSON.parse(login.body) as { access_token?: string }).access_token;
  if (!token) throw new Error(`sign-in refused: ${login.body}`);
  const r = run(db, schema, fn, args, claimsOf(token), {}, 'web');
  return { status: r.status, body: r.body };
}

async function cookiesOf(req: Request): Promise<Record<string, string>> {
  const raw = (await req.allHeaders()).cookie ?? '';
  return Object.fromEntries(raw.split(/;\s*/).filter(Boolean).map((c) => {
    const i = c.indexOf('=');
    return [c.slice(0, i), c.slice(i + 1)];
  }));
}

export type Api = {
  /** Every call answered, by function name, in order. */
  calls: string[];
  /** The same calls with their schema, arguments and the body answered. */
  requests: { schema: string; fn: string; args: Record<string, unknown>; body: string }[];
  /** PostgREST refuses the next call that carries a token as expired (PGRST303), once. */
  expireNext: () => void;
};

/** Answers the app's /api calls on database `db`, cookies and all. With `as`, a refresh without a session signs that
 * user in first, so a screen opens signed in. */
export async function serveApi(page: Page, db: string, as?: readonly [string, string]): Promise<Api> {
  const api: Api = { calls: [], requests: [], expireNext: () => { expire = true; } };
  let expire = false;
  await page.route('**/api/rpc/*', async (route) => {
    const req = route.request();
    const fn = new URL(req.url()).pathname.split('/').at(-1) ?? '';
    const schema = req.headers()['content-profile'] ?? 'core';
    const file = req.headers()['content-type'] === 'application/octet-stream' ? req.postDataBuffer() ?? Buffer.alloc(0) : null;
    const args = (file ? {} : req.postDataJSON() ?? {}) as Record<string, unknown>;
    const auth = req.headers().authorization?.replace(/^Bearer /, '');
    const claims = auth ? claimsOf(auth) : null;
    let cookies = await cookiesOf(req);
    api.calls.push(fn);
    if (claims && (expire || claims.exp < Date.now() / 1000)) {
      expire = false;
      await route.fulfill({ status: 401, json: { code: 'PGRST303', message: 'JWT expired', details: null, hint: null } });
      return;
    }
    let first: string | null = null;
    if (as && fn === 'refresh' && !cookies['__Host-sync_rt']) {
      const login = run(db, 'core', 'login', { email: as[0], password: as[1] }, null, {}, 'web');
      first = login.cookie;
      cookies = { '__Host-sync_rt': /__Host-sync_rt=([^;]*)/.exec(first ?? '')?.[1] ?? '' };
    }
    const r = run(db, schema, fn, file ?? args, claims, cookies, req.headers()['sync-client'], req.headers()['sync-filename']);
    api.requests.push({ schema, fn, args, body: r.body });
    const cookie = r.cookie ?? first;
    if (r.file) {
      await route.fulfill({ status: 200, contentType: r.file.type, body: r.file.bytes });
      return;
    }
    await route.fulfill({
      status: r.status, contentType: 'application/json', body: r.body, headers: cookie ? { 'set-cookie': cookie } : {},
    });
  });
  return api;
}

/** A session at this state's copy, signed in as one user: the screen opens without the sign-in page. */
export async function serveBooks(page: Page, db: string, email: string, password: string): Promise<Api> {
  return serveApi(page, db, [email, password]);
}
