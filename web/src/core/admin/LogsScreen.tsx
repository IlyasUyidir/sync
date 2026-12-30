import { useState } from 'react';
import { useRpc } from '../api/useRpc';
import { formatDate } from '../format';
import { Header, Pair } from '../header/Header';
import { EqualsIcon, NotEqualsIcon } from '../icons';
import { dateArg } from '../journal/JournalList';
import { Field } from '../page/parts';
import { Pop } from '../page/Pop';
import { Line as Write, Round, vars } from '../page/stage';
import { useFilters, useLog } from '../page/useLog';
import { headline, nights, weight, type Nights, type Run } from './nights';
import { clock, words } from './words';
import { Refusal } from '../Pages';
import '../page/stage.css';
import './admin.css';
import { msg, tr } from '../lang';

type Line = {
  id: number | string; at: string; source: string; level: string; message: string; http_method: string | null; http_path: string | null; http_status: number | null; duration_ms: number | null;
  user: string | null; ip: string | null; sqlstate: string | null; db_role: string | null;
};
type Page = { rows: Line[]; next: string | null };
const LEVELS = ['debug', 'info', 'warn', 'error', 'fatal'];
const SOURCES: Record<string, string> = { caddy: 'web', postgres: 'database', jobs: 'jobs' };
const TABS = [{ key: 'all', name: msg('All'), filters: {} }, { key: 'errors', name: msg('Errors'), filters: { errors: true } }, { key: 'web', name: msg('Web'), filters: { source: 'caddy' } }, { key: 'database', name: msg('Database'), filters: { source: 'postgres' } }, { key: 'jobs', name: msg('Jobs'), filters: { source: 'jobs' } }];

/** F1.21, F1.22: the nights of the jobs, and what the services wrote, read only. */
export function LogsScreen() {
  const [tab, setTab] = useState('all');
  const [asks, setAsks] = useState(false);
  const { typed, set, filters } = useFilters({ level: '', text: '', from: '', to: '' });
  const own = TABS.find((t) => t.key === tab)?.filters ?? {};
  const { rows, more, fetching, refused } = useLog<Line, Page>('tech_page', { ...filters, ...own });
  const now = useRpc<Nights>('core', 'job_nights');
  const [last, setLast] = useState(now);
  if (now && now !== last) setLast(now);
  const n = now ?? last;
  const narrowed = typed.level !== '' || typed.from !== '' || typed.to !== '';
  const test = n?.runs.filter((r) => r.job === 'restore_test').at(-1);
  const copy = n?.runs.filter((r) => r.job === 'backup' && r.size !== null && (!test || r.day <= test.day)).at(-1);
  return (
    <>
      <Header title={tr('Technical logs')} headline={n ? headline(n) : ''} figures={copy ? (
        <div className="ad-pair"><Pair left={{ value: weight(copy.size), label: tr('Copied') }} right={{ value: test?.status === 'ok' ? weight(copy.size) : tr('Not yet'), label: tr('Brought back') }}
          mark={test ? <span className={test.status === 'failed' ? 'pair-mark differs' : 'pair-mark'} aria-hidden="true">{test.status === 'failed' ? <NotEqualsIcon size={20} /> : <EqualsIcon size={20} stroke="2.4" />}</span> : <span className="pair-mark ad-asks" aria-hidden="true">?</span>} /></div>
      ) : undefined} />
      <div className="st-bar">
        <div className="st-tabs" role="group" aria-label={tr('Which lines')}>{TABS.map((t) => <button key={t.key} type="button" aria-pressed={tab === t.key} onClick={() => { setTab(t.key); }}>{t.key === 'errors' && n?.errors ? tr`Errors ${n.errors}` : tr(t.name)}</button>)}</div>
        <div className="st-acts ad-tools">
          <div className="ad-text"><Write label={tr('Text')} hidden placeholder={tr('Text')} value={typed.text} onChange={(text) => { set({ text }); }} /></div>
          <button type="button" className="st-o" data-pops aria-pressed={narrowed} onClick={() => { setAsks(!asks); }}>{tr('When')}</button>
          {asks ? (
            <Pop label={tr('When')} className="ad-ask" title={tr('When, and how serious')} onClose={() => { setAsks(false); }}>
              <div className="pg-fields">
                <Field label={tr('From')} size="s" placeholder={tr('dd/mm/yyyy')} value={typed.from} invalid={dateArg(typed.from) === undefined} onChange={(from) => { set({ from }); }} />
                <Field label={tr('To')} size="s" placeholder={tr('dd/mm/yyyy')} value={typed.to} invalid={dateArg(typed.to) === undefined} onChange={(to) => { set({ to }); }} />
                <Field label={tr('Level')} size="s" value={typed.level} options={[{ value: '', label: tr('Every level') }, ...LEVELS.map((value) => ({ value, label: words(value) }))]} onChange={(level) => { set({ level }); }} />
              </div>
              {narrowed ? <div className="pg-acts"><button type="button" className="j-out" onClick={() => { set({ level: '', from: '', to: '' }); }}>{tr('Clear')}</button></div> : null}
            </Pop>
          ) : null}
        </div>
      </div>
      {n ? <Fortnight n={n} /> : null}
      <section className="st-card ad-lines" aria-label={tr('Technical logs')} aria-busy={fetching}>
        {rows.map((l) => <Written key={l.id} l={l} />)}
        {rows.length === 0 && !fetching ? <p className="pg-soft">{Object.keys({ ...filters, ...own }).length ? tr('Nothing matches.') : tr('Nothing written yet: the logs come in with the background jobs.')}</p> : null}
        {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
        {more ? <div className="pg-more"><button type="button" className="st-o" onClick={more}>{tr('Show older ones')}</button></div> : null}
      </section>
    </>
  );
}

const told = (r: Run) => tr`${r.status === 'ok' ? tr('Done') : r.status === 'running' ? tr('Running') : r.error ?? tr('Failed')}, ${formatDate(r.day)} at ${clock(r.at).time}`;

function Fortnight({ n }: { n: Nights }) {
  const d = nights(n);
  return (
    <section className="st-card ad-nights" aria-label={tr('The last 14 nights')}>
      <div className="ad-job"><b>{tr('Backup')}</b><span>{tr('01:30, every night')}</span></div>
      <div className="ad-fort bars">{d.nights.map((x) => (x.backup ? <span key={x.day} className={`ad-bar ${x.backup.status}`} title={told(x.backup)} ref={vars({ '--h': `${x.backup.status === 'ok' ? d.tall(x.backup) : 88}px` })}>{x.backup.status === 'failed' ? <NotEqualsIcon size={22} /> : x.backup.size === null ? '' : weight(x.backup.size, false)}</span> : <span key={x.day} className="ad-bar none"></span>))}</div>
      <div className="ad-job"><b>{tr('Entries check')}</b><span>{tr('02:00, every night')}</span></div>
      <div className="ad-fort">{d.nights.map((x) => <span key={x.day} title={x.integrity ? told(x.integrity) : undefined}>{x.integrity && x.integrity.status !== 'running' ? <Round even={x.integrity.status === 'ok'} /> : <i className="ad-no"></i>}</span>)}</div>
      <div className="ad-job"><b>{tr('Restore test')}</b><span>{tr('01:30, every Sunday')}</span></div>
      <div className="ad-fort">{d.spans.length ? d.spans.map((s) => (
        <span key={s.run.day} className={`ad-span ${s.run.status}`} title={told(s.run)} ref={vars({ '--from': String(s.from + 1), '--days': String(s.days) })}>
          {s.days > 3 ? <b>{tr('Copied')}</b> : null}<Round even={s.run.status !== 'failed'} look="s" />{s.days > 3 ? <b>{s.run.status === 'failed' ? tr('Not brought back') : tr('Brought back')}</b> : null}</span>
      )) : <span className="ad-span none" ref={vars({ '--from': '1', '--days': '14' })}>{tr('Not tested yet')}</span>}</div>
      <span></span>
      <div className="ad-fort days">{d.nights.map((x) => <span key={x.day} className={x.day === n.today ? 'now' : undefined}>{x.label}</span>)}</div>
    </section>
  );
}

/** A line of the logs; opened, all it says. */
function Written({ l }: { l: Line }) {
  const [open, setOpen] = useState(false);
  const { day, time, today } = clock(l.at);
  const bad = l.level !== 'info' && l.level !== 'debug';
  const what = l.http_method ? `${l.http_method} ${l.http_path ?? ''}` : l.message;
  return (
    <div className={bad ? 'ad-line bad' : 'ad-line'}>
      <button type="button" aria-expanded={open} onClick={() => { setOpen(!open); }}>
        <time data-mask>{`${time}:${SECOND.format(new Date(l.at)).padStart(2, '0')}`}</time><b>{tr(SOURCES[l.source] ?? l.source)}</b><span className="what">{what}</span><span>{l.http_status ?? l.sqlstate}</span><span className="ms">{l.duration_ms === null ? '' : `${l.duration_ms} ms`}</span>
        <span className="who">{today ? l.user ?? l.db_role : day.slice(0, 5)}</span>
      </button>
      {open ? <dl>{([[tr('Said'), l.message], [tr('Level'), words(l.level)], [tr('When'), tr`${day} at ${time}`], [tr('Who'), l.user ?? l.db_role], [tr('Address'), l.ip], [tr('Code'), l.sqlstate]] as const).map(([k, v]) => (v ? <div key={k}><dt>{k}</dt><dd>{v}</dd></div> : null))}</dl> : null}
    </div>
  );
}
const SECOND = new Intl.DateTimeFormat('en-GB', { second: '2-digit' });
