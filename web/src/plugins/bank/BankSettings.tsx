import { useState } from 'react';
import { rpc } from '../../core/api/client';
import { useRpc } from '../../core/api/useRpc';
import { Card, Check, Field, Form, Mark, rebased, useRun } from '../../core/page/parts';
import { History } from '../../core/settings/SettingsScreen';

type Account = { account_no: string; journal_code: string; bank_name: string; rib: string; active: boolean };
type Profile = {
  id: number; account_no: string; name: string; delimiter: string; encoding: string; date_format: string; decimal_sep: string; header_rows: number; col_date: number; col_label: number; col_ref: number | null; col_amount: number | null;
  col_debit: number | null; col_credit: number | null;
};
type Rule = { id: number; pattern: string; template_code: string; account_no: string | null; priority: number; active: boolean; template: string | null };
/** F5.49: bank.settings(). */
type Settings = { accounts: Account[]; profiles: Profile[]; rules: Rule[]; journals: { code: string; label: string; account_no: string }[]; templates: { code: string; label: string }[] };

function useSettings(): Settings | undefined {
  const now = useRpc<Settings>('bank', 'settings');
  const [last, setLast] = useState(now);
  if (now && now !== last) setLast(now);
  return now ?? last;
}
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

/** F1.15, F5.1 to F5.4: the accounts at the bank, and how the file of each is read. */
export function BankAccounts() {
  const s = useSettings();
  const [at, setAt] = useState<{ what: 'account'; no: string | null } | { what: 'profile'; id: number | null } | null>(null);
  if (!s) return null;
  const account = at?.what === 'account' ? s.accounts.find((a) => a.account_no === at.no) ?? null : null;
  const profile = at?.what === 'profile' ? s.profiles.find((p) => p.id === at.id) ?? null : null;
  return (
    <div className="pg pg-two">
      <div className="pg-side">
        <Card label="Bank accounts" title="Bank accounts" side={<button type="button" className="j-outv" onClick={() => { setAt({ what: 'account', no: null }); }}>New bank account</button>}>
          <table className="pg-t"><tbody>{s.accounts.map((a) => (
            <tr key={a.account_no} className={a.active ? undefined : 'off'}><td><button type="button" className="pg-open" onClick={() => { setAt({ what: 'account', no: a.account_no }); }}>{a.bank_name}</button> {a.active ? null : <Mark>Inactive</Mark>}<small>{`${a.account_no}, journal ${a.journal_code}`}</small></td>
              <td className="pg-mono">{spaced(a.rib)}</td></tr>
          ))}</tbody></table>
        </Card>
        <Card label="Statement files" title="Statement files" side={s.accounts.length ? <button type="button" className="j-out" onClick={() => { setAt({ what: 'profile', id: null }); }}>New file format</button> : undefined}>
          {s.profiles.length ? <table className="pg-t"><tbody>{s.profiles.map((p) => (
            <tr key={p.id}><td><button type="button" className="pg-open" onClick={() => { setAt({ what: 'profile', id: p.id }); }}>{p.name}</button></td><td>{p.account_no}</td></tr>
          ))}</tbody></table> : <p className="pg-soft">How each bank writes its CSV file: the Bank screen reads it by this.</p>}
        </Card>
      </div>
      <div className="pg-side">
        {at?.what === 'account' ? <AccountCard key={at.no ?? 'new'} a={account} s={s} onDone={() => { setAt(null); }} /> : at ? <ProfileCard key={at.id ?? 'new'} p={profile} s={s} onDone={() => { setAt(null); }} /> : null}
        <History types={['bank_account', 'bank_import_profile']} />
      </div>
    </div>
  );
}

function AccountCard({ a, s, onDone }: { a: Account | null; s: Settings; onDone: () => void }) {
  const { busy, run, refused } = useRun([ACCOUNT]);
  // F5.1: one bank account a journal
  const free = s.journals.filter((j) => j.code === a?.journal_code || !s.accounts.some((x) => x.journal_code === j.code));
  const [t, setT] = useState(() => (a ? accountOf(a) : { journal: free[0]?.code ?? '', bank: '', rib: '', active: true }));
  const [was] = useState(a);
  const journal = s.journals.find((j) => j.code === t.journal);
  const rib = digits(t.rib);
  return (
    <Card label="Bank account" title={a ? a.bank_name : 'New bank account'}>
      {!a && free.length === 0 ? <p>Each bank account has its own journal: add one of the kind Bank in Journals first.</p> : (
        <Form label="Bank account" submit="Save" busy={busy} refused={refused(ACCOUNT)} onCancel={onDone} ready={journal !== undefined && t.bank.trim() !== '' && /^\d{24}$/.test(rib)}
          onSubmit={() => { run(ACCOUNT, [async () => {
            const x = await overNow(t, was, accountOf, (y) => y.accounts.find((z) => z.account_no === was?.account_no));
            await rpc('bank', 'account_set', { account_no: a?.account_no ?? journal?.account_no, journal_code: x.journal, bank_name: x.bank.trim(), rib: digits(x.rib), active: x.active });
          }], onDone); }}>
          <Field label="Journal" value={t.journal} options={free.map((j) => ({ value: j.code, label: `${j.code} ${j.label}, ${j.account_no}` }))} onChange={(v) => { setT({ ...t, journal: v }); }} />
          <Field label="Bank" value={t.bank} onChange={(bank) => { setT({ ...t, bank }); }} />
          <Field label="RIB" size="w" numeric value={t.rib} invalid={rib !== '' && !/^\d{24}$/.test(rib)} hint={rib === '' ? undefined : `${rib.length} of 24 digits`} onChange={(v) => { setT({ ...t, rib: v }); }} />
          {a ? <Check label="Active" checked={t.active} onChange={(active) => { setT({ ...t, active }); }} /> : null}
        </Form>
      )}
    </Card>
  );
}

const COLUMNS = [['col_date', 'Date'], ['col_label', 'Label'], ['col_ref', 'Reference'], ['col_amount', 'Amount'], ['col_debit', 'Debit'], ['col_credit', 'Credit']] as const;

function ProfileCard({ p, s, onDone }: { p: Profile | null; s: Settings; onDone: () => void }) {
  const { busy, run, refused } = useRun([PROFILE]);
  const [t, setT] = useState(() => ({
    account_no: p?.account_no ?? s.accounts[0]?.account_no ?? '', name: p?.name ?? '', delimiter: p?.delimiter ?? ';', encoding: p?.encoding ?? 'utf-8', date_format: p?.date_format ?? 'dd/mm/yyyy', decimal_sep: p?.decimal_sep ?? ',',
    header_rows: String(p?.header_rows ?? 1), two: p?.col_debit != null, ...Object.fromEntries(COLUMNS.map(([k], n) => [k, p ? String(p[k] ?? '') : n < 2 ? String(n + 1) : k === 'col_amount' ? '3' : ''])) as Record<(typeof COLUMNS)[number][0], string>,
  }));
  const [was] = useState(p);
  const set = (more: Partial<typeof t>) => { setT((x) => ({ ...x, ...more })); };
  const used = COLUMNS.filter(([k]) => (t.two ? k !== 'col_amount' : k !== 'col_debit' && k !== 'col_credit'));
  const ok = used.every(([k]) => (k === 'col_ref' && t[k] === '') || /^[1-9]\d?$/.test(t[k])) && /^\d$/.test(t.header_rows);
  return (
    <Card label="File format" title={p ? p.name : 'New file format'}>
      <Form label="File format" submit="Save" busy={busy} refused={refused(PROFILE)} onCancel={onDone} ready={ok && t.name.trim() !== ''}
        onSubmit={() => {
          const typed: Record<string, unknown> = { account_no: t.account_no, name: t.name.trim(), delimiter: t.delimiter, encoding: t.encoding, date_format: t.date_format, decimal_sep: t.decimal_sep,
            header_rows: Number(t.header_rows), ...Object.fromEntries(COLUMNS.map(([k]) => [k, used.some(([u]) => u === k) && t[k] !== '' ? Number(t[k]) : null])) };
          // F5.37: only what was changed is sent, so what a colleague saved since stays
          const profile = was === null ? typed : Object.fromEntries(Object.entries(typed).filter(([k, v]) => v !== was[k as keyof Profile]));
          run(PROFILE, [() => rpc('bank', 'profile_set', { id: p?.id ?? null, profile })], onDone);
        }}>
        <Field label="Name" size="w" value={t.name} placeholder="Al Amal, CSV" onChange={(name) => { set({ name }); }} />
        <Field label="Bank account" value={t.account_no} options={s.accounts.map((a) => ({ value: a.account_no, label: `${a.account_no} ${a.bank_name}` }))} onChange={(account_no) => { set({ account_no }); }} />
        <Field label="Between columns" size="s" value={t.delimiter} options={[{ value: ';', label: 'Semicolon ;' }, { value: ',', label: 'Comma ,' }, { value: '\t', label: 'Tab' }]} onChange={(delimiter) => { set({ delimiter }); }} />
        <Field label="Letters" size="s" value={t.encoding} options={[{ value: 'utf-8', label: 'UTF-8' }, { value: 'windows-1252', label: 'Windows' }]} onChange={(encoding) => { set({ encoding }); }} />
        <Field label="Dates" size="s" value={t.date_format} options={['dd/mm/yyyy', 'dd-mm-yyyy', 'yyyy-mm-dd'].map((value) => ({ value, label: value }))} onChange={(date_format) => { set({ date_format }); }} />
        <Field label="Decimals" size="s" value={t.decimal_sep} options={[{ value: ',', label: '12,50' }, { value: '.', label: '12.50' }]} onChange={(decimal_sep) => { set({ decimal_sep }); }} />
        <Field label="Title rows" size="s" numeric value={t.header_rows} onChange={(header_rows) => { set({ header_rows }); }} />
        <Check label="Debit and credit in two columns" checked={t.two} onChange={(two) => { set({ two }); }} />
        {used.map(([k, label]) => <Field key={k} label={`${label}, column`} size="s" numeric value={t[k]} hint={k === 'col_ref' ? 'If there is one' : undefined} onChange={(v) => { set({ [k]: v.trim() }); }} />)}
      </Form>
    </Card>
  );
}

/** F1.15, F5.22: what a line of a statement is, by the words in it. */
export function BankRules() {
  const s = useSettings();
  const [at, setAt] = useState<number | 'new' | null>(null);
  if (!s) return null;
  const r = s.rules.find((x) => x.id === at) ?? null;
  return (
    <div className="pg pg-two">
      <Card label="Bank rules" title="Bank rules" side={<button type="button" className="j-outv" onClick={() => { setAt('new'); }}>New rule</button>}>
        {s.rules.length ? <table className="pg-t"><thead><tr><th scope="col">A line that says</th><th scope="col">Is</th><th scope="col">Tried</th></tr></thead><tbody>{s.rules.map((x) => (
          <tr key={x.id} className={x.id === at ? 'on' : x.active ? undefined : 'off'}><td><button type="button" className="pg-open" onClick={() => { setAt(x.id); }}>{x.pattern}</button> {x.active ? null : <Mark>Off</Mark>}</td><td>{x.template ?? x.template_code}<small>{x.account_no}</small></td><td>{x.priority}</td></tr>
        ))}</tbody></table> : <p className="pg-soft">No rule yet. A line that says “FRAIS” can always be a bank fee, for example: the Bank screen proposes it.</p>}
      </Card>
      <div className="pg-side">{at === null ? null : <RuleCard key={at} r={r} s={s} onDone={() => { setAt(null); }} />}<History types={['bank_rule']} /></div>
    </div>
  );
}

function RuleCard({ r, s, onDone }: { r: Rule | null; s: Settings; onDone: () => void }) {
  const { busy, run, refused } = useRun([RULE]);
  const [t, setT] = useState(() => (r ? ruleOf(r) : { pattern: '', template: s.templates[0]?.code ?? '', account: '', priority: '100', active: true }));
  const [was] = useState(r);
  const known = s.templates.some((x) => x.code === t.template) ? s.templates : [...s.templates, { code: t.template, label: r?.template ?? t.template }];
  return (
    <Card label="Bank rule" title={r ? r.pattern : 'New rule'}>
      <Form label="Bank rule" submit="Save" busy={busy} refused={refused(RULE)} onCancel={onDone} ready={t.pattern.trim() !== '' && /^\d{1,4}$/.test(t.priority) && (t.account === '' || /^\d{4,8}$/.test(t.account))}
        onSubmit={() => { run(RULE, [async () => {
          const x = await overNow(t, was, ruleOf, (y) => y.rules.find((z) => z.id === was?.id));
          await rpc('bank', 'rule_set', { id: r?.id ?? null, pattern: x.pattern.trim(), template_code: x.template, account_no: x.account || null, priority: Number(x.priority), active: x.active });
        }], onDone); }}>
        <Field label="A line that says" size="w" value={t.pattern} placeholder="FRAIS" onChange={(pattern) => { setT({ ...t, pattern }); }} />
        <Field label="Is" value={t.template} options={known.map((x) => ({ value: x.code, label: x.label }))} onChange={(template) => { setT({ ...t, template }); }} />
        <Field label="Account" size="s" numeric value={t.account} hint="If it is always the same" onChange={(v) => { setT({ ...t, account: v.trim() }); }} />
        <Field label="Tried" size="s" numeric value={t.priority} hint="The lowest first" onChange={(v) => { setT({ ...t, priority: v.trim() }); }} />
        <Check label="On" checked={t.active} onChange={(active) => { setT({ ...t, active }); }} />
      </Form>
    </Card>
  );
}
