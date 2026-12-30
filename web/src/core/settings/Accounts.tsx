import { useState } from 'react';
import { Link } from 'react-router';
import { rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import { PlusIcon } from '../icons';
import { useRun } from '../page/parts';
import type { Session } from '../session/session';
import { follow, groupName, under, type Account } from './chart';
import { useCore, useKept } from './core';
import { Line } from '../page/stage';
import { Bar, Changes, Save, useHeadline, Why } from './frame';
import { sayDb, tr } from '../lang';

const ADD = 'account-add';
const SAVE = 'account-save';
const ACTIVE = 'account-active';
const plain = (s: string) => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
const MOST = 60;
// the account of the bank's fees, where it opens
const FIRST = '6147';

/** F1.14, C3: an account's number, read digit by digit; its name corrected, a sub-account added with one more digit. */
export function Accounts({ session }: { session: Session }) {
  const list = useKept(useRpc<Account[]>('core', 'account_list'));
  // the templates are the Finance manager's (F1.15)
  const core = useCore(session.role === 'finance_manager');
  useHeadline(list ? tr`${list.length} accounts` : '');
  return list ? <Chart all={list} templates={(core?.templates ?? []).filter((t) => t.active)} /> : null;
}

function Chart({ all, templates }: { all: Account[]; templates: { code: string; label: string; lines: { account_no: string | null }[] }[] }) {
  const [path, setPath] = useState(() => (all.some((a) => a.number === FIRST) ? FIRST : all[0]?.number ?? ''));
  const [search, setSearch] = useState('');
  const [adding, setAdding] = useState(false);
  const { refused } = useRun([ADD, SAVE, ACTIVE]);
  const t = plain(search.trim());
  const found = t === '' ? [] : all.filter((a) => a.number.startsWith(t) || plain(a.label).includes(t));
  const account = all.find((a) => a.number === path);
  const go = (to: string) => { setPath(follow(all, to)); setAdding(false); };
  const levels = [0, 1, 2, 3].filter((n) => n <= path.length);
  const tail = path.slice(4);
  return (
    <>
      <Bar><div className="st-line st-search short"><div className="st-write"><input type="search" aria-label={tr('Number or name')} placeholder={tr('Number or name')} value={search} onChange={(e) => { setSearch(e.target.value); }} /></div></div></Bar>
      <Changes types={['account']} id={account && !adding ? account.number : null} />
      <Why refused={refused(ADD) ?? refused(SAVE) ?? refused(ACTIVE)} />
      <section className="st-card st-chart" aria-label={tr('Accounts')}>
        {t !== '' ? (
          <>
            <div className="st-found">{found.slice(0, MOST).map((a) => <button key={a.number} type="button" className={`st-row${a.active ? '' : ' off'}`} aria-pressed={a.number === path} onClick={() => { go(a.number); setSearch(''); }}><b>{a.number}</b><span title={a.label}>{a.label}</span></button>)}</div>
            {found.length === 0 ? <p className="pg-soft">{tr('No account by that number or name.')}</p> : found.length > MOST ? <p className="st-rest">{tr`The first ${MOST} of ${found.length}.`}</p> : null}
          </>
        ) : (
          <>
            {levels.map((n) => (
              <div key={n} className={`st-level l${n}`}>
                <div className="st-digit" aria-hidden="true">{path[n]}</div>
                <div className="st-rows" role="group" aria-label={[tr('Class'), tr('Second digit'), tr('Third digit'), tr('Account')][n]}>{under(all, path.slice(0, n), path).map((r) => (
                  <button key={r.path} type="button" className={`st-row${r.active ? '' : ' off'}${r.deep ? ' deep' : ''}`} aria-pressed={r.path === (n < 3 ? path.slice(0, n + 1) : path) || (n === 3 && !r.deep && path.startsWith(r.path) && path !== r.path ? 'mixed' : false)} onClick={() => { go(r.path); }}>
                    <b>{r.digit}</b><span title={r.label}>{r.label}</span>{r.count === null ? null : <small>{r.count}</small>}
                  </button>
                ))}</div>
              </div>
            ))}
            <div className="st-more">
              <div className="st-more-top">{tail ? <div className={tail.length > 1 ? 'st-digit tail' : 'st-digit'} aria-hidden="true">{tail}</div> : null}
                <button type="button" className={tail ? 'st-plus thin' : 'st-plus'} aria-label={tr('Add an account')} aria-pressed={adding} onClick={() => { setAdding(true); }}><PlusIcon /></button></div>
              <b>{tr('One more digit')}</b><span>{`${path}_`}</span>
            </div>
          </>
        )}
      </section>
      {adding ? <Adding key={path} path={path} all={all} onDone={(made) => { setAdding(false); if (made) setPath(made); }} />
        : account ? <One key={account.number} a={account} used={templates.filter((x) => x.lines.some((l) => l.account_no === account.number))} />
          : <section className="st-card st-account" aria-label={path}><span className="st-number">{path}</span><b>{groupName(path)}</b></section>}
    </>
  );
}

// what is refused is said by the chart, which stays
function One({ a, used }: { a: Account; used: { code: string; label: string }[] }) {
  const { busy, run } = useRun([]);
  const [label, setLabel] = useState(a.label);
  // C4.13: a name left as it was read takes the one a colleague gave it since
  const [read, setRead] = useState(a.label);
  if (a.label !== read) { setRead(a.label); if (label === read) setLabel(a.label); }
  const ready = label.trim() !== '' && label.trim() !== a.label;
  const [first, second] = used;
  return (
    <form id="account" className="st-card st-account" aria-label={a.number} onSubmit={(e) => { e.preventDefault(); if (ready) run(SAVE, [() => rpc('core', 'account_update', { number: a.number, label: label.trim() })]); }}>
      <Save form="account" busy={busy} ready={ready}>{tr('Save the name')}</Save>
      <span className="st-number">{a.number}</span>
      <Line label={tr('Name')} look={a.label.length > 34 ? 'label wide' : 'label'} value={label} onChange={setLabel} />
      <span className="st-gap"></span>
      {first ? <><span className="pg-soft">{used.length === 1 ? tr('Used by the template') : tr`Used by ${used.length} templates`}</span>{[first, second].map((x) => (x ? <Link key={x.code} to="/settings/templates" state={{ code: x.code }}>{sayDb(x.label)}</Link> : null))}</> : a.postable ? null : <span className="pg-soft">{a.active ? tr('Written on its sub-accounts') : tr('Inactive')}</span>}
      <button type="button" className="st-o" disabled={busy} onClick={() => { run(ACTIVE, [() => rpc('core', 'account_update', { number: a.number, active: !a.active })]); }}>{a.active ? tr('Set inactive') : tr('Set active')}</button>
    </form>
  );
}

function Adding({ path, all, onDone }: { path: string; all: Account[]; onDone: (made: string | null) => void }) {
  const { busy, run } = useRun([]);
  const [number, setNumber] = useState(path);
  const [label, setLabel] = useState('');
  // C3.5: where it would go
  const above = all.filter((x) => number !== x.number && number.startsWith(x.number)).at(-1);
  const taken = all.some((x) => x.number === number);
  const ready = label.trim() !== '' && !taken && /^[1-8]\d{3,7}$/.test(number);
  return (
    <form id="account" className="st-card st-account" aria-label={tr('New account')} onSubmit={(e) => { e.preventDefault(); if (ready) run(ADD, [() => rpc('core', 'account_create', { number, label: label.trim() })], () => { onDone(number); }); }}>
      <Save form="account" busy={busy} ready={ready}>{tr('Add the account')}</Save>
      <Line label={tr('Number')} look="number" numeric autoFocus value={number} onChange={(v) => { setNumber(v.replace(/\D/g, '').slice(0, 8)); }} />
      <Line label={tr('Name')} look="label" value={label} onChange={setLabel} />
      <span className="st-gap"></span>
      <span className="pg-soft">{taken && number !== path ? tr('There is one by that number') : above ? tr`Under ${above.number} ${above.label}` : tr('Four digits or more')}</span>
      <button type="button" className="st-o" onClick={() => { onDone(null); }}>{tr('Cancel')}</button>
    </form>
  );
}
