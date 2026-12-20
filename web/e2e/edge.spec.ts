// P1: the edge of the running stack (make e2e): its headers, body limits, rate limits and the client's address. Each
// rate limit is counted from a probe at an address of its own on the edge network, so every count starts from zero.
import { spawnSync } from 'node:child_process';
import { resolve } from 'node:path';
import { expect, request, test, type APIRequestContext } from '@playwright/test';
import { psql } from './support/books';

const BASE = process.env.SYNC_URL ?? '';
// STACK.md I.6: the image the app is built with runs the probe
const NODE = 'node:26.12.1-alpine@sha256:40cd011b55415bc894e45b02fdd5a5dfde056921b7d23a64c74f80497af48797';
// {url} {count} {family} {ip}: a probe from the edge network (P1.2: its subnets are fixed in compose.yaml); SYNC_PROBE
// runs it another way, e.g. `node e2e/support/probe.mts {url} {count} {family} {ip}` on a host that holds those addresses.
const PROBE = process.env.SYNC_PROBE
  ?? `docker run --rm --network sync_edge --ip {ip4} --ip6 {ip6} -e SYNC_HOST -e SYNC_PROBE_EMAIL -e SYNC_PROBE_XFF -v ${resolve(import.meta.dirname, 'support')}:/probe:ro ${NODE} node /probe/probe.mts https://web{path} {count} {family}`;
// the services of the running stack (P1-3)
const COMPOSE = process.env.SYNC_COMPOSE ?? 'docker compose -f ../compose.yaml';

test.skip(!BASE, 'runs against the stack: make e2e');

const CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; img-src 'self' blob: data:; media-src 'self'; "
  + "font-src 'self'; connect-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'";
const HEADERS = {
  'content-security-policy': CSP,
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
  'permissions-policy': 'camera=(), microphone=(), geolocation=()',
  'cross-origin-opener-policy': 'same-origin',
  'cross-origin-resource-policy': 'same-origin',
  'strict-transport-security': 'max-age=31536000',
};
const RPC = { 'Content-Type': 'application/json', 'Accept-Profile': 'core', 'Content-Profile': 'core', 'Sync-Client': 'web' };

function expectHeaders(what: string, headers: Record<string, string> | null | undefined) {
  expect(headers, what).toBeTruthy();
  for (const [name, value] of Object.entries(HEADERS)) expect(headers?.[name], `${what}: ${name}`).toBe(value);
}

// The rate limits count a sliding minute (P1.11), so each probe takes addresses no run of the last minutes used: slot n of
// this run's start second. compose.yaml keeps 172.31.65.0 to 172.31.79.254 and every /64 of fd00:5c:77::/48 but the first
// out of Docker's own ranges; the IPv4 slots come back after 479 s, the /64s after 8 191 s.
const RUN = Math.floor(Date.now() / 1000);
function client(n: number): { ip4: string; ip6: (host: string) => string } {
  const slot = RUN * 8 + n;
  const a = 65 * 256 + (slot % 3832);
  const net = ((slot % 65535) + 1).toString(16);
  return { ip4: `172.31.${a >> 8}.${a & 255}`, ip6: (host) => `fd00:5c:77:${net}::${host}` };
}

type Probed = { statuses: number[]; refusal: Record<string, string> | null };

/** `count` POSTs to `path`, sent one after the other from one probe address: their statuses, the first refusal's headers. */
function probe(path: string, count: number, family: 4 | 6, ip4: string, ip6: string, env: Record<string, string> = {}): Probed {
  const cmd = PROBE.replaceAll('{path}', path).replaceAll('{count}', String(count)).replaceAll('{family}', String(family))
    .replaceAll('{ip4}', ip4).replaceAll('{ip6}', ip6).replaceAll('{ip}', family === 6 ? ip6 : ip4)
    .replaceAll('{url}', `${BASE}${path}`);
  const r = spawnSync('sh', ['-c', cmd], { encoding: 'utf8', timeout: 120_000, env: { ...process.env, ...env } });
  if (r.status !== 0) throw new Error(`probe failed: ${r.stderr}`);
  return JSON.parse(r.stdout.trim().split('\n').at(-1) ?? '{}') as Probed;
}

/** A JSON body of exactly `bytes` bytes. */
const body = (bytes: number) => Buffer.from(`{"x":"${'a'.repeat(bytes - 8)}"}`);

let api: APIRequestContext;
test.beforeAll(async () => { api = await request.newContext({ baseURL: BASE, ignoreHTTPSErrors: true }); });
test.afterAll(async () => { await api.dispose(); });

test('P1-1 every response carries the headers of P1.7 and P1.9: the app, the API and a refusal of the edge', async () => {
  const call = await api.post('/api/rpc/whoami', { headers: RPC, data: {} });
  const big = await api.post('/api/rpc/whoami', { headers: RPC, data: body(300_000) });
  expect(big.status()).toBe(413);
  expectHeaders('api', call.headers());
  expectHeaders('413', big.headers());
  // P1.5: `/`, a route of the app and index.html itself are index.html, never cached; a hashed asset is cached one year
  for (const path of ['/', '/home', '/index.html']) {
    const page = await api.get(path);
    expect(page.status(), path).toBe(200);
    expectHeaders(path, page.headers());
    expect(page.headers()['cache-control'], path).toBe('no-store');
  }
  const asset = /src="(\/assets\/[^"]+)"/.exec(await (await api.get('/')).text())?.[1] ?? '';
  expect(asset).not.toBe('');
  const cached = await api.get(asset);
  expectHeaders(asset, cached.headers());
  expect(cached.headers()['cache-control']).toBe('public, max-age=31536000, immutable');
});

test('P1-3 in the running stack, web alone publishes ports, 80 and 443: neither Postgres nor PostgREST is on the host', () => {
  const r = spawnSync('sh', ['-c', `${COMPOSE} ps --all --format json`], { encoding: 'utf8' });
  expect(r.status, r.stderr).toBe(0);
  const out = r.stdout.trim();
  type Row = { Service: string; Publishers?: { PublishedPort: number }[] | null };
  const rows = (out.startsWith('[') ? JSON.parse(out) : out.split('\n').map((l) => JSON.parse(l))) as Row[];
  expect(rows.map((s) => s.Service)).toEqual(expect.arrayContaining(['db', 'api', 'web']));
  const published = Object.fromEntries(rows.map((s) => [s.Service,
    [...new Set((s.Publishers ?? []).map((p) => p.PublishedPort).filter((p) => p > 0))].sort((a, b) => a - b)]));
  expect(Object.fromEntries(Object.entries(published).filter(([, p]) => p.length))).toEqual({ web: [80, 443] });
});

test('P1-4 a body over the limit → 413, to the byte: 256 000 on the API, 6 000 000 on document_upload only', async () => {
  const at = async (path: string, bytes: number) => (await api.post(path, { headers: RPC, data: body(bytes) })).status();
  expect(await at('/api/rpc/whoami', 256_000)).not.toBe(413);
  expect(await at('/api/rpc/whoami', 256_001)).toBe(413);
  expect(await at('/api/rpc/document_upload', 256_001)).not.toBe(413);
  expect(await at('/api/rpc/document_upload', 6_000_000)).not.toBe(413);
  expect(await at('/api/rpc/document_upload', 6_000_001)).toBe(413);
});

test('P1-7 a client\'s own X-Forwarded-For is replaced by its address; two addresses of one IPv6 /64 share the API\'s 600 calls', () => {
  const email = `edge-${RUN}@sync.test`;
  const me = client(0);
  probe('/api/rpc/login', 1, 4, me.ip4, me.ip6('1'), { SYNC_PROBE_EMAIL: email, SYNC_PROBE_XFF: '203.0.113.7' });
  const ip = psql('sync', `SELECT host(ip) FROM core.audit_log WHERE action = 'login_failure' AND user_email = '${email}' ORDER BY id DESC LIMIT 1`);
  expect(ip).toBe(me.ip4);
  // P1.13
  const net = client(1);
  const first = probe('/api/rpc/whoami', 300, 6, net.ip4, net.ip6('a1'));
  const second = probe('/api/rpc/whoami', 301, 6, client(5).ip4, net.ip6('a2'));
  expect(first.statuses.filter((s) => s === 429)).toEqual([]);
  expect(second.statuses.slice(0, 300).filter((s) => s === 429)).toEqual([]);
  expect(second.statuses[300]).toBe(429);
  expectHeaders('429', second.refusal);
});

test('P1-2 the 11th login in one minute from one address → 429', () => {
  const me = client(2);
  const { statuses, refusal } = probe('/api/rpc/login', 11, 4, me.ip4, me.ip6('1'));
  expect(statuses.slice(0, 10).filter((x) => x === 429)).toEqual([]);
  expect(statuses[10]).toBe(429);
  expectHeaders('429', refusal);
});

test('P1-6 the 601st API call in one minute from one address → 429', () => {
  const me = client(3);
  const { statuses, refusal } = probe('/api/rpc/whoami', 601, 4, me.ip4, me.ip6('1'));
  expect(statuses.slice(0, 600).filter((x) => x === 429)).toEqual([]);
  expect(statuses[600]).toBe(429);
  expectHeaders('429', refusal);
});

test('P1-9 the 31st refresh in one minute from one address → 429', () => {
  const me = client(4);
  const { statuses, refusal } = probe('/api/rpc/refresh', 31, 4, me.ip4, me.ip6('1'));
  expect(statuses.slice(0, 30).filter((x) => x === 429)).toEqual([]);
  expect(statuses[30]).toBe(429);
  expectHeaders('429', refusal);
});

test('P1-10 port 80 answers only with a 308 to https, carrying the headers of P1.7 and P1.9', async () => {
  const r = await api.get(`${BASE.replace(/^https:/, 'http:')}/home?x=1`, { maxRedirects: 0 });
  expect(r.status()).toBe(308);
  expect(r.headers().location).toBe(`${BASE}/home?x=1`);
  expectHeaders('308', r.headers());
});

test('P1-11 `/api` is the API\'s root, as `/api/` is, under the API\'s body limit', async () => {
  const bare = await api.get('/api', { headers: { Accept: 'application/openapi+json' } });
  const root = await api.get('/api/', { headers: { Accept: 'application/openapi+json' } });
  expect(bare.status()).toBe(root.status());
  expect(bare.headers()['content-type']).toBe(root.headers()['content-type']);
  expect(bare.headers()['content-type']).not.toMatch(/text\/html/);
  expectHeaders('/api', bare.headers());
  expect((await api.post('/api', { headers: RPC, data: body(256_001) })).status()).toBe(413);
});

test('P1-8 the app from the edge signs Ilyas in through the API and shows Home, with nothing refused by the CSP', async ({ browser }) => {
  const context = await browser.newContext({ baseURL: BASE, ignoreHTTPSErrors: true });
  const page = await context.newPage();
  const refused: string[] = [];
  page.on('console', (m) => { if (/Content Security Policy/i.test(m.text())) refused.push(m.text()); });
  await page.goto('/home');
  await page.getByLabel('Email').fill('ilyas@sync-demo.ma');
  await page.getByLabel('Password', { exact: true }).fill('Ilyas-demo-2025');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('tab').first()).toBeVisible();
  // F1.3: the refresh cookie works over the edge: a reload keeps the session
  await page.reload();
  await expect(page.getByRole('tab').first()).toBeVisible();
  expect(refused).toEqual([]);
  await context.close();
});
