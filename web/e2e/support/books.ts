// Stand-in for the api service until it exists: each /api/rpc call runs the real database function, as the signed-in
// user, the way PostgREST does it (claims, SET ROLE, core.check_request), on this state's own copy of a checkpoint (P7.13).
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import type { Page } from '@playwright/test';

function env(): NodeJS.ProcessEnv {
  const e: NodeJS.ProcessEnv = { ...process.env, PGUSER: 'postgres', PGOPTIONS: '-c client_min_messages=warning' };
  e.PGHOST ??= 'localhost';
  if (!e.PGPASSWORD && e.SYNC_SECRETS) e.PGPASSWORD = readFileSync(`${e.SYNC_SECRETS}/postgres_password`, 'utf8');
  return e;
}

// SYNC_PSQL runs psql elsewhere, e.g. in the db container: `docker compose -f ../compose.yaml exec -T db psql -U postgres`.
function psql(db: string, sql: string): string {
  const [cmd = 'psql', ...pre] = (process.env.SYNC_PSQL ?? 'psql').split(' ').filter(Boolean);
  return execFileSync(cmd, [...pre, '-X', '-q', '-At', '-v', 'ON_ERROR_STOP=1', '-d', db], { input: sql, env: env() })
    .toString().trim();
}

/** The last line psql printed: the result of the script's last statement. */
function last(out: string): string {
  return out.split('\n').at(-1) ?? '';
}

const q = (s: string) => `'${s.replaceAll("'", "''")}'`;

/** A fresh copy of a checkpoint, for one state (P7.13). */
export function freshCopy(checkpoint: string, name: string): string {
  const db = `sync_state_${name.replace(/\W/g, '_')}`.slice(0, 60);
  psql('postgres', `DROP DATABASE IF EXISTS ${db} WITH (FORCE); CREATE DATABASE ${db} TEMPLATE ${checkpoint};`);
  return db;
}

const REQUEST = `SELECT set_config('request.headers', '{"x-forwarded-for": "10.77.0.20", "user-agent": "sync-e2e"}', false);
SELECT set_config('request.cookies', '', false);`;

function signIn(db: string, email: string, password: string): string {
  return last(psql(db, `${REQUEST}
SELECT set_config('request.path', '/rpc/login', false);
SET ROLE anon;
SELECT core.login(${q(email)}, ${q(password)}) ->> 'access_token';`));
}

function claimsOf(token: string): { role: string } {
  return JSON.parse(Buffer.from(token.split('.')[1] ?? '', 'base64url').toString('utf8')) as { role: string };
}

function call(db: string, token: string, schema: string, fn: string): string {
  const claims = claimsOf(token);
  // PostgREST answers a set-returning function with a JSON array, any other with its value.
  const set = psql(db, `SELECT proretset FROM pg_proc WHERE oid = ${q(`${schema}.${fn}`)}::regproc;`) === 't';
  // json_agg breaks lines between rows; a newline is never inside a JSON string (it is escaped there), so join them.
  const value = set ? `(SELECT coalesce(json_agg(x), '[]') FROM ${schema}.${fn}() x)` : `to_json(${schema}.${fn}())`;
  const select = `SELECT replace(${value}::text, E'\\n', ' ');`;
  return last(psql(db, `${REQUEST}
SELECT set_config('request.jwt.claims', ${q(JSON.stringify(claims))}, false);
SELECT set_config('request.path', ${q(`/rpc/${fn}`)}, false);
SET ROLE ${claims.role};
SELECT core.check_request();
${select}`));
}

/** Answers the app's /api calls for one signed-in user on database `db`. */
export async function serveBooks(page: Page, db: string, email: string, password: string): Promise<void> {
  let token: string | null = null;
  await page.route('**/api/rpc/*', async (route) => {
    const req = route.request();
    const fn = new URL(req.url()).pathname.split('/').at(-1) ?? '';
    const schema = req.headers()['content-profile'] ?? 'core';
    if (fn === 'refresh') {
      token ??= signIn(db, email, password);
      await route.fulfill({ json: { access_token: token, expires_in: 900 } });
      return;
    }
    const auth = req.headers().authorization?.replace(/^Bearer /, '');
    if (!auth) { await route.fulfill({ status: 401, json: { code: 'PGRST301', message: 'no token' } }); return; }
    await route.fulfill({ contentType: 'application/json', body: call(db, auth, schema, fn) });
  });
}
