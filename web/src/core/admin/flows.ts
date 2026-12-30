import { firstName } from '../session/session';
import { clock } from './words';
import { tr } from '../lang';

/** core.security_flows(): one address and one person, let in or turned away. */
export type Flow = { ip: string | null; email: string | null; user: string | null; let_in: boolean; times: number; last_at: string; suspicious: boolean; locked_until: string | null };
export type Flows = { let_in: number; turned_away: number; suspicious: number; flows: Flow[] };

export type Box = { key: string; ip: string; none: boolean; let_in: boolean; times: number; top: number; tall: number; flows: Flow[]; said: string; locked: boolean };
export type Person = { key: string; name: string; times: number; y: number; r: number };
export type Drawing = { boxes: Box[]; people: Person[]; curves: { key: string; d: string; w: number }[]; more: number };

const [TOP, FOOT, TALL, FIRST, PITCH, MOST_BOXES, MOST_PEOPLE] = [74, 352, 100, 90, 80, 4, 8];
export const nameOf = (f: Flow) => f.user ?? f.email ?? tr('Nobody known');
const short = (f: Flow) => (f.user ? firstName(f.user) : f.email ?? tr('nobody known'));
const unique = (names: string[]) => [...new Set(names)];

/** Who came from where: the addresses that were let in, then those turned away, each with what it reached. */
export function drawing(all: Flow[], now?: string): Drawing {
  const by = new Map<string, Flow[]>();
  for (const f of [...all.filter((x) => x.let_in), ...all.filter((x) => !x.let_in)]) {
    const key = `${f.ip ?? ''} ${f.let_in ? 'in' : 'away'}`;
    by.set(key, [...(by.get(key) ?? []), f]);
  }
  const groups = [...by];
  // when there are too many, those turned away keep their place
  const away = groups.filter(([, f]) => !f[0]?.let_in);
  const keepAway = away.slice(0, Math.max(MOST_BOXES / 2, MOST_BOXES - (groups.length - away.length)));
  const kept = [...groups.filter(([, f]) => f[0]?.let_in).slice(0, MOST_BOXES - keepAway.length), ...keepAway];
  const n = kept.length;
  const tall = Math.min(TALL, (FOOT - TOP - (n - 1) * 12) / Math.max(1, n));
  const step = n > 1 ? (FOOT - TOP - tall) / (n - 1) : 0;
  const boxes = kept.map(([key, flows], i): Box => {
    const lock = flows.find((f) => f.locked_until !== null);
    const until = lock?.locked_until ? clock(lock.locked_until, now) : null;
    return { key, ip: flows[0]?.ip ?? tr('No address'), none: !flows[0]?.ip, let_in: flows[0]?.let_in ?? false, times: flows.reduce((t, f) => t + f.times, 0), top: TOP + i * step, tall, flows, locked: lock !== undefined,
      said: lock && until ? (Date.parse(lock.locked_until ?? '') < (now === undefined ? Date.now() : Date.parse(now)) ? tr`${short(lock)} was locked` : tr`${short(lock)} locked until ${until.time}`) : tr`Tried ${unique(flows.map(short)).slice(0, 3).join(', ')}` };
  });
  const times = new Map<string, { name: string; times: number }>();
  for (const b of boxes) if (b.let_in) for (const f of b.flows) { const k = f.email ?? ''; times.set(k, { name: nameOf(f), times: (times.get(k)?.times ?? 0) + f.times }); }
  const who = [...times].sort((a, b) => a[1].name.localeCompare(b[1].name)).slice(0, MOST_PEOPLE);
  const pitch = Math.min(PITCH, 320 / Math.max(1, who.length));
  const people = who.map(([key, p], i): Person => ({ key, ...p, y: FIRST + i * pitch, r: Math.min(30, pitch * .4) }));
  const curves = boxes.flatMap((b) => {
    if (!b.let_in) return [];
    const to = people.filter((p) => b.flows.some((f) => (f.email ?? '') === p.key));
    const gap = Math.min(14, (b.tall - 16) / Math.max(1, to.length));
    return to.map((p, i) => { const from = b.top + b.tall / 2 + (i - (to.length - 1) / 2) * gap; return { key: `${b.key}${p.key}`, d: `M330 ${from}C600 ${from} 620 ${p.y} 890 ${p.y}`, w: Math.min(7, gap / 2) }; });
  });
  return { boxes, people, curves, more: groups.length - n };
}

/** What the header says of them. */
export function headline(s: Flows): string {
  const worst = s.flows.filter((f) => !f.let_in).reduce<Flow | null>((a, f) => (a === null || f.times > a.times ? f : a), null);
  if (worst && worst.times >= 3) return tr`Someone tried ${short(worst)} ${worst.times} times`;
  if (s.suspicious) return s.suspicious === 1 ? tr('1 suspicious event') : tr`${s.suspicious} suspicious events`;
  return tr('Nothing suspicious');
}
