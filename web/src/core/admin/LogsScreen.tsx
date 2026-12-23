import { formatStamp } from '../format';
import { Header } from '../header/Header';
import { dateArg } from '../journal/JournalList';
import { Card, Field, Mark } from '../page/parts';
import { useFilters, useLog } from '../page/useLog';
import { words } from './words';

type Line = {
  id: number | string; at: string; source: string; level: string; message: string; http_method: string | null; http_path: string | null; http_status: number | null; duration_ms: number | null;
  user: string | null; ip: string | null; sqlstate: string | null; db_role: string | null;
};
type Job = { job: string; status: 'running' | 'ok' | 'failed'; started_at: string; finished_at: string | null; last_ok_at: string | null };
type Page = { rows: Line[]; next: string | null; jobs: Job[] };

// F1.22, and what each says when it never ran
const JOBS: [string, string][] = [['backup', 'Backup'], ['restore_test', 'Restore test'], ['integrity', 'Integrity check']];
const LEVELS = ['debug', 'info', 'warn', 'error', 'fatal'];

/** F1.21, F1.22: what the services wrote, read only, and the last run of each job. */
export function LogsScreen() {
  const { typed, set, filters } = useFilters({ source: '', level: '', text: '', from: '', to: '' });
  const { page, rows, more, fetching } = useLog<Line, Page>('tech_page', filters);
  return (
    <>
      <Header title="Technical logs" headline="" />
      <div className="pg pg-jobs">{JOBS.map(([key, name]) => {
        const j = page?.jobs.find((x) => x.job === key);
        return (
          <Card key={key} label={name} title={name} tight side={j ? <Mark tone={j.status === 'failed' ? 'warn' : j.status === 'ok' ? 'good' : 'plain'}>{j.status === 'ok' ? 'OK' : words(j.status)}</Mark> : <Mark>Not run yet</Mark>}>
            <p className="pg-soft">{j ? <>{j.finished_at ? 'Ended ' : 'Started '}<span data-mask>{formatStamp(j.finished_at ?? j.started_at)}</span></> : 'No run recorded.'}</p>
            {j?.status === 'failed' ? <p>{j.last_ok_at ? <>Last one that worked: <span data-mask>{formatStamp(j.last_ok_at)}</span></> : 'It never worked yet.'}</p> : null}
          </Card>
        );
      })}</div>
      <div className="pg-bar">
        <Field label="Source" size="s" value={typed.source} placeholder="caddy" onChange={(source) => { set({ source }); }} />
        <Field label="Level" size="s" value={typed.level} options={[{ value: '', label: 'Every level' }, ...LEVELS.map((value) => ({ value, label: words(value) }))]} onChange={(level) => { set({ level }); }} />
        <Field label="Text" type="search" value={typed.text} onChange={(text) => { set({ text }); }} />
        <Field label="From" size="s" placeholder="dd/mm/yyyy" value={typed.from} invalid={dateArg(typed.from) === undefined} onChange={(from) => { set({ from }); }} />
        <Field label="To" size="s" placeholder="dd/mm/yyyy" value={typed.to} invalid={dateArg(typed.to) === undefined} onChange={(to) => { set({ to }); }} />
      </div>
      <div className="pg">
        <Card label="Technical logs">
          <div className="pg-scroll"><table className="pg-t" aria-busy={fetching}>
            <thead><tr><th scope="col">Time</th><th scope="col">Source</th><th scope="col">Message</th><th scope="col">Who</th></tr></thead>
            <tbody>{rows.map((l) => (
              <tr key={l.id}><td className="nw"><span data-mask>{formatStamp(l.at)}</span></td><td>{l.source} {l.level === 'info' || l.level === 'debug' ? null : <Mark tone="warn">{words(l.level)}</Mark>}</td>
                <td>{l.message}<small className="pg-mono">{[l.http_method, l.http_path, l.http_status, l.duration_ms === null ? null : `${l.duration_ms} ms`, l.sqlstate].filter((x) => x !== null).join(' ')}</small></td>
                <td>{l.user ?? l.db_role}<small className="pg-mono">{l.ip}</small></td></tr>
            ))}</tbody>
          </table></div>
          {rows.length === 0 && !fetching ? <p className="pg-soft">{Object.keys(filters).length ? 'Nothing matches.' : 'Nothing written yet: the logs come in with the background jobs.'}</p> : null}
          {more ? <div className="pg-more"><button type="button" className="j-out" onClick={more}>Show older ones</button></div> : null}
        </Card>
      </div>
    </>
  );
}
