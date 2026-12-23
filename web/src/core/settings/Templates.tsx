import { useState } from 'react';
import { rpc } from '../api/client';
import { Card, Check, Field, Form, Mark, useRun } from '../page/parts';
import { useCore, type Core, type TemplateLine } from './Company';
import { History } from './SettingsScreen';

type Template = Core['templates'][number];
type Typed = { key: number; side: string; source: string; account: string; param: string; prefix: string; kind: string; party: boolean };
const SIDES = [{ value: 'D', label: 'Debit' }, { value: 'C', label: 'Credit' }];
const KINDS = [{ value: 'ht', label: 'Before TVA' }, { value: 'tva', label: 'The TVA' }, { value: 'ttc', label: 'With TVA' }, { value: 'amount', label: 'One amount' }];
const SOURCES = [{ value: 'fixed', label: 'This account' }, { value: 'journal', label: "The journal's account" }, { value: 'param', label: 'Chosen each time under' }];
const PUBLISH = 'template-publish';
const RETIRE = 'template-retire';

// C6.13: the name forms give the account chosen, by its class; a line kept keeps its own
const paramOf = (prefix: string) => (prefix.startsWith('2') ? 'asset' : prefix.startsWith('6') ? 'expense' : prefix.startsWith('7') ? 'revenue' : 'account');
const typedOf = (l: TemplateLine, key: number): Typed => ({ key, side: l.side, source: l.account_source, account: l.account_no ?? '', param: l.account_param ?? '', prefix: l.allowed_prefix ?? '', kind: l.amount_kind, party: l.with_party });
const blank = (key: number, side: string): Typed => ({ key, side, source: 'fixed', account: '', param: '', prefix: '', kind: 'amount', party: false });
const where = (l: TemplateLine, journal: string) => (l.account_source === 'fixed' ? l.account_no : l.account_source === 'journal' ? `the account of ${journal}` : `an account under ${l.allowed_prefix ?? ''}`);
const whole = (l: Typed) => (l.source === 'fixed' ? /^\d{4,8}$/.test(l.account) : l.source === 'journal' || /^[1-8]\d{0,7}$/.test(l.prefix));

/** F1.15, C6.12 to C6.17: how each kind of entry is written; a change makes a new version, and drafts keep theirs. */
export function Templates() {
  const core = useCore();
  const [picked, setPicked] = useState<string | null>(null);
  const [writing, setWriting] = useState<'new' | 'version' | null>(null);
  const { busy, run, refused } = useRun([PUBLISH, RETIRE]);
  if (!core) return null;
  const t = core.templates.find((x) => x.code === picked);
  return (
    <div className="pg pg-two">
      <Card label="Templates" title="Templates" side={<button type="button" className="j-outv" onClick={() => { setPicked(null); setWriting('new'); }}>New template</button>}>
        <table className="pg-t"><thead><tr><th scope="col">Name</th><th scope="col">Journal</th><th scope="col">Version</th></tr></thead>
          <tbody>{core.templates.map((x) => (
            <tr key={x.code} className={x.code === picked ? 'on' : x.active ? undefined : 'off'}>
              <td><button type="button" className="pg-open" aria-pressed={x.code === picked} onClick={() => { setPicked(x.code); setWriting(null); }}>{x.label}</button>{x.active ? null : <> <Mark>Retired</Mark></>}<small className="pg-mono">{x.code}</small></td><td>{x.journal}</td><td>{x.version}</td></tr>
          ))}</tbody></table>
      </Card>
      <div className="pg-side">
        {writing ? <Editor key={`${writing}${picked ?? ''}`} t={writing === 'version' ? t ?? null : null} core={core} busy={busy} refused={refused(PUBLISH)} onCancel={() => { setWriting(null); }}
          onPublish={(x) => { run(PUBLISH, [() => rpc('core', 'template_publish', x)], () => { setPicked(x.code); setWriting(null); }); }} />
          : t ? (
            <Card label={t.label} title={t.label} side={<div className="pg-side-acts"><button type="button" className="j-out" onClick={() => { setWriting('version'); }}>{t.active ? 'Change it' : 'Bring it back'}</button>
              {t.active ? <button type="button" className="j-out" disabled={busy} onClick={() => { run(RETIRE, [() => rpc('core', 'template_retire', { code: t.code })]); }}>Retire</button> : null}</div>}>
              <table className="pg-t"><tbody>{t.lines.map((l, n) => <tr key={n}><td>{l.side === 'D' ? 'Debit' : 'Credit'}</td><td>{where(l, t.journal)}{l.with_party ? <small>with the party</small> : null}</td><td className="r">{KINDS.find((k) => k.value === l.amount_kind)?.label}</td></tr>)}</tbody></table>
              {(() => { const r = refused(RETIRE); return r ? <p className="refusal" role="alert">{r.sentence}<small>{r.code}</small></p> : null; })()}
            </Card>
          ) : <Card label="A template" title="Pick one"><p className="pg-soft">Its lines show here.</p></Card>}
        <History types={['template']} />
      </div>
    </div>
  );
}

function Editor({ t, core, busy, refused, onCancel, onPublish }: { t: Template | null; core: Core; busy: boolean; refused: ReturnType<ReturnType<typeof useRun>['refused']>; onCancel: () => void;
  onPublish: (x: { code: string; label: string; journal: string; lines: Record<string, unknown>[] }) => void }) {
  const [code, setCode] = useState(t?.code ?? '');
  const [label, setLabel] = useState(t?.label ?? '');
  const [journal, setJournal] = useState(t?.journal ?? 'OD');
  const [lines, setLines] = useState<Typed[]>(() => (t ? t.lines.map(typedOf) : [blank(0, 'D'), blank(1, 'C')]));
  const change = (key: number, more: Partial<Typed>) => { setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...more } : l))); };
  return (
    <Card label="Template" title={t ? `${t.label}, version ${t.version + 1}` : 'New template'}>
      <Form label="Template" submit="Publish" busy={busy} refused={refused} ready={/^[A-Z0-9_]{2,30}$/.test(code) && label.trim() !== '' && lines.length > 1 && lines.every(whole)} onCancel={onCancel}
        onSubmit={() => {
          onPublish({ code, label: label.trim(), journal, lines: lines.map((l) => ({ side: l.side, account_source: l.source, account_no: l.source === 'fixed' ? l.account : null, account_param: l.source === 'param' ? l.param || paramOf(l.prefix) : null,
            allowed_prefix: l.source === 'param' ? l.prefix : null, amount_kind: l.kind, with_party: l.party })) });
        }}>
        <Field label="Code" size="s" value={code} disabled={t !== null} hint={t ? undefined : 'Capitals, for good'} onChange={(v) => { setCode(v.trim().toUpperCase()); }} />
        <Field label="Name" size="w" value={label} onChange={setLabel} />
        <Field label="Journal" value={journal} options={core.journals.filter((j) => j.active && !j.system).map((j) => ({ value: j.code, label: `${j.code} ${j.label}` }))} onChange={setJournal} />
        {lines.map((l, n) => (
          <fieldset key={l.key} className="pg-line"><legend>{`Line ${n + 1}`}</legend>
            <Field label="Side" size="s" value={l.side} options={SIDES} onChange={(side) => { change(l.key, { side }); }} />
            <Field label="Amount" size="s" value={l.kind} options={KINDS} onChange={(kind) => { change(l.key, { kind }); }} />
            <Field label="Account" value={l.source} options={SOURCES} onChange={(source) => { change(l.key, { source }); }} />
            {l.source === 'fixed' ? <Field label="Number" size="s" numeric value={l.account} onChange={(v) => { change(l.key, { account: v.trim() }); }} /> : l.source === 'param' ? <Field label="Under" size="s" numeric value={l.prefix} placeholder="6" onChange={(v) => { change(l.key, { prefix: v.trim(), param: '' }); }} /> : null}
            <Check label="With the party" checked={l.party} onChange={(party) => { change(l.key, { party }); }} />
            {lines.length > 2 ? <button type="button" className="j-out" onClick={() => { setLines((ls) => ls.filter((x) => x.key !== l.key)); }}>Remove</button> : null}
          </fieldset>
        ))}
        <button type="button" className="j-out" onClick={() => { setLines((ls) => [...ls, blank(Math.max(...ls.map((x) => x.key)) + 1, 'C')]); }}>Add a line</button>
      </Form>
    </Card>
  );
}
