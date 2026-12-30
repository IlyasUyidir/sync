import type { IsoDate } from '../format';
import { tr } from '../lang';

export type Run = { job: 'backup' | 'integrity' | 'restore_test'; day: IsoDate; status: 'running' | 'ok' | 'failed'; size: number | null; error: string | null; at: string };
/** core.job_nights(). */
export type Nights = { today: IsoDate; runs: Run[]; errors: number };
const DAYS = 14;

const shift = (d: IsoDate, n: number) => new Date(Date.parse(`${d}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10) as IsoDate;
export type Night = { day: IsoDate; label: string; backup: Run | null; integrity: Run | null };
export type Span = { from: number; days: number; run: Run };

/** The last fourteen nights, and how long each restore test holds: until the next one. */
export function nights(n: Nights): { nights: Night[]; spans: Span[]; tall: (r: Run) => number } {
  const first = shift(n.today, 1 - DAYS);
  const on = (job: Run['job'], day: IsoDate) => n.runs.find((r) => r.job === job && r.day === day) ?? null;
  const list = Array.from({ length: DAYS }, (_, i) => { const day = shift(first, i); return { day, label: String(Number(day.slice(8))), backup: on('backup', day), integrity: on('integrity', day) }; });
  const tests = n.runs.filter((r) => r.job === 'restore_test').sort((a, b) => (a.day < b.day ? -1 : 1));
  const place = (d: IsoDate) => Math.max(0, list.findIndex((x) => x.day === d));
  const spans = tests.map((run, i) => { const from = run.day < first ? 0 : place(run.day); const next = tests[i + 1]; return { run, from, days: (next ? place(next.day) : DAYS) - from }; }).filter((s) => s.days > 0);
  const most = Math.max(1, ...n.runs.map((r) => r.size ?? 0));
  return { nights: list, spans, tall: (r) => Math.max(34, Math.round((105 * (r.size ?? 0)) / most)) };
}

/** 4 612 345 bytes as 4,6 MB. */
export function weight(bytes: number | null, unit = true): string {
  if (bytes === null) return '';
  const [n, u] = bytes >= 1e6 ? [(bytes / 1e6).toFixed(1).replace('.', ','), 'MB'] : [String(Math.max(1, Math.round(bytes / 1e3))), 'KB'];
  return unit || u === 'KB' ? `${n} ${u}` : n;
}

export function headline(n: Nights, now = Date.now()): string {
  const backups = n.runs.filter((r) => r.job === 'backup');
  const last = backups.at(-1);
  if (!last) return tr('Never backed up');
  if (last.status === 'failed') return tr('The last backup failed');
  if (last.status === 'running') return tr('Backing up now');
  // a night and its margin (P6.13: what was missed while the machine was off runs later)
  const hours = (now - Date.parse(last.at)) / 3_600_000;
  const days = Math.max(2, Math.round(hours / 24));
  return hours < 26 ? tr('Backed up last night') : tr`Last backed up ${days} days ago`;
}
