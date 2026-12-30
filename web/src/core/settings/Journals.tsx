import { useState } from 'react';
import { rpc } from '../api/client';
import { formatDate, plural } from '../format';
import { useRun } from '../page/parts';
import { useCore, useUse, type Core, type Use } from './core';
import { Line, vars } from '../page/stage';
import { Changes, Save, useHeadline, Why } from './frame';
import { inWords, msg, sayDb, tr } from '../lang';

type Journal = Core['journals'][number] & { entries: number; last: Use['journals'][number] | null };
const KINDS = [{ value: 'general', label: msg('General') }, { value: 'purchases', label: msg('Purchases') }, { value: 'sales', label: msg('Sales') }, { value: 'bank', label: msg('Bank') }, { value: 'cash', label: msg('Cash') }];
const ADD = 'journal-add';
const SAVE = 'journal-save';
const [THIN, WIDE, SHELF, PLUS] = [60, 174, 729, 70];

/** The books on the shelf: as thick as what each holds, the thickest first, thinner all together when there are many. */
export function shelf(journals: { code: string; entries: number }[]): { code: string; width: number }[] {
  const most = Math.max(1, ...journals.map((j) => j.entries));
  const room = SHELF - PLUS - journals.length * (THIN + 6);
  const extra = journals.map((j) => ((WIDE - THIN) * j.entries) / most);
  const fits = Math.max(0, Math.min(1, room / Math.max(1, extra.reduce((a, b) => a + b, 0))));
  return journals.map((j, n) => ({ code: j.code, width: Math.round(THIN + (extra[n] ?? 0) * fits) })).sort((a, b) => b.width - a.width);
}

/** F1.15, C5.9, C5.10: the journals, as the books they are; a code never changes. */
export function Journals() {
  const core = useCore();
  const use = useUse();
  const journals: Journal[] = core && use ? core.journals.map((j) => { const last = use.journals.find((u) => u.code === j.code) ?? null; return { ...j, last, entries: last?.entries ?? 0 }; }) : [];
  const books = shelf(journals);
  const [picked, setPicked] = useState<string | null>(null);
  const { refused } = useRun([ADD, SAVE]);
  useHeadline(journals.length ? tr`${plural(journals.reduce((n, j) => n + j.entries, 0), 'entry', 'entries')} in ${plural(journals.length, 'journal', 'journals')}` : '');
  if (!core || !use) return null;
  const at = picked ?? books[0]?.code ?? 'new';
  const j = journals.find((x) => x.code === at);
  return (
    <div className="st-shelf">
      <Changes types={['journal']} />
      <Why refused={refused(ADD) ?? refused(SAVE)} />
      <section className="st-card st-books" aria-label={tr('Journals')}>
        <div className="st-row-books">
          {books.map((b) => {
            const x = journals.find((y) => y.code === b.code);
            return x ? (
              <button key={x.code} type="button" className={`st-book ${x.kind}${b.width < 100 ? ' slim' : ''}${x.active ? '' : ' off'}`} aria-pressed={x.code === at} ref={vars({ '--w': `${b.width}px` })} onClick={() => { setPicked(x.code); }}>
                <span className="st-spine-code">{x.code}</span><span className="st-spine-name">{x.active ? sayDb(x.label) : tr('Inactive')}</span><span className="st-spine-n">{x.entries}</span>
              </button>
            ) : null;
          })}
          <button type="button" className="st-book plus" aria-label={tr('New journal')} aria-pressed={at === 'new'} onClick={() => { setPicked('new'); }}>+</button>
        </div>
      </section>
      {j ? <One key={j.code} j={j} /> : <Adding onDone={setPicked} />}
    </div>
  );
}

// what is refused is said by the shelf, which stays
function One({ j }: { j: Journal }) {
  const { busy, run } = useRun([]);
  // a name Sync gave is shown, and typed over, in the language of the screens
  const name = sayDb(j.label);
  const [label, setLabel] = useState(name);
  // C4.13: a name left as it was read takes the one a colleague gave it since
  const [read, setRead] = useState(name);
  if (name !== read) { setRead(name); if (label === read) setLabel(name); }
  const ready = label.trim() !== '' && label.trim() !== name && !j.system;
  return (
    <form id="journal" className="st-card st-journal" aria-label={j.code} onSubmit={(e) => { e.preventDefault(); if (ready) run(SAVE, [() => rpc('core', 'journal_update', { code: j.code, label: label.trim(), active: j.active })]); }}>
      <Save form="journal" busy={busy} ready={ready}>{tr('Save the name')}</Save>
      <h2 className={j.code.length > 3 ? 'long' : undefined}>{j.code}</h2>
      <Line label={tr('Name')} look="label" value={label} disabled={j.system} onChange={setLabel} />
      <dl>
        <div><dt>{tr('Kind')}</dt><dd>{j.system ? tr('Opening, by Sync') : tr(KINDS.find((k) => k.value === j.kind)?.label ?? '')}</dd></div>
        {j.account_no ? <div><dt>{tr('Account')}</dt><dd>{j.account_no}</dd></div> : null}
        <div><dt>{tr('Entries')}</dt><dd>{j.entries}</dd></div>
        {j.last ? <div><dt>{tr('Last one')}</dt><dd>{`${j.last.last_ref}, ${formatDate(j.last.last_on).slice(0, 5)}`}</dd></div> : null}
      </dl>
      <span className="st-gap"></span>
      {j.system ? null : <button type="button" className="st-o" disabled={busy} onClick={() => { run(SAVE, [() => rpc('core', 'journal_update', { code: j.code, label: j.label, active: !j.active })]); }}>{j.active ? tr('Set inactive') : tr('Set active')}</button>}
    </form>
  );
}

function Adding({ onDone }: { onDone: (code: string) => void }) {
  const { busy, run } = useRun([]);
  const [t, setT] = useState({ code: '', label: '', kind: 'general', account: '' });
  const money = t.kind === 'bank' || t.kind === 'cash';
  const ready = t.label.trim() !== '' && /^[A-Z]{2,4}$/.test(t.code) && (!money || /^5\d{3,7}$/.test(t.account));
  return (
    <form id="journal" className="st-card st-journal" aria-label={tr('New journal')} onSubmit={(e) => {
      e.preventDefault();
      if (ready) run(ADD, [() => rpc('core', 'journal_create', { code: t.code, label: t.label.trim(), kind: t.kind, account_no: money ? t.account : null })], () => { onDone(t.code); });
    }}>
      <Save form="journal" busy={busy} ready={ready}>{tr('Add the journal')}</Save>
      <Line label={tr('Code, for good')} look="code" autoFocus placeholder="AB" value={t.code} hint="2 to 4 letters" onChange={(v) => { setT({ ...t, code: v.replace(/[^a-z]/gi, '').toUpperCase().slice(0, 4) }); }} />
      <Line label={tr('Name')} look="label" value={t.label} onChange={(label) => { setT({ ...t, label }); }} />
      <Line label={tr('Kind')} value={t.kind} options={inWords(KINDS)} onChange={(kind) => { setT({ ...t, kind }); }} />
      {money ? <Line label={tr('Its account')} numeric value={t.account} placeholder={t.kind === 'bank' ? '5141…' : '5161…'} onChange={(account) => { setT({ ...t, account: account.trim() }); }} /> : null}
    </form>
  );
}
