// P1-2, P1-6, P1-7: one client of the edge, at an address of its own: `count` POSTs to `url`, one after the other; prints
// their statuses as JSON. Runs in a container on the edge network (make e2e), or here with SYNC_PROBE (any Node).
// Usage: node probe.mts <url> <count> <4|6> [local address]
import { Agent, request } from 'node:https';

const [url = '', count = '1', family = '4', local] = process.argv.slice(2);
const target = new URL(url);
// the site's name, whatever address the request goes to
const host = process.env.SYNC_HOST || 'localhost';
const agent = new Agent({ keepAlive: true, maxSockets: 1 });
const body = target.pathname.endsWith('/login') ? JSON.stringify({ email: 'edge-probe@sync.test', password: 'Not-the-password-1' }) : '{}';

function post(): Promise<number> {
  return new Promise((resolve, reject) => {
    const req = request({
      host: target.hostname.replace(/^\[|\]$/g, ''), port: target.port || 443, path: target.pathname, method: 'POST', agent,
      family: Number(family), servername: host, rejectUnauthorized: false, ...(local ? { localAddress: local } : {}),
      headers: { Host: host, 'Content-Type': 'application/json', 'Accept-Profile': 'core', 'Content-Profile': 'core', 'Sync-Client': 'web' },
    }, (res) => { res.resume(); res.on('end', () => resolve(res.statusCode ?? 0)); });
    req.on('error', reject);
    req.end(body);
  });
}

const statuses: number[] = [];
for (let i = 0; i < Number(count); i++) statuses.push(await post());
agent.destroy();
console.log(JSON.stringify(statuses));
