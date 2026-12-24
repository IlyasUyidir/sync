import { useRpc } from '../../core/api/useRpc';
import { formatStamp, monthName, monthYear, plural } from '../../core/format';
import { Header } from '../../core/header/Header';
import type { Session } from '../../core/session/session';
import { HomeScreen } from './HomeScreen';

// F9.5, F9.6, F1.23: the Home of `auditor` and of `sysadmin`, each one call, and never a book endpoint for the sysadmin.
// P7.12: the mockup has neither; built from its tile (to approve).

type Integrity = { ok: boolean; checked_at: string } | null;

type AuditKind = 'refusal' | 'period_reopen' | 'reversal' | 'draft_discard';
export type AuditorSummary = {
  integrity: Integrity;
  since: string;
  counts: Record<AuditKind, number>;
  rows: {
    kind: AuditKind; at: string; user_id: string | null; user_name: string | null; object_type: string | null;
    object_id: string | null;
  }[];
};

type Job = { status: 'running' | 'ok' | 'failed'; finished_at: string | null; last_ok_at: string | null } | null;
export type AdminSummary = {
  since: string; failed_sign_ins: number; locks: number; suspicious: number; active_sessions: number; backup: Job;
  restore_test: Job; integrity: Integrity;
};

const KINDS: Record<AuditKind, [string, string]> = {
  refusal: ['Refusals', 'Refused'],
  period_reopen: ['Periods reopened', 'Period reopened'],
  reversal: ['Reversals', 'Reversal validated'],
  draft_discard: ['Drafts discarded', 'Draft discarded'],
};

/** A foot part: a text, or a real-clock time masked alone (P7.9) after its label. */
type Foot = string | { label: string; at: string };

function Tile({ head, side, figure, foot }: { head: string; side: string; figure: string; foot: Foot[] }) {
  return (
    <div className="tile">
      <div className="tile-head"><span>{head}</span><span>{side}</span></div>
      <div className="tile-figure">{figure}</div>
      <div className="tile-foot mono">
        {foot.map((f) => (typeof f === 'string'
          ? <span key={f}>{f}</span>
          : <span key={f.label}>{f.label ? `${f.label} ` : ''}<span data-mask>{formatStamp(f.at)}</span></span>))}
      </div>
    </div>
  );
}

function integrityTile(i: Integrity) {
  return (
    <Tile head="Integrity" side="nightly" figure={i === null ? '—' : i.ok ? 'Intact' : 'Broken'}
      foot={[i === null ? 'Not checked yet' : { label: '', at: i.checked_at }]} />
  );
}

export function AuditorHome({ session }: { session: Session }) {
  const s = useRpc<AuditorSummary>('home', 'auditor_summary');
  const title = monthName(session.today);
  if (!s) return <Header title={title} headline="" period={monthYear(session.today)} />;
  const i = s.integrity;
  return (
    <>
      <Header title={title} headline={i === null ? 'No integrity check yet' : i.ok ? 'The chains are intact' : 'A chain is broken'}
        period={monthYear(session.today)} />
      <section aria-label="Last 7 days" className="summary">
        {integrityTile(s.integrity)}
        {(Object.keys(KINDS) as AuditKind[]).map((k) => (
          <Tile key={k} head={KINDS[k][0]} side="7 days" figure={String(s.counts[k])} foot={[]} />
        ))}
      </section>
      <section aria-label="Newest events" className="events">
        {s.rows.map((r) => (
          <div key={`${r.kind}${r.at}${r.object_id}`} className="event">
            <span className="event-kind">{KINDS[r.kind][1]}</span>
            <span>{r.user_name ?? '—'}</span>
            {/* G4.1: a refused creation has no id yet */}
            <span className="event-object mono">{[r.object_type, r.object_id].filter(Boolean).join(' ') || '—'}</span>
            <span data-mask className="event-when mono">{formatStamp(r.at)}</span>
          </div>
        ))}
      </section>
    </>
  );
}

const STATUS = { running: 'Running', ok: 'OK', failed: 'Failed' } as const;

function jobTile(head: string, j: Job) {
  return (
    <Tile head={head} side="last run" figure={j === null ? '—' : STATUS[j.status]}
      foot={j === null ? ['Never run'] : [
        j.finished_at ? { label: '', at: j.finished_at } : '',
        ...(j.status === 'ok' ? [] : [j.last_ok_at ? { label: 'last ok', at: j.last_ok_at } : 'never ok']),
      ]} />
  );
}

export function AdminHome({ session }: { session: Session }) {
  const s = useRpc<AdminSummary>('home', 'admin_summary');
  const title = monthName(session.today);
  if (!s) return <Header title={title} headline="" />;
  return (
    <>
      <Header title={title}
        headline={s.suspicious === 0 ? 'Nothing suspicious in 24 hours' : `${plural(s.suspicious, 'suspicious event', 'suspicious events')} in 24 hours`}
      />
      <section aria-label="Last 24 hours" className="summary">
        <Tile head="Failed sign-ins" side="24 hours" figure={String(s.failed_sign_ins)} foot={[]} />
        <Tile head="Locks" side="24 hours" figure={String(s.locks)} foot={[]} />
        <Tile head="Suspicious" side="24 hours" figure={String(s.suspicious)} foot={[]} />
        <Tile head="Active sessions" side="now" figure={String(s.active_sessions)} foot={[]} />
        {jobTile('Backup', s.backup)}
        {jobTile('Restore test', s.restore_test)}
        {integrityTile(s.integrity)}
      </section>
    </>
  );
}

/** F9: each role's Home; only the book roles read the books (F1.23). */
export function RoleHome({ session }: { session: Session }) {
  if (session.role === 'auditor') return <AuditorHome session={session} />;
  if (session.role === 'sysadmin') return <AdminHome session={session} />;
  return <HomeScreen session={session} />;
}
