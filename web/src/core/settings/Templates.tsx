import { useState } from 'react';
import { useLocation } from 'react-router';
import { rpc } from '../api/client';
import { formatAmount, plural, type Amount } from '../format';
import { CrossIcon } from '../icons';
import { useRun } from '../page/parts';
import { useCore, type Core, type TemplateLine } from './core';
import { Line, Round, vars } from '../page/stage';
import { Bar, Changes, Save, useHeadline, Why } from './frame';
import { inWords, msg, sayDb, tr } from '../lang';

type Template = Core['templates'][number];
type Typed = { key: number; side: string; source: string; account: string; param: string; prefix: string; kind: string; party: boolean };
const KINDS = [{ value: 'ht', label: msg('Before TVA') }, { value: 'tva', label: msg('The TVA') }, { value: 'ttc', label: msg('With TVA') }, { value: 'amount', label: msg('One amount') }];
const SOURCES = [{ value: 'fixed', label: msg('This account') }, { value: 'journal', label: msg('The journal\'s account') }, { value: 'param', label: msg('Chosen each time') }];
const PUBLISH = 'template-publish';
const RETIRE = 'template-retire';
/** The example every template is drawn with: 1 000,00 and its TVA at 20 %, in cents. */
const PART: Record<string, number> = { ht: 100000, tva: 20000, ttc: 120000, amount: 120000 };
const say = (cents: number) => formatAmount(`${Math.trunc(cents / 100)}.00` as unknown as Amount);
export const sum = (lines: { side: string; kind: string }[], side: string) => lines.filter((l) => l.side === side).reduce((n, l) => n + (PART[l.kind] ?? 0), 0);

// C6.13: the name forms give the account chosen, by its class; a line kept keeps its own
const paramOf = (prefix: string) => (prefix.startsWith('2') ? 'asset' : prefix.startsWith('6') ? 'expense' : prefix.startsWith('7') ? 'revenue' : 'account');
const typedOf = (l: TemplateLine, key: number): Typed => ({ key, side: l.side, source: l.account_source, account: l.account_no ?? '', param: l.account_param ?? '', prefix: l.allowed_prefix ?? '', kind: l.amount_kind, party: l.with_party });
const blank = (key: number, side: string): Typed => ({ key, side, source: 'fixed', account: '', param: '', prefix: '', kind: 'amount', party: false });
const whole = (l: Typed) => (l.source === 'fixed' ? /^\d{4,8}$/.test(l.account) : l.source === 'journal' || /^[1-8]\d{0,7}$/.test(l.prefix));
const whose = (account: string) => (/^(34|442)/.test(account) ? tr('the customer') : /^4/.test(account) ? tr('the supplier') : tr('the party'));
/** What a block of the T is called. */
export function nameOf(l: TemplateLine, journal: Core['journals'][number] | undefined): string {
  const who = l.with_party ? `, ${whose(l.account_no ?? '')}` : '';
  if (l.account_source === 'param') return tr`${l.allowed_prefix ?? ''}…, chosen each time`;
  return l.account_source === 'journal' ? `${journal?.account_no ?? journal?.code ?? ''}, ${journal?.kind === 'cash' ? tr('the cash') : tr('the bank')}${who}` : `${l.account_no ?? ''}${who}`;
}

/** The two sides of the T, each block as tall as its share of 1 200,00. */
function Mini({ lines }: { lines: { side: string; kind: string }[] }) {
  const tall = Math.max(PART.ttc ?? 0, sum(lines, 'D'), sum(lines, 'C'));
  const side = (s: string) => <span>{lines.filter((l) => l.side === s).map((l, n) => <i key={n} className={`${s} ${l.kind}`} ref={vars({ '--h': `${((PART[l.kind] ?? 0) / tall) * 67.2}px` })}></i>)}</span>;
  return <span className="st-mini" aria-hidden="true">{side('D')}<i className="st-stem"></i>{side('C')}</span>;
}
const drawn = (t: Template) => t.lines.map((l) => ({ side: l.side, kind: l.amount_kind }));

/** F1.15, C6.12 to C6.17: how each kind of entry is written, as the T it makes; a change makes a new version, and drafts keep theirs. */
export function Templates() {
  const core = useCore();
  const asked = useLocation().state as { code?: string } | null;
  const [picked, setPicked] = useState<string | null>(asked?.code ?? null);
  const [writing, setWriting] = useState<'new' | 'version' | null>(null);
  const { busy, run, refused } = useRun([PUBLISH, RETIRE]);
  useHeadline(core ? tr`${plural(core.templates.length, 'way', 'ways')} to write an entry` : '');
  if (!core) return null;
  const ordered = [...core.templates].sort((a, b) => Number(b.active) - Number(a.active) || (ORDER.indexOf(a.code) + 1 || 99) - (ORDER.indexOf(b.code) + 1 || 99));
  const t = ordered.find((x) => x.code === picked) ?? ordered[0];
  const change = <Changes types={['template']} id={writing === 'new' ? null : t?.code ?? null} />;
  if (writing) return (
    <>
      {change}<Why refused={refused(PUBLISH)} />
      <Editor key={writing} t={writing === 'version' ? t ?? null : null} core={core} busy={busy} onCancel={() => { setWriting(null); }}
        onPublish={(x) => { run(PUBLISH, [() => rpc('core', 'template_publish', x)], () => { setPicked(x.code); setWriting(null); }); }} />
    </>
  );
  const journal = core.journals.find((j) => j.code === t?.journal);
  return (
    <div className="st-ts">
      <Bar><button type="button" className="st-v" onClick={() => { setWriting('new'); }}>{tr('New template')}</button></Bar>
      {change}<Why refused={refused(RETIRE)} />
      <section className="st-card st-grid" aria-label={tr('Templates')}>{ordered.map((x) => (
        <button key={x.code} type="button" className={x.active ? undefined : 'off'} aria-pressed={x === t} onClick={() => { setPicked(x.code); }}><Mini lines={drawn(x)} /><b>{sayDb(x.label)}</b><span>{x.active ? x.journal : tr('Retired')}</span></button>
      ))}</section>
      {t ? (
        <section className="st-card st-t" aria-label={sayDb(t.label)}>
          <div className="st-t-head"><h2>{sayDb(t.label)}</h2><span>{tr`Version ${t.version}`}</span></div>
          <Sums lines={drawn(t)} />
          <div className="st-t-sides"><span>{tr('Debit')}</span><span>{tr('Credit')}</span></div>
          <div className="st-t-body">{(['D', 'C'] as const).map((s) => (
            <div key={s} className={s}>{t.lines.filter((l) => l.side === s).map((l, n) => (
              <div key={n} className={`st-block ${l.amount_kind}`}><b>{nameOf(l, journal)}</b><span><small>{tr(KINDS.find((k) => k.value === l.amount_kind)?.label ?? '')}</small><em>{say(PART[l.amount_kind] ?? 0)}</em></span></div>
            ))}</div>
          ))}</div>
          <div className="st-t-acts"><button type="button" className="st-v" onClick={() => { setWriting('version'); }}>{t.active ? tr('Change it') : tr('Bring it back')}</button>
            {t.active ? <button type="button" className="st-o" disabled={busy} onClick={() => { run(RETIRE, [() => rpc('core', 'template_retire', { code: t.code })]); }}>{tr('Retire')}</button> : null}</div>
        </section>
      ) : null}
    </div>
  );
}
// as the work goes: bought, paid, sold, cashed, then the rest
const ORDER = ['PUR_EXP', 'PUR_ASSET', 'PUR_CASH', 'PUR_CREDIT', 'SUPP_PAY', 'SALE', 'SALE_CREDIT', 'CUST_PAY', 'CUST_PAY_CASH', 'CUST_ADVANCE', 'BANK_FEE', 'ADVANCE_APPLY', 'SUPP_PAY_CASH', 'TVA_PAY', 'TVA_NONDED'];

function Sums({ lines }: { lines: { side: string; kind: string }[] }) {
  const [d, c] = [sum(lines, 'D'), sum(lines, 'C')];
  return <div className="st-t-sums"><span>{say(d)}</span><Round even={d === c} look="m" /><span>{say(c)}</span></div>;
}

function Editor({ t, core, busy, onCancel, onPublish }: { t: Template | null; core: Core; busy: boolean; onCancel: () => void;
  onPublish: (x: { code: string; label: string; journal: string; lines: Record<string, unknown>[] }) => void }) {
  const [code, setCode] = useState(t?.code ?? '');
  const [label, setLabel] = useState(sayDb(t?.label ?? ''));
  const [journal, setJournal] = useState(t?.journal ?? 'OD');
  const [lines, setLines] = useState<Typed[]>(() => (t ? t.lines.map(typedOf) : [blank(0, 'D'), blank(1, 'C')]));
  const change = (key: number, more: Partial<Typed>) => { setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...more } : l))); };
  const ready = /^[A-Z0-9_]{2,30}$/.test(code) && label.trim() !== '' && lines.length > 1 && lines.every(whole);
  return (
    <form id="template" className="st-card st-write-t" aria-label={t ? sayDb(t.label) : tr('New template')} onSubmit={(e) => {
      e.preventDefault();
      if (ready && !busy) onPublish({ code, label: label.trim(), journal, lines: lines.map((l) => ({ side: l.side, account_source: l.source, account_no: l.source === 'fixed' ? l.account : null, account_param: l.source === 'param' ? l.param || paramOf(l.prefix) : null,
        allowed_prefix: l.source === 'param' ? l.prefix : null, amount_kind: l.kind, with_party: l.party })) });
    }}>
      <Bar><button type="button" className="st-o" onClick={onCancel}>{tr('Cancel')}</button></Bar>
      <Save form="template" busy={busy} ready={ready}>{t ? tr`Publish version ${t.version + 1}` : tr('Publish')}</Save>
      <div className="st-write-head">
        <Line label={tr('Name')} look="label" autoFocus value={label} onChange={setLabel} />
        <Line label={tr('Code, for good')} look="code" value={code} disabled={t !== null} placeholder="RENT" onChange={(v) => { setCode(v.replace(/[^a-z0-9_]/gi, '').toUpperCase()); }} />
        <Line label={tr('Journal')} look="journal" value={journal} options={core.journals.filter((j) => (j.active && !j.system) || j.code === journal).map((j) => ({ value: j.code, label: `${j.code} ${sayDb(j.label)}` }))} onChange={setJournal} />
        <Sums lines={lines} />
      </div>
      <div className="st-t-sides"><span>{tr('Debit')}</span><span>{tr('Credit')}</span></div>
      <div className="st-t-body wide">{(['D', 'C'] as const).map((s) => (
        <div key={s} className={s}>
          {lines.map((l, n) => (l.side === s ? (
            <fieldset key={l.key} className={`st-edit ${l.kind}`} aria-label={tr`Line ${n + 1}`}>
              <Line label={tr('Account')} look="source" value={l.source} options={inWords(SOURCES)} onChange={(source) => { change(l.key, { source }); }} />
              {l.source === 'fixed' ? <Line label={tr('Number')} look="no" numeric value={l.account} placeholder="6147" onChange={(v) => { change(l.key, { account: v.trim() }); }} /> : l.source === 'param' ? <Line label={tr('Under')} look="no" numeric value={l.prefix} placeholder="6" onChange={(v) => { change(l.key, { prefix: v.trim(), param: '' }); }} /> : <span className="st-line no"></span>}
              <Line label={tr('Amount')} look="kind" value={l.kind} options={inWords(KINDS)} onChange={(kind) => { change(l.key, { kind }); }} />
              <label className="st-tie"><input type="checkbox" checked={l.party} onChange={(e) => { change(l.key, { party: e.target.checked }); }} />{tr('With the party')}</label>
              {lines.length > 2 ? <button type="button" className="pg-x" aria-label={tr`Remove line ${n + 1}`} onClick={() => { setLines((ls) => ls.filter((x) => x.key !== l.key)); }}><CrossIcon /></button> : <span></span>}
            </fieldset>
          ) : null))}
          <button type="button" className="st-add" onClick={() => { setLines((ls) => [...ls, blank(Math.max(...ls.map((x) => x.key)) + 1, s)]); }}>{s === 'D' ? tr('One more debit') : tr('One more credit')}</button>
        </div>
      ))}</div>
    </form>
  );
}
