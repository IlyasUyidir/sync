import { useState } from 'react';
import { rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import { formatStamp, plural } from '../format';
import { Header } from '../header/Header';
import { Card, Field, Form, Mark, useRun, WithReason } from '../page/parts';
import type { Role } from '../session/session';

type Open = { id: string; created_at: string; last_refresh_at: string; ip: string | null; user_agent: string | null };
/** F1.24: core.users_screen(). */
type User = { id: string; email: string; full_name: string; role: Role; active: boolean; must_change_password: boolean; me: boolean; created_at: string; last_sign_in: string | null; sessions: Open[] };

const ROLES: { value: Role; label: string }[] = [{ value: 'accountant', label: 'Accountant' }, { value: 'finance_manager', label: 'Finance manager' }, { value: 'auditor', label: 'Auditor' }, { value: 'sysadmin', label: 'System admin' }];
const roleOf = (r: Role) => ROLES.find((x) => x.value === r)?.label ?? r;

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

/** F1.17: who may sign in, as what, and where each is signed in now. */
export function UsersScreen() {
  const users = useRpc<User[]>('core', 'users_screen');
  const [last, setLast] = useState(users);
  if (users && users !== last) setLast(users);
  const [picked, setPicked] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const { busy, run, refused } = useRun([CREATE, ROLE, ACTIVE, RESET, REVOKE]);
  const list = users ?? last;
  if (!list) return <Header title="Users" headline="" />;
  const user = list.find((u) => u.id === picked);
  const live = list.filter((u) => u.active).length;
  return (
    <>
      <Header title="Users" headline={`${plural(live, 'person can sign in', 'people can sign in')}`} />
      <div className="pg pg-two">
        <Card label="People" title="People" side={<button type="button" className="j-outv" onClick={() => { setAdding(true); setPicked(null); }}>New user</button>}>
          <div className="pg-scroll"><table className="pg-t">
            <thead><tr><th scope="col">Name</th><th scope="col">Role</th><th scope="col">Last sign-in</th><th scope="col">Open sessions</th></tr></thead>
            <tbody>{list.map((u) => (
              <tr key={u.id} className={u.id === picked ? 'on' : u.active ? undefined : 'off'}>
                <td><button type="button" className="pg-open" aria-pressed={u.id === picked} onClick={() => { setPicked(u.id); setAdding(false); }}>{u.full_name}</button><small>{u.email}</small></td>
                <td>{roleOf(u.role)}{u.active ? null : <> <Mark>Deactivated</Mark></>}{u.active && u.must_change_password ? <small>has a temporary password</small> : null}</td>
                <td className="nw">{u.last_sign_in ? <span data-mask>{formatStamp(u.last_sign_in)}</span> : 'Never'}</td><td>{u.sessions.length || ''}</td>
              </tr>
            ))}</tbody>
          </table></div>
        </Card>
        {adding ? <NewUser busy={busy} refused={refused(CREATE)} onCancel={() => { setAdding(false); }}
          onAdd={(u) => { run(CREATE, [() => rpc('core', 'user_create', u)], () => { setAdding(false); }); }} />
          : user ? <One key={user.id} u={user} busy={busy} run={run} refused={refused} />
            : <Card label="A user" title="Pick someone"><p className="pg-soft">Their role, their password and their open sessions show here.</p></Card>}
      </div>
    </>
  );
}

function Password({ value, onChange }: { value: string; onChange: (v: string) => void }) {
  return (
    <>
      <Field label="Temporary password" size="w" value={value} onChange={onChange} hint="Give it to them yourself: it is not shown again, and they change it at the first sign-in" />
      <button type="button" className="j-out" onClick={() => { onChange(secret()); }}>Another one</button>
    </>
  );
}

function NewUser({ busy, refused, onCancel, onAdd }: { busy: boolean; refused: ReturnType<ReturnType<typeof useRun>['refused']>; onCancel: () => void; onAdd: (u: Record<string, unknown>) => void }) {
  const [t, setT] = useState(() => ({ full_name: '', email: '', role: 'accountant', password: secret() }));
  const set = (more: Partial<typeof t>) => { setT((x) => ({ ...x, ...more })); };
  return (
    <Card label="New user" title="New user">
      <Form label="New user" submit="Create user" busy={busy} ready={t.full_name.trim() !== '' && /^\S+@\S+$/.test(t.email.trim()) && t.password !== ''} refused={refused} onCancel={onCancel}
        onSubmit={() => { onAdd({ email: t.email.trim(), full_name: t.full_name.trim(), role: t.role, temp_password: t.password }); }}>
        <Field label="Name" size="w" autoFocus value={t.full_name} onChange={(full_name) => { set({ full_name }); }} />
        <Field label="Email" size="w" type="email" value={t.email} onChange={(email) => { set({ email }); }} />
        <Field label="Role" value={t.role} options={ROLES} onChange={(role) => { set({ role }); }} />
        <Password value={t.password} onChange={(password) => { set({ password }); }} />
      </Form>
    </Card>
  );
}

function One({ u, busy, run, refused }: { u: User; busy: boolean; run: ReturnType<typeof useRun>['run']; refused: ReturnType<typeof useRun>['refused'] }) {
  const [role, setRole] = useState<string>(u.role);
  const [password, setPassword] = useState<string | null>(null);
  // a new key closes a question that was answered
  const [asked, setAsked] = useState(0);
  const done = () => { setAsked((n) => n + 1); };
  return (
    <Card label={u.full_name} title={u.full_name} side={<Mark tone={u.active ? 'good' : 'plain'}>{u.active ? 'Active' : 'Deactivated'}</Mark>}>
      <dl className="pg-dl"><dt>Email</dt><dd>{u.email}</dd><dt>Role</dt><dd>{roleOf(u.role)}</dd><dt>Created</dt><dd><span data-mask>{formatStamp(u.created_at)}</span></dd></dl>
      {/* C2.4 */}
      {u.me ? <p className="pg-soft">This is you: another administrator changes your role.</p> : (
        <div className="pg-acts left" key={asked}>
          <WithReason label="Change role" ask="Reason" submit="Change role" busy={busy} refused={refused(ROLE)} onDone={(reason) => { run(ROLE, [() => rpc('core', 'user_set_role', { id: u.id, role, reason })], done); }}>
            <Field label="New role" value={role} options={ROLES} onChange={setRole} />
          </WithReason>
          <WithReason label={u.active ? 'Deactivate' : 'Reactivate'} ask="Reason" submit={u.active ? 'Deactivate' : 'Reactivate'} busy={busy} refused={refused(ACTIVE)}
            onDone={(reason) => { run(ACTIVE, [() => rpc('core', 'user_set_active', { id: u.id, active: !u.active, reason })], done); }} />
          {password === null ? <button type="button" className="j-out" disabled={busy} onClick={() => { setPassword(secret()); }}>Reset password</button> : (
            <Form label="Reset password" submit="Reset password" busy={busy} ready={password !== ''} refused={refused(RESET)} onCancel={() => { setPassword(null); }}
              onSubmit={() => { run(RESET, [() => rpc('core', 'user_reset_password', { id: u.id, temp_password: password })], () => { setPassword(null); }); }}>
              <Password value={password} onChange={setPassword} />
            </Form>
          )}
        </div>
      )}
      <h3>Open sessions</h3>
      {u.sessions.length ? (
        <table className="pg-t"><tbody>{u.sessions.map((s) => (
          <tr key={s.id}><td><span className="pg-mono">{s.ip ?? 'Unknown address'}</span><small>{s.user_agent}</small></td><td className="nw"><span data-mask>{formatStamp(s.last_refresh_at)}</span><small>last seen</small></td>
            <td className="r"><button type="button" className="j-out" disabled={busy} aria-label={`End the session from ${s.ip ?? 'an unknown address'}`} onClick={() => { run(REVOKE, [() => rpc('core', 'session_revoke', { id: s.id })]); }}>End it</button></td></tr>
        ))}</tbody></table>
      ) : <p className="pg-soft">Signed in nowhere.</p>}
      {(() => { const r = refused(REVOKE); return r ? <p className="refusal" role="alert">{r.sentence}<small>{r.code}</small></p> : null; })()}
    </Card>
  );
}
