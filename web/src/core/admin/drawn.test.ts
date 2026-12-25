// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { formatAmount, type Amount, type IsoDate } from '../format';
import { moved } from './AuditScreen';
import { said, snake } from './chain';
import { drawing, headline, type Flow } from './flows';
import { headline as backedUp, nights, weight, type Run } from './nights';
import { barAt, look, slots } from './strip';
import { browser, clock, done } from './words';

const day = (s: string) => s as IsoDate;

describe('what the auditor and the administrator see, as it is drawn', () => {
  const flow = (more: Partial<Flow>): Flow => ({ ip: '127.0.0.1', email: 'aya@x.ma', user: 'Aya Baha', let_in: true, times: 1, last_at: '2026-12-24T17:00:00Z', suspicious: false, locked_until: null, ...more });
  it('Security: a box an address, a line to each person; who was turned away reaches nobody', () => {
    const away = flow({ ip: '192.0.2.66', email: 'ilyas@x.ma', user: 'Ilyas Bouazza', let_in: false, times: 5, suspicious: true, locked_until: '2026-12-24T16:53:00Z' });
    const d = drawing([away, flow({ times: 3 }), flow({ email: 'omar@x.ma', user: 'Omar Tazi' })], '2026-12-24T16:40:00Z');
    expect(d.boxes.map((b) => `${b.ip} ${b.times} ${b.top} ${b.tall}`)).toEqual(['127.0.0.1 4 74 100', '192.0.2.66 5 252 100']);
    expect(d.boxes[1]?.said).toMatch(/^Ilyas locked until \d\d:\d\d$/);
    expect(drawing([away], '2026-12-25T10:00:00Z').boxes[0]?.said).toBe('Ilyas was locked');
    expect(d.people.map((p) => `${p.name} ${p.times} ${p.y}`)).toEqual(['Aya Baha 3 90', 'Omar Tazi 1 170']);
    expect(d.curves).toHaveLength(2);
    expect([headline({ let_in: 4, turned_away: 5, suspicious: 3, flows: [away] }), headline({ let_in: 0, turned_away: 0, suspicious: 0, flows: [] })]).toEqual(['Someone tried Ilyas 5 times', 'Nothing suspicious']);
  });
  it('Security: with many addresses, four are drawn, those turned away among them, and the rest counted', () => {
    const many = Array.from({ length: 9 }, (_, i) => flow({ ip: `10.0.0.${i}`, let_in: i !== 8 }));
    const d = drawing(many);
    expect([d.boxes.length, d.boxes.filter((b) => !b.let_in).length, d.more]).toEqual([4, 1, 5]);
    expect(Math.max(...d.boxes.map((b) => b.top + b.tall))).toBeLessThanOrEqual(352);
    expect(drawing([]).boxes).toEqual([]);
  });

  it('Audit: a bar an action; the one pointed at', () => {
    expect([look([1, 'ledger', 'validate', true]).tone, look([1, 'security', 'login_failure', false]).tone, look([1, 'refusal', 'validate', false]).tone, look([1, 'rule', 'x', false]).tall]).toEqual(['ink', 'bad', 'bad', 50]);
    expect(slots(400, 1128).pitch).toBeCloseTo(2.82);
    expect(slots(3, 1128).pitch).toBe(12); // a few stay bars
    for (const n of [1, 7, 400]) for (const k of [0, n - 1]) expect(barAt(k * slots(n, 1128).pitch + slots(n, 1128).wide / 2, n, 1128)).toBe(k);
    expect([barAt(-9, 5, 1128), barAt(1128, 5, 1128)]).toEqual([0, 4]);
  });
  it('Audit: the fields read first come first, an amount as an amount', () => {
    expect(moved({ version: 1, capital: null, name: 'My company', ice: null }, { version: 2, capital: 100000, name: 'Sync Demo SARL', ice: '001' }).map((c) => `${c.field}: ${c.was || '-'} ${c.is}`))
      .toEqual(['Name: My company Sync Demo SARL', 'ICE: - 001', `Capital: - ${formatAmount('100000.00' as unknown as Amount)}`, 'Version: 1 2']);
  });

  it('Integrity: the chain turns at each end, each ring the end of the one before', () => {
    const { each, rings, joins } = snake(30);
    expect([each, rings.length, joins.length]).toEqual([1, 30, 29]);
    expect([rings[13], rings[14], rings[27], rings[28]].map((r) => `${r?.upto} ${r?.x} ${r?.y}`)).toEqual(['14 13 0', '15 13 1', '28 0 1', '29 0 2']);
    expect(joins.filter((j) => j.down).map((j) => j.x)).toEqual([13, 0]);
    expect(snake(0).rings).toEqual([]);
  });
  it('Integrity: a long chain, several links a ring; the ring that holds the first bad link is the broken one, and nothing after it is known', () => {
    const { each, rings } = snake(368);
    expect([each, rings.length, rings.at(-1)?.upto]).toEqual([6, 62, 368]);
    const says = (bad: number) => rings.map((r) => said(r, each, true, bad));
    expect(says(0).every((x) => x === 'holds')).toBe(true);
    expect(says(7).slice(0, 3)).toEqual(['holds', 'broken', 'unknown']);
    expect(says(12).slice(0, 3)).toEqual(['holds', 'broken', 'unknown']);
    expect(says(368).at(-1)).toBe('broken');
    expect(says(368).filter((x) => x === 'broken')).toHaveLength(1);
    expect(rings.some((r) => said(r, each, false, 0) !== 'unknown')).toBe(false);
  });

  it('Logs: fourteen nights, and a restore test holds until the next one', () => {
    const run = (job: Run['job'], d: string, more: Partial<Run> = {}): Run => ({ job, day: day(d), status: 'ok', size: null, error: null, at: `${d}T01:30:00Z`, ...more });
    const n = { today: day('2026-12-24'), errors: 0, runs: [run('restore_test', '2026-12-06'), run('restore_test', '2026-12-13'), run('restore_test', '2026-12-20', { status: 'failed' }), run('backup', '2026-12-23', { size: 2e6 }), run('backup', '2026-12-24', { size: 4e6 })] };
    const d = nights(n);
    expect([d.nights.length, d.nights[0]?.label, d.nights.at(-1)?.label, d.nights[0]?.backup]).toEqual([14, '11', '24', null]);
    expect(d.spans.map((s) => `${s.from} ${s.days} ${s.run.status}`)).toEqual(['0 2 ok', '2 7 ok', '9 5 failed']);
    expect(n.runs.slice(3).map(d.tall)).toEqual([53, 105]);
    const at = (iso: string) => Date.parse(iso);
    expect([backedUp(n, at('2026-12-24T09:00:00Z')), backedUp(n, at('2026-12-28T09:00:00Z')), backedUp({ ...n, runs: [] }), backedUp({ ...n, runs: [run('backup', '2026-12-24', { status: 'failed' })] })])
      .toEqual(['Backed up last night', 'Last backed up 4 days ago', 'Never backed up', 'The last backup failed']);
    expect([weight(4612345), weight(4612345, false), weight(8200), weight(null)]).toEqual(['4,6 MB', '4,6', '8 KB', '']);
  });

  it('what was done, when, and from which browser, in words', () => {
    expect(['company_update', 'login_failure', 'tva_prepare', 'something_else'].map(done)).toEqual(['Company changed', 'Wrong password or email', 'TVA prepared', 'Something else']);
    expect(clock('2026-01-10T23:30:00Z', '2026-01-11T08:00:00Z').today).toBe(true); // Casablanca's day
    expect(['Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0', 'curl/8.5', null].map(browser))
      .toEqual(['Chrome, Mac', 'Firefox, Windows', 'curl/8.5', 'Unknown browser']);
  });
});
