import { useState } from 'react';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { formatAmount, plural } from '../../core/format';
import { Check, Field, Form, rebased, useRun } from '../../core/page/parts';
import { Pop } from '../../core/page/Pop';
import { useCore, useKept, type Core } from '../../core/settings/core';
import { Line, Round, vars } from '../../core/page/stage';
import { Bar, Changes, Save, useHeadline, Why } from '../../core/settings/frame';
import { columns, sample, type Profile, type Read } from './reading';
import { inWords, msg, sayDb, tr } from '../../core/lang';

type Account = { account_no: string; journal_code: string; bank_name: string; rib: string; active: boolean };
type Rule = { id: number; pattern: string; template_code: string; account_no: string | null; priority: number; active: boolean; template: string | null };
/** F5.49: bank.settings(). */
type Settings = { accounts: Account[]; profiles: Profile[]; rules: Rule[]; journals: { code: string; label: string; account_no: string }[]; templates: { code: string; label: string }[] };

const ACCOUNT = 'bank-account';
const PROFILE = 'bank-profile';
const RULE = 'bank-rule';
/** 011 780 5141000000000000 53 */
const spaced = (rib: string) => rib.replace(/^(\d{3})(\d{3})(\d{16})(\d{2})$/, '$1 $2 $3 $4');
/** F5.37: what a colleague saved since this form opened stays, but for the fields typed here: the settings are read again before they are sent. */
async function overNow<R, T extends object>(t: T, r: R | null, typedOf: (r: R) => T, find: (s: Settings) => R | undefined): Promise<T> {
  if (r === null) return t;
  const now = find(await rpc<Settings>('bank', 'settings'));
  return now === undefined ? t : rebased(t, typedOf(r), typedOf(now));
}
const accountOf = (a: Account) => ({ journal: a.journal_code, bank: a.bank_name, rib: spaced(a.rib), active: a.active });
const ruleOf = (r: Rule) => ({ pattern: r.pattern, template: r.template_code, account: r.account_no ?? '', priority: String(r.priority), active: r.active });
const digits = (s: string) => s.replace(/\s/g, '');

/** F1.15, F5.1 to F5.4, F5.22: an account at the bank as its RIB, how its file is read, and what a line is by the words in it. */
export function BankSettings() {
  const s = useKept(useRpc<Settings>('bank', 'settings'));
  const lines = useKept(useRpc<Read[]>('bank', 'settings_lines'));
  const [no, setNo] = useState<string | null>(null);
  const [writing, setWriting] = useState<'new' | 'change' | null>(null);
  const [file, setFile] = useState<{ id: number | null } | null>(null);
  const [shown, setShown] = useState<number | null>(null);
  useHeadline(s ? `${plural(s.accounts.length, 'account', 'accounts')}, ${s.profiles.length ? plural(s.profiles.length, 'file', 'files') : tr('no file yet')}, ${s.rules.length ? plural(s.rules.length, 'rule', 'rules') : tr('no rule yet')}` : '');
  if (!s || !lines) return null;
  const account = s.accounts.find((a) => a.account_no === no) ?? s.accounts.find((a) => a.active) ?? s.accounts[0] ?? null;
  const profiles = s.profiles.filter((p) => p.account_no === account?.account_no);
  const profile = profiles.find((p) => p.id === shown) ?? profiles.at(-1) ?? null;
  const mine = lines.filter((l) => l.account_no === account?.account_no);
  return (
    <div className="st-bank">
      {writing ? null : (
        <Bar>
          <button type="button" className="st-o" data-pops disabled={!account} onClick={() => { setFile({ id: null }); }}>{tr('New file format')}</button>
          <button type="button" className="st-v" onClick={() => { setWriting('new'); }}>{tr('New bank account')}</button>
        </Bar>
      )}
      <Changes types={['bank_account', 'bank_import_profile', 'bank_rule']} />
      {writing || !account ? <AccountForm key={writing ?? 'new'} a={writing === 'change' ? account : null} s={s} onDone={(made) => { setWriting(null); if (made) setNo(made); }} /> : (
        <section className="st-card st-rib" aria-label={account.bank_name}>
          <div className="st-rib-head">
            <div className="st-banks">{s.accounts.length > 1 ? s.accounts.map((a) => <button key={a.account_no} type="button" aria-pressed={a === account} className={a.active ? undefined : 'off'} onClick={() => { setNo(a.account_no); setShown(null); }}>{a.bank_name}</button>) : <h2>{account.bank_name}</h2>}{account.active ? null : <span>{tr('Inactive')}</span>}</div>
            <p>{tr('Journal ')}<b>{account.journal_code}</b>{tr(' Account ')}<b>{account.account_no}</b></p>
          </div>
          <button type="button" className="st-rib-no" aria-label={tr`Change ${account.bank_name}, RIB ${spaced(account.rib)}`} title={tr('Change it')} onClick={() => { setWriting('change'); }}>{parts(account.rib).map(([name, digits]) => <span key={name} className={name === 'Account' ? 'long' : undefined}><b>{digits}</b><small>{name}</small></span>)}</button>
        </section>
      )}
      <div className="st-stand">
        <section className="st-card st-file" aria-label={tr('Statement file')}>
          <div className="st-file-head"><h2>{tr('Their file')}</h2>{profiles.length > 1 ? profiles.map((p) => <button key={p.id} type="button" aria-pressed={p === profile} onClick={() => { setShown(p.id); }}>{p.name}</button>) : null}</div>
          {profile ? <Reading p={profile} lines={sample(mine)} onChange={() => { setFile({ id: profile.id }); }} /> : <button type="button" className="st-new" data-pops disabled={!account} onClick={() => { setFile({ id: null }); }}>{account ? tr`How ${account.bank_name} writes its CSV file` : tr('A bank account first')}</button>}
        </section>
        {file ? <ProfileCard key={file.id ?? 'new'} p={s.profiles.find((p) => p.id === file.id) ?? null} on={account?.account_no ?? ''} s={s} onDone={(id) => { setFile(null); if (id !== undefined) setShown(id); }} /> : null}
      </div>
      <Rules s={s} lines={mine} />
    </div>
  );
}

/** The four parts of a RIB, as they are read. */
const parts = (rib: string): [string, string][] => [[tr('Bank'), rib.slice(0, 3)], [tr('City'), rib.slice(3, 6)], [tr('Account'), rib.slice(6, 22).replace(/(\d{4})(?=\d)/g, '$1 ')], [tr('Key'), rib.slice(22)]];

/** Each column of the file, and what Sync reads in it. */
function Reading({ p, lines, onChange }: { p: Profile; lines: Read[]; onChange: () => void }) {
  const cols = columns(p);
  const [first] = lines;
  return (
    <>
      <div className="st-cols" ref={vars({ '--cols': cols.map((c) => `${c.width}fr`).join(' ') })}>{cols.map((c) => (
        <div key={c.name}>
          {p.header_rows > 0 ? <span className="st-cell head">{c.head}</span> : null}
          {[0, 1, 2].map((n) => { const l = lines[n]; return <span key={n} className="st-cell">{l ? c.raw(l) : ''}</span>; })}
          <span className="st-link"><Round even look="b" /></span>
          <span className="st-read"><small>{c.name}</small><b>{first ? c.read(first) : '\u00a0'}</b></span>
        </div>
      ))}</div>
      <div className="st-chips">{[tr(DELIMITERS.find((d) => d.value === p.delimiter)?.label ?? p.delimiter), p.date_format, `12${p.decimal_sep}50`, p.encoding === 'utf-8' ? 'UTF-8' : 'Windows', p.header_rows === 0 ? tr('No title row') : plural(p.header_rows, 'title row', 'title rows')].map((x) => (
        <button key={x} type="button" data-pops title={tr('Change the format')} onClick={onChange}>{x}</button>
      ))}</div>
    </>
  );
}
const DELIMITERS = [{ value: ';', label: msg('Semicolon ;') }, { value: ',', label: msg('Comma ,') }, { value: '\t', label: msg('Tab') }];

function AccountForm({ a, s, onDone }: { a: Account | null; s: Settings; onDone: (made: string | null) => void }) {
  const { busy, run, refused } = useRun([ACCOUNT]);
  // F5.1: one bank account a journal
  const free = s.journals.filter((j) => j.code === a?.journal_code || !s.accounts.some((x) => x.journal_code === j.code));
  const [t, setT] = useState(() => (a ? accountOf(a) : { journal: free[0]?.code ?? '', bank: '', rib: '', active: true }));
  const [was] = useState(a);
  const journal = s.journals.find((j) => j.code === t.journal);
  const rib = digits(t.rib);
  const wrong = rib !== '' && !/^\d{24}$/.test(rib);
  const ready = journal !== undefined && t.bank.trim() !== '' && /^\d{24}$/.test(rib);
  const none = a === null && free.length === 0;
  return (
    <form id="bank-account" className="st-card st-rib" aria-label={a ? a.bank_name : tr('New bank account')} onSubmit={(e) => {
      e.preventDefault();
      const no = a?.account_no ?? journal?.account_no ?? null;
      if (ready) run(ACCOUNT, [async () => {
        const x = await overNow(t, was, accountOf, (y) => y.accounts.find((z) => z.account_no === was?.account_no));
        await rpc('bank', 'account_set', { account_no: no, journal_code: x.journal, bank_name: x.bank.trim(), rib: digits(x.rib), active: x.active });
      }], () => { onDone(no); });
    }}>
      {a || s.accounts.length ? <Bar><button type="button" className="st-o" onClick={() => { onDone(null); }}>{tr('Cancel')}</button></Bar> : null}
      {none ? <p>{tr('Each bank account has its own journal: add one of the kind Bank in Journals first.')}</p> : (
        <>
          <Save form="bank-account" busy={busy} ready={ready}>{a ? tr('Save') : tr('Add the account')}</Save>
          <Why refused={refused(ACCOUNT)} />
          <div className="st-rib-head">
            <Line label={tr('Bank')} look="label" autoFocus value={t.bank} onChange={(bank) => { setT({ ...t, bank }); }} />
            <Line label={tr('Journal')} look="journal" value={t.journal} options={free.map((j) => ({ value: j.code, label: `${j.code} ${sayDb(j.label)}, ${j.account_no}` }))} onChange={(v) => { setT({ ...t, journal: v }); }} />
            {a ? <label className="st-tie"><input type="checkbox" checked={t.active} onChange={(e) => { setT({ ...t, active: e.target.checked }); }} />{tr('Active')}</label> : null}
          </div>
          <Line label="RIB" look="rib" numeric value={t.rib} invalid={wrong} placeholder="011 780 0000000000000000 00" hint={rib === '' ? '24 digits' : tr`${rib.length} of 24 digits`} onChange={(v) => { setT({ ...t, rib: v }); }} />
        </>
      )}
    </form>
  );
}

const COLUMNS = [['col_date', msg('Date')], ['col_label', msg('Label')], ['col_ref', msg('Reference')], ['col_amount', msg('Amount')], ['col_debit', msg('Debit')], ['col_credit', msg('Credit')]] as const;

function ProfileCard({ p, on, s, onDone }: { p: Profile | null; on: string; s: Settings; onDone: (id?: number) => void }) {
  const { busy, run, refused } = useRun([PROFILE]);
  const [t, setT] = useState(() => ({
    account_no: p?.account_no ?? on, name: p?.name ?? '', delimiter: p?.delimiter ?? ';', encoding: p?.encoding ?? 'utf-8', date_format: p?.date_format ?? 'dd/mm/yyyy', decimal_sep: p?.decimal_sep ?? ',',
    header_rows: String(p?.header_rows ?? 1), two: p?.col_debit != null, ...Object.fromEntries(COLUMNS.map(([k], n) => [k, p ? String(p[k] ?? '') : n < 2 ? String(n + 1) : k === 'col_amount' ? '3' : ''])) as Record<(typeof COLUMNS)[number][0], string>,
  }));
  const [was] = useState(p);
  const set = (more: Partial<typeof t>) => { setT((x) => ({ ...x, ...more })); };
  const used = COLUMNS.filter(([k]) => (t.two ? k !== 'col_amount' : k !== 'col_debit' && k !== 'col_credit'));
  const ok = used.every(([k]) => (k === 'col_ref' && t[k] === '') || /^[1-9]\d?$/.test(t[k])) && /^\d$/.test(t.header_rows);
  return (
    <Pop label={tr('File format')} className="st-over-file" title={p ? p.name : tr('New file format')} onClose={() => { onDone(); }}>
      <Form label={tr('File format')} submit={tr('Save')} busy={busy} refused={refused(PROFILE)} ready={ok && t.name.trim() !== ''}
        onSubmit={() => {
          const typed: Record<string, unknown> = { account_no: t.account_no, name: t.name.trim(), delimiter: t.delimiter, encoding: t.encoding, date_format: t.date_format, decimal_sep: t.decimal_sep,
            header_rows: Number(t.header_rows), ...Object.fromEntries(COLUMNS.map(([k]) => [k, used.some(([u]) => u === k) && t[k] !== '' ? Number(t[k]) : null])) };
          // F5.37: only what was changed is sent, so what a colleague saved since stays
          const profile = was === null ? typed : Object.fromEntries(Object.entries(typed).filter(([k, v]) => v !== was[k as keyof Profile]));
          let made: number | undefined;
          run(PROFILE, [async () => { made = Number(await rpc('bank', 'profile_set', { id: p?.id ?? null, profile })); }], () => { onDone(made); });
        }}>
        <Field label={tr('Name')} size="w" value={t.name} placeholder="Al Amal, CSV" onChange={(name) => { set({ name }); }} />
        <Field label={tr('Bank account')} value={t.account_no} options={s.accounts.map((a) => ({ value: a.account_no, label: `${a.account_no} ${a.bank_name}` }))} onChange={(account_no) => { set({ account_no }); }} />
        <Field label={tr('Between columns')} size="s" value={t.delimiter} options={inWords(DELIMITERS)} onChange={(delimiter) => { set({ delimiter }); }} />
        <Field label={tr('Letters')} size="s" value={t.encoding} options={[{ value: 'utf-8', label: 'UTF-8' }, { value: 'windows-1252', label: 'Windows' }]} onChange={(encoding) => { set({ encoding }); }} />
        <Field label={tr('Dates')} size="s" value={t.date_format} options={['dd/mm/yyyy', 'dd-mm-yyyy', 'yyyy-mm-dd'].map((value) => ({ value, label: value }))} onChange={(date_format) => { set({ date_format }); }} />
        <Field label={tr('Decimals')} size="s" value={t.decimal_sep} options={[{ value: ',', label: '12,50' }, { value: '.', label: '12.50' }]} onChange={(decimal_sep) => { set({ decimal_sep }); }} />
        <Field label={tr('Title rows')} size="s" numeric value={t.header_rows} onChange={(header_rows) => { set({ header_rows }); }} />
        <Check label={tr('Debit and credit in two columns')} checked={t.two} onChange={(two) => { set({ two }); }} />
        {used.map(([k, label]) => <Field key={k} label={tr`${tr(label)}, column`} size="s" numeric value={t[k]} hint={k === 'col_ref' ? tr('If there is one') : undefined} onChange={(v) => { set({ [k]: v.trim() }); }} />)}
      </Form>
    </Pop>
  );
}

/** F1.15, F5.22: what a line of a statement is, by the words in it. */
function Rules({ s, lines }: { s: Settings; lines: Read[] }) {
  const core = useCore();
  const [at, setAt] = useState<number | 'new' | null>(null);
  const r = s.rules.find((x) => x.id === at) ?? null;
  if (r === null && at !== 'new' && s.rules.length) return (
    <section className="st-card st-says" aria-label={tr('Rules')}>
      <h2>{tr('When a line says')}</h2>
      <ul>{s.rules.map((x) => (
        <li key={x.id}><button type="button" className={x.active ? undefined : 'off'} onClick={() => { setAt(x.id); }}><b>{x.pattern}</b><span><Round even look="s" />{sayDb(x.template ?? x.template_code)}</span><small>{x.active ? x.account_no ?? main(core, x.template_code) : tr('Off')}</small></button></li>
      ))}</ul>
      <button type="button" className="st-o" onClick={() => { setAt('new'); }}>{tr('New rule')}</button>
    </section>
  );
  return <RuleForm key={r?.id ?? `new${s.rules.length}`} r={r} s={s} core={core} lines={lines} onDone={() => { setAt(null); }} />;
}

/** The account a template always writes, beside the bank. */
function main(core: Core | undefined, code: string): string {
  return core?.templates.find((t) => t.code === code)?.lines.find((l) => l.account_source === 'fixed' && (l.amount_kind === 'ht' || l.amount_kind === 'amount'))?.account_no ?? '';
}

function RuleForm({ r, s, core, lines, onDone }: { r: Rule | null; s: Settings; core: Core | undefined; lines: Read[]; onDone: () => void }) {
  const { busy, run, refused } = useRun([RULE]);
  const first = s.rules.length === 0;
  const [t, setT] = useState(() => (r ? ruleOf(r) : { pattern: first ? 'FRAIS' : '', template: s.templates[0]?.code ?? '', account: '', priority: '100', active: true }));
  const [was] = useState(r);
  const known = s.templates.some((x) => x.code === t.template) ? s.templates : [...s.templates, { code: t.template, label: r?.template ?? t.template }];
  const says = t.pattern.trim().toLowerCase();
  // F5.22, as bank.rule_for() reads it
  const caught = says === '' ? [] : lines.filter((l) => l.label.toLowerCase().includes(says));
  const seen = [...caught.filter((l) => !l.matched), ...caught.filter((l) => l.matched)].slice(0, first ? 3 : 2);
  const ready = says !== '' && /^\d{1,4}$/.test(t.priority) && (t.account === '' || /^\d{4,8}$/.test(t.account));
  return (
    <form className="st-card st-says" aria-label={r ? r.pattern : tr('New rule')} onSubmit={(e) => {
      e.preventDefault();
      if (ready) run(RULE, [async () => {
        const x = await overNow(t, was, ruleOf, (y) => y.rules.find((z) => z.id === was?.id));
        await rpc('bank', 'rule_set', { id: r?.id ?? null, pattern: x.pattern.trim(), template_code: x.template, account_no: x.account || null, priority: Number(x.priority), active: x.active });
      }], onDone);
    }}>
      <Why refused={refused(RULE)} />
      <h2>{tr('When a line says')}</h2>
      <div className="st-rule">
        <Line label={tr('A line that says')} hidden look="says" value={t.pattern} placeholder="FRAIS" onChange={(pattern) => { setT({ ...t, pattern }); }} />
        <div className="st-rule-is"><Round even look="r" /><Line label={tr('Is')} hidden look="is" value={t.template} options={known.map((x) => ({ value: x.code, label: sayDb(x.label) }))} onChange={(template) => { setT({ ...t, template }); }} />
          <Line label={tr('Account, if it is always the same')} hidden look="acc" numeric value={t.account} placeholder={main(core, t.template) || tr('Account')} onChange={(v) => { setT({ ...t, account: v.trim() }); }} /></div>
        {first ? null : <div className="st-rule-more"><Line label={tr('Tried')} look="tried" numeric value={t.priority} hint={tr('The lowest first')} onChange={(v) => { setT({ ...t, priority: v.trim() }); }} /><label className="st-tie"><input type="checkbox" checked={t.active} onChange={(e) => { setT({ ...t, active: e.target.checked }); }} />{tr('On#rule')}</label></div>}
      </div>
      <ul className="st-caught">{seen.map((l) => <li key={l.id}><span className="pg-mono">{l.label}</span><b>{formatAmount(l.amount)}</b></li>)}</ul>
      <span className="st-gap"></span>
      <div className="st-rule-acts">{first ? null : <button type="button" className="st-o" onClick={onDone}>{tr('Cancel')}</button>}<button type="submit" className="st-v" disabled={!ready || busy}>{r ? tr('Save the rule') : tr('Add the rule')}</button></div>
    </form>
  );
}
