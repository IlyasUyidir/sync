import { Fragment, type ReactNode } from 'react';
import { NavLink, Navigate, useParams } from 'react-router';
import { changes } from '../admin/AuditScreen';
import { words } from '../admin/words';
import { useRpc } from '../api/useRpc';
import { formatStamp } from '../format';
import { Header } from '../header/Header';
import { Card } from '../page/parts';
import { SETTINGS } from '../routes';
import type { Session } from '../session/session';

const NAMES: Record<string, string> = {
  parties: 'Customers and suppliers', accounts: 'Accounts', company: 'Company', journals: 'Journals', 'bank-accounts': 'Bank accounts', tva: 'TVA', templates: 'Templates', 'bank-rules': 'Bank rules', checklist: 'Close checklist',
};

/** F1.14, F1.15: the settings of the role, a part at a time. `parts`: what each opens; the router gives them, so the core knows no plugin (P8.2). */
export function SettingsScreen({ session, parts }: { session: Session; parts: Record<string, ReactNode> }) {
  const { part } = useParams();
  const mine = SETTINGS[session.role] ?? [];
  if (!part && mine[0]) return <Navigate to={`/settings/${mine[0]}`} replace />;
  return (
    <>
      <Header title="Settings" headline="" />
      <div className="pg-bar"><nav className="pg-tabs" aria-label="Settings">{mine.map((p) => <NavLink key={p} className="j-tab pg-tab" to={`/settings/${p}`}>{NAMES[p] ?? p}</NavLink>)}</nav></div>
      <Fragment key={part}>{part ? parts[part] : null}</Fragment>
    </>
  );
}

type Change = { id: number; at: string; user: string | null; action: string; object_type: string; object_id: string; before: Record<string, unknown> | null; after: Record<string, unknown> | null };
const actionOf = (a: string) => (a.endsWith('_insert') ? 'Added' : a.endsWith('_update') ? 'Changed' : words(a));
const HIDDEN = new Set(['id', 'created_at', 'created_by', 'class', 'version']);

/** F1.16, F1.31: who changed what, and when. `id`: of one thing alone. */
export function History({ types, id = null }: { types: string[]; id?: string | null }) {
  const list = useRpc<Change[]>('core', 'setting_changes', { object_types: types, object_id: id });
  return (
    <Card label="Changes" title="Changes">
      {list?.length === 0 ? <p className="pg-soft">Nothing was changed yet.</p> : (
        <table className="pg-t" aria-busy={list === undefined}><tbody>{(list ?? []).map((c) => {
          const what = changes(c.before, c.after).filter((x) => !HIDDEN.has(x.field));
          const name = (c.after?.name ?? c.after?.label ?? c.before?.name ?? c.before?.label) as string | undefined;
          return (
            <tr key={c.id}><td className="nw"><span data-mask>{formatStamp(c.at)}</span><small>{c.user}</small></td>
              <td><b>{actionOf(c.action)}</b>{id === null ? ` ${name ?? c.object_id}` : ''}<small>{c.before === null ? '' : what.map((x) => `${words(x.field).toLowerCase()}: ${x.was === '' ? 'nothing' : x.was} → ${x.is === '' ? 'nothing' : x.is}`).join(', ')}</small></td></tr>
          );
        })}</tbody></table>
      )}
    </Card>
  );
}
