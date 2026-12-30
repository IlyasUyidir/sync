import { useState } from 'react';
import { rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import { plural } from '../format';
import { Header } from '../header/Header';
import { NotEqualsIcon } from '../icons';
import { Field, Form, useRun } from '../page/parts';
import { Pop } from '../page/Pop';
import { Line } from '../page/stage';
import { Refusal } from '../Pages';
import { initials, type Role } from '../session/session';
import { browser, clock } from './words';
import '../page/stage.css';
import './admin.css';
import { inWords, msg, tr } from '../lang';

type Open = { id: string; created_at: string; last_refresh_at: string; ip: string | null; user_agent: string | null };
/** F1.24: core.users_screen(). */
type User = { id: string; email: string; full_name: string; role: Role; active: boolean; must_change_password: boolean; me: boolean; created_at: string; last_sign_in: string | null; sessions: Open[] };

const ROLES: { value: Role; label: string; does: string }[] = [{ value: 'accountant', label: msg('Accountant'), does: msg('Writes') }, { value: 'finance_manager', label: msg('Finance manager'), does: msg('Stamps') }, { value: 'auditor', label: msg('Auditor'), does: msg('Reads') },
  { value: 'sysadmin', label: msg('System admin'), does: msg('Runs') }];
const roleOf = (r: Role) => tr(ROLES.find((x) => x.value === r)?.label ?? r);

// no letter or digit that reads as another
const LETTERS = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
/** A password to hand over once: 16 characters from the browser's own random source. */
function secret(): string {
  const at = crypto.getRandomValues(new Uint32Array(16));
  return Array.from(at, (n) => LETTERS[n % LETTERS.length]).join('').replace(/(.{4})(?=.)/g, '$1-');
}

const CREATE = 'user-create';
const ROLE = 'user-role';
const ACTIVE = 'user-active';
const RESET = 'user-reset';
const REVOKE = 'user-revoke';

/** When someone last came in, as their card says it. */
function lastIn(u: User): string {
  if (u.active && u.must_change_password) return tr('Has a temporary password');
  if (!u.last_sign_in) return tr('Never came in');
  const { day, time, today } = clock(u.last_sign_in);
  return today ? tr`In at ${time}` : tr`In on ${day.slice(0, 5)}`;
}

/** F1.17: a badge for everyone who may sign in, under what they do; who writes never stamps. */
export function UsersScreen() {
  const users = useRpc<User[]>('core', 'users_screen');
  const [last, setLast] = useState(users);
  if (users && users !== last) setLast(users);
  const [picked, setPicked] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [active, setActive] = useState(true);
  const { busy, run, refused } = useRun([CREATE, ROLE, ACTIVE, RESET, REVOKE]);
  const list = users ?? last;
  if (!list) return <Header title={tr('Users')} headline="" />;
  const live = list.filter((u) => u.active).length;
  const shown = list.filter((u) => u.active === active);
  // the one signed in at most places, until someone is picked
  const user = shown.find((u) => u.id === picked) ?? shown.reduce<User | null>((a, u) => (a === null || u.sessions.length > a.sessions.length ? u : a), null);
  return (
    <>
      <Header title={tr('Users')} headline={plural(live, 'person can sign in', 'people can sign in')} />
      <div className="st-bar">
        <div className="st-tabs" role="group" aria-label={tr('Which users')}><button type="button" aria-pressed={active} onClick={() => { setActive(true); }}>{tr`Active ${live}`}</button><button type="button" aria-pressed={!active} onClick={() => { setActive(false); }}>{tr`Deactivated ${list.length - live}`}</button></div>
        <div className="st-acts">{adding ? <><button type="button" className="st-o" onClick={() => { setAdding(false); }}>{tr('Cancel')}</button><button type="submit" form="new-user" className="st-v" disabled={busy}>{tr('Create user')}</button></> : <button type="button" className="st-v" onClick={() => { setAdding(true); }}>{tr('New user')}</button>}</div>
      </div>
      <section className="st-card ad-posts" aria-label={tr('People')}>
        <i className="ad-wire" aria-hidden="true"></i>
        <span className="ad-apart" title={tr('Who writes an entry never stamps it')} aria-hidden="true"><NotEqualsIcon size={26} /></span>
        {ROLES.map((r) => {
          const mine = shown.filter((u) => u.role === r.value);
          return (
            <div key={r.value} className="ad-post">
              <h2>{tr(r.does)}</h2>
              <div className={mine.length > 1 ? 'ad-badges many' : 'ad-badges'}>{mine.map((u) => (
                <button key={u.id} type="button" className="ad-badge" aria-pressed={!adding && u === user} onClick={() => { setPicked(u.id); setAdding(false); }}>
                  <i className="ad-slot"></i>
                  <span className="ad-face"><b>{initials(u.full_name)}</b><span className="ad-dots" title={plural(u.sessions.length, 'open session', 'open sessions')}>{u.sessions.slice(0, 5).map((s) => <i key={s.id}></i>)}</span></span>
                  <strong>{u.full_name}</strong><span>{roleOf(u.role)}</span><span className="ad-in" data-mask>{lastIn(u)}</span>
                </button>
              ))}{mine.length === 0 ? <div className="ad-nobody">{tr('Nobody')}</div> : null}</div>
            </div>
          );
        })}
      </section>
      {adding ? <NewUser busy={busy} refused={refused(CREATE)} onAdd={(u) => { run(CREATE, [() => rpc('core', 'user_create', u)], () => { setAdding(false); setActive(true); }); }} />
        : user ? <One key={user.id} u={user} busy={busy} run={run} refused={refused} /> : null}
    </>
  );
}

type Refused = ReturnType<typeof useRun>['refused'];

function NewUser({ busy, refused, onAdd }: { busy: boolean; refused: ReturnType<Refused>; onAdd: (u: Record<string, unknown>) => void }) {
  const [t, setT] = useState(() => ({ full_name: '', email: '', role: 'accountant', password: secret() }));
  const set = (more: Partial<typeof t>) => { setT((x) => ({ ...x, ...more })); };
  const [tried, setTried] = useState(false);
  const mail = /^\S+@\S+$/.test(t.email.trim());
  return (
    <form id="new-user" className="st-card ad-user ad-new" aria-label={tr('New user')} onSubmit={(e) => {
      e.preventDefault();
      if (t.full_name.trim() === '' || !mail || t.password === '') { setTried(true); return; }
      if (!busy) onAdd({ email: t.email.trim(), full_name: t.full_name.trim(), role: t.role, temp_password: t.password });
    }}>
      <Line label={tr('Name')} hidden look="name" autoFocus placeholder={tr('New user')} value={t.full_name} invalid={tried && t.full_name.trim() === ''} onChange={(full_name) => { set({ full_name }); }} />
      <div className="ad-new-lines">
        <Line label={tr('Email')} value={t.email} invalid={tried && !mail} onChange={(email) => { set({ email }); }} />
        <Line label={tr('Role')} value={t.role} options={inWords(ROLES)} onChange={(role) => { set({ role }); }} />
        <Line label={tr('Temporary password')} look="secret" value={t.password} invalid={tried && t.password === ''} hint={tr('Give it to them yourself: it is not shown again')} onChange={(password) => { set({ password }); }} />
        <button type="button" className="st-o" onClick={() => { set({ password: secret() }); }}>{tr('Another one')}</button>
      </div>
      {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
    </form>
  );
}

function One({ u, busy, run, refused }: { u: User; busy: boolean; run: ReturnType<typeof useRun>['run']; refused: Refused }) {
  const [open, setOpen] = useState<'role' | 'active' | 'reset' | null>(null);
  const [role, setRole] = useState<string>(u.role);
  const [reason, setReason] = useState('');
  const [password, setPassword] = useState('');
  const close = () => { setOpen(null); setReason(''); };
  const ask = <Field label={tr('Reason')} size="w" value={reason} onChange={setReason} />;
  const ended = refused(REVOKE);
  return (
    <div className="st-stand">
      <section className="st-card ad-user" aria-label={u.full_name}>
        <div className="ad-who">
          <h2>{u.full_name}</h2><p>{u.email}<small>{tr`${roleOf(u.role)} since `}<span data-mask>{clock(u.created_at).day}</span></small></p>
          {/* C2.4 */}
          {u.me ? <p className="ad-me">{tr('This is you: another administrator changes your role.')}</p> : (
            <div className="ad-acts"><button type="button" className="st-v" data-pops disabled={busy} onClick={() => { setOpen('role'); }}>{tr('Change role')}</button><button type="button" className="st-o" data-pops disabled={busy} onClick={() => { setPassword(secret()); setOpen('reset'); }}>{tr('Reset password')}</button></div>
          )}
        </div>
        <div className="ad-where">
          <div className="ad-where-head"><b>{u.sessions.length ? tr`Signed in at ${plural(u.sessions.length, 'place', 'places')}` : tr('Signed in nowhere')}</b>
            {u.me ? null : <button type="button" className="st-o" data-pops disabled={busy} onClick={() => { setOpen('active'); }}>{u.active ? tr('Deactivate') : tr('Reactivate')}</button>}</div>
          {ended ? <Refusal sentence={ended.sentence} code={ended.code} /> : null}
          <ul>{u.sessions.map((s) => {
            const seen = clock(s.last_refresh_at);
            return (
              <li key={s.id}><span className="pg-mono">{s.ip ?? tr('Unknown')}</span><span title={s.user_agent ?? undefined}>{browser(s.user_agent)}</span><span className="ad-seen" title={tr('Last seen')} data-mask>{seen.today ? seen.time : seen.day}</span>
                <button type="button" className="st-o" disabled={busy} aria-label={tr`End the session from ${s.ip ?? tr('an unknown address')}`} onClick={() => { run(REVOKE, [() => rpc('core', 'session_revoke', { id: s.id })]); }}>{tr('End it')}</button></li>
            );
          })}</ul>
        </div>
      </section>
      {open === 'role' ? (
        <Pop label={tr('Change role')} className="ad-over" title={tr`What ${u.full_name} does`} onClose={close}>
          <Form label={tr('Change role')} submit={tr('Change role')} busy={busy} ready={reason.trim() !== '' && role !== u.role} refused={refused(ROLE)} onSubmit={() => { run(ROLE, [() => rpc('core', 'user_set_role', { id: u.id, role, reason: reason.trim() })], close); }}>
            <Field label={tr('New role')} value={role} options={ROLES.map((r) => ({ value: r.value, label: `${tr(r.label)} (${tr(r.does).toLowerCase()})` }))} onChange={setRole} />{ask}
          </Form>
        </Pop>
      ) : open === 'active' ? (
        <Pop label={u.active ? tr('Deactivate') : tr('Reactivate')} className="ad-over right" title={u.active ? tr`${u.full_name} can't sign in any more` : tr`${u.full_name} can sign in again`} onClose={close}>
          <Form label={u.active ? tr('Deactivate') : tr('Reactivate')} submit={u.active ? tr('Deactivate') : tr('Reactivate')} busy={busy} ready={reason.trim() !== ''} refused={refused(ACTIVE)}
            onSubmit={() => { run(ACTIVE, [() => rpc('core', 'user_set_active', { id: u.id, active: !u.active, reason: reason.trim() })], close); }}>{ask}</Form>
        </Pop>
      ) : open === 'reset' ? (
        <Pop label={tr('Reset password')} className="ad-over" title={tr('A temporary password')} onClose={close}>
          <Form label={tr('Reset password')} submit={tr('Reset password')} busy={busy} ready={password !== ''} refused={refused(RESET)} onSubmit={() => { run(RESET, [() => rpc('core', 'user_reset_password', { id: u.id, temp_password: password })], close); }}>
            <Field label={tr('Temporary password')} size="w" value={password} onChange={setPassword} hint={tr('Give it to them yourself: it is not shown again, and they change it at the first sign-in')} />
            <button type="button" className="j-out" onClick={() => { setPassword(secret()); }}>{tr('Another one')}</button>
          </Form>
        </Pop>
      ) : null}
    </div>
  );
}
