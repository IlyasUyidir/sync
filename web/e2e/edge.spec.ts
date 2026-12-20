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
  ?? `docker run --rm --network sync_edge --ip {ip4} --ip6 {ip6} -e SYNC_HOST -v ${resolve(import.meta.dirname, 'support')}:/probe:ro ${NODE} node /probe/probe.mts https://web{path} {count} {family}`;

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

/** The statuses of `count` POSTs to `path`, sent one after the other from one probe address. */
function probe(path: string, count: number, family: 4 | 6, ip4: string, ip6: string): number[] {
  const cmd = PROBE.replaceAll('{path}', path).replaceAll('{count}', String(count)).replaceAll('{family}', String(family))
    .replaceAll('{ip4}', ip4).replaceAll('{ip6}', ip6).replaceAll('{ip}', family === 6 ? ip6 : ip4)
    .replaceAll('{url}', `${BASE}${path}`);
  const r = spawnSync('sh', ['-c', cmd], { encoding: 'utf8', timeout: 120_000 });
  if (r.status !== 0) throw new Error(`probe failed: ${r.stderr}`);
  return JSON.parse(r.stdout.trim().split('\n').at(-1) ?? '[]') as number[];
}

let api: APIRequestContext;
test.beforeAll(async () => { api = await request.newContext({ baseURL: BASE, ignoreHTTPSErrors: true }); });
test.afterAll(async () => { await api.dispose(); });

test('P1-1 every response carries the headers of P1.7 and P1.9: the app, the API and a refusal of the edge', async () => {
  const page = await api.get('/home');
  const call = await api.post('/api/rpc/whoami', { headers: RPC, data: {} });
  const big = await api.post('/api/rpc/whoami', { headers: RPC, data: { x: 'a'.repeat(300_000) } });
  for (const [what, r] of [['app', page], ['api', call], ['413', big]] as const) {
    for (const [name, value] of Object.entries(HEADERS)) expect(r.headers()[name], `${what}: ${name}`).toBe(value);
  }
  // P1.5: a route of the app is index.html, never cached; a hashed asset is cached one year
  expect(page.headers()['cache-control']).toBe('no-store');
  const asset = /src="(\/assets\/[^"]+)"/.exec(await page.text())?.[1] ?? '';
  expect((await api.get(asset)).headers()['cache-control']).toBe('public, max-age=31536000, immutable');
});

test('P1-4 a body over the limit → 413: 256 KB on the API, 6 MB on document_upload only', async () => {
  const at = (path: string, size: number) => api.post(path, { headers: RPC, data: { x: 'a'.repeat(size) } });
  expect((await at('/api/rpc/whoami', 300_000)).status()).toBe(413);
  expect((await at('/api/rpc/whoami', 200_000)).status()).not.toBe(413);
  expect((await at('/api/rpc/document_upload', 3_000_000)).status()).not.toBe(413);
  expect((await at('/api/rpc/document_upload', 6_500_000)).status()).toBe(413);
});

test('P1-7 a client\'s own X-Forwarded-For is replaced by its address; two addresses of one IPv6 /64 share the API\'s 600 calls', async () => {
  const email = `edge-${Date.now()}@sync.test`;
  await api.post('/api/rpc/login', { headers: { ...RPC, 'X-Forwarded-For': '203.0.113.7' }, data: { email, password: 'Not-the-password-1' } });
  const ip = psql('sync', `SELECT ip FROM core.audit_log WHERE action = 'login_failure' AND user_email = '${email}' ORDER BY id DESC LIMIT 1`);
  expect(ip).not.toBe('');
  expect(ip).not.toBe('203.0.113.7');
  // P1.13
  const first = probe('/api/rpc/whoami', 300, 6, '172.31.77.231', 'fd00:5c:77::a1');
  const second = probe('/api/rpc/whoami', 301, 6, '172.31.77.232', 'fd00:5c:77::a2');
  expect(first.filter((s) => s === 429)).toEqual([]);
  expect(second.slice(0, 300).filter((s) => s === 429)).toEqual([]);
  expect(second[300]).toBe(429);
});

test('P1-2 the 11th login in one minute from one address → 429', async () => {
  const s = probe('/api/rpc/login', 11, 4, '172.31.77.233', 'fd00:5c:77::b3');
  expect(s.slice(0, 10).filter((x) => x === 429)).toEqual([]);
  expect(s[10]).toBe(429);
});

test('P1-6 the 601st API call in one minute from one address → 429', async () => {
  const s = probe('/api/rpc/whoami', 601, 4, '172.31.77.234', 'fd00:5c:77::b4');
  expect(s.slice(0, 600).filter((x) => x === 429)).toEqual([]);
  expect(s[600]).toBe(429);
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
