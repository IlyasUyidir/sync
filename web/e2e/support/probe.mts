// P1-2, P1-6, P1-7, P1-9: one client of the edge, at an address of its own: `count` POSTs to `url`, one after the other;
// prints their statuses and the headers of the first refusal of the edge (413, 429) as JSON. Runs in a container on the
// edge network (make e2e), or here with SYNC_PROBE (any Node).
// Usage: node probe.mts <url> <count> <4|6> [local address]
// SYNC_PROBE_EMAIL: the email a login is tried with; SYNC_PROBE_XFF: an X-Forwarded-For of the client's own, sent along.
import { Agent, request } from 'node:https';

const [url = '', count = '1', family = '4', local] = process.argv.slice(2);
const target = new URL(url);
// the site's name, whatever address the request goes to
const host = process.env.SYNC_HOST || 'localhost';
const agent = new Agent({ keepAlive: true, maxSockets: 1 });
const email = process.env.SYNC_PROBE_EMAIL || 'edge-probe@sync.test';
const body = target.pathname.endsWith('/login') ? JSON.stringify({ email, password: 'Not-the-password-1' }) : '{}';
const xff = process.env.SYNC_PROBE_XFF ? { 'X-Forwarded-For': process.env.SYNC_PROBE_XFF } : {};

type Answer = { status: number; headers: Record<string, string> };

function post(): Promise<Answer> {
  return new Promise((resolve, reject) => {
    const req = request({
      host: target.hostname.replace(/^\[|\]$/g, ''), port: target.port || 443, path: target.pathname, method: 'POST', agent,
      family: Number(family), servername: host, rejectUnauthorized: false, ...(local ? { localAddress: local } : {}),
      headers: { Host: host, 'Content-Type': 'application/json', 'Accept-Profile': 'core', 'Content-Profile': 'core', 'Sync-Client': 'web', ...xff },
    }, (res) => {
      const headers = Object.fromEntries(Object.entries(res.headers).map(([k, v]) => [k, Array.isArray(v) ? v.join(', ') : v ?? '']));
      res.resume();
      res.on('end', () => resolve({ status: res.statusCode ?? 0, headers }));
    });
    req.on('error', reject);
    req.end(body);
  });
}

const statuses: number[] = [];
let refusal: Record<string, string> | null = null;
for (let i = 0; i < Number(count); i++) {
  const a = await post();
  statuses.push(a.status);
  if (!refusal && (a.status === 413 || a.status === 429)) refusal = a.headers;
}
agent.destroy();
console.log(JSON.stringify({ statuses, refusal }));
