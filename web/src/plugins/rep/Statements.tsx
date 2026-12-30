import { useState, type ReactNode } from 'react';
import { centsForDrawing, formatAmount, formatDate, monthName, plural, type Amount, type IsoDate } from '../../core/format';
import { EqualsIcon, NotEqualsIcon } from '../../core/icons';
import { NAMES } from './names';
import type { Block, Page } from './types';
import { tr } from '../../core/lang';

const at = (vars: Record<string, string>) => (el: HTMLElement | null) => { if (el) for (const [k, v] of Object.entries(vars)) el.style.setProperty(k, v); };
/** How much of its column a block takes, for drawing only (P8.3). */
const weight = (a: Amount) => { const c = Number(centsForDrawing(a)); return Math.max(Math.abs(c) / 100, 0.0001); };
const RESULT = 'result';
const OF_RESULT = 'P_RESULTAT';

export function Rolled({ rolls, children }: { rolls: number; children: ReactNode }) {
  return <span className="rp-roll"><span key={rolls} className={rolls ? 'roll' : undefined}>{children}</span></span>;
}

const nameOf = (b: Block) => (b.rubrics === null ? tr(NAMES[b.code] ?? '') || b.label : tr`${b.rubrics} others`);

type Drawn = Block & { tone: string };
const toned = (list: Block[], from: string[]): Drawn[] => list.map((b, n) => ({ ...b, tone: from[Math.min(n, from.length - 1)] ?? '' }));

function Column({ list, picked, before, rolls, onPick }: { list: Drawn[]; picked: string; before: IsoDate; rolls: number; onPick: (code: string) => void }) {
  return (
    <div className="rp-col">{list.map((b) => (
      <button key={b.code} type="button" className={`rp-blk ${b.tone}`} aria-pressed={b.code === picked} title={b.label} aria-label={`${nameOf(b)}, ${formatAmount(b.amount)}`} ref={at({ '--f': String(weight(b.amount)) })} onClick={() => { onPick(b.code); }}>
        <span>{nameOf(b)}<span>{b.change === null ? '' : tr`${b.change === 0 ? '' : b.change > 0 ? '▲ ' : '▼ '}${Math.abs(b.change)}% vs ${monthName(before)}`}</span></span>
        <span><Rolled rolls={rolls}>{formatAmount(b.amount)}</Rolled></span>
      </button>
    ))}</div>
  );
}

function Panel({ title, sub, left, right, even, children, rolls }: { title: string; sub: string; left: { name: string; total: Amount }; right: { name: string; total: Amount }; even: boolean; children: ReactNode; rolls: number }) {
  return (
    <article className="rp-panel">
      <h2>{title}</h2>
      <div className="rp-sub">{sub}</div>
      <div className="rp-tot">
        <div className="left"><div>{left.name}</div><div><Rolled rolls={rolls}>{formatAmount(left.total)}</Rolled></div></div>
        <div className="rp-eq">{even ? <span role="img" aria-label={tr('Both sides equal')}><EqualsIcon size={18} stroke="2.4" /></span> : <span className="ne" role="img" aria-label={tr('The two sides differ')}><NotEqualsIcon size={18} /></span>}</div>
        <div><div>{right.name}</div><div><Rolled rolls={rolls}>{formatAmount(right.total)}</Rolled></div></div>
      </div>
      <div className="rp-sides">{children}</div>
    </article>
  );
}

/** F7.29, F7.30: both statements, the result that links them, and the accounts of the block picked. */
export function Statements({ page, rolls }: { page: Page; rolls: number }) {
  const { blocks, before } = page;
  const day = formatDate(page.day as IsoDate);
  const result: Block = { code: RESULT, label: page.loss ? tr('Loss') : tr('Result'), amount: page.result_abs, change: page.result_change, rubrics: null, accounts: [] };
  const inBilan: Block = { ...result, code: OF_RESULT, label: tr('Result'), amount: page.result };
  const products = [...toned(blocks.produit, ['t1', 't2', 't3', 't4', 't5']), ...(page.loss ? [{ ...result, tone: 'res' }] : [])];
  const charges = [...toned(blocks.charge, ['t3', 't4', 't5', 't6']), ...(page.loss ? [] : [{ ...result, tone: 'res' }])];
  const assets = toned(blocks.actif, ['t1', 't2', 't3', 't4', 't5', 't6']);
  const owed = [...toned(blocks.passif, ['t0', 't6', 't5', 't4', 't3']), { ...inBilan, tone: 'res' }];
  const all = [...assets, ...products, ...charges, ...owed];
  const widest = assets.reduce<Drawn | undefined>((a, b) => (a === undefined || weight(b.amount) > weight(a.amount) ? b : a), undefined);
  const [chosen, setChosen] = useState<string | null>(null);
  const [picks, setPicks] = useState(0);
  const b = all.find((x) => x.code === chosen) ?? widest ?? all[0];
  if (!b) return null;
  const pick = (code: string) => { setChosen(code); setPicks(picks + 1); };
  const lines = b.code === RESULT || b.code === OF_RESULT ? [{ account_no: '7', label: tr('Income'), amount: formatAmount(page.products) }, { account_no: '6', label: tr('Expenses'), amount: `−${formatAmount(page.charges)}` }]
    : b.accounts.map((a) => ({ ...a, amount: formatAmount(a.amount) }));
  const column = (list: Drawn[]) => <Column list={list} picked={b.code} before={before} rolls={rolls} onPick={pick} />;
  return (
    <>
      <section className="rp-two" aria-label={tr('Statements')}>
        <Panel title={tr('Income statement')} sub={tr`CPC, ${formatDate(page.year.starts_on)} to ${day}`} rolls={rolls} even left={{ name: page.loss ? tr('Revenue and loss') : tr('Revenue'), total: page.cpc_total }} right={{ name: page.loss ? tr('Expenses') : tr('Expenses and result'), total: page.cpc_total }}>
          {column(products)}<i aria-hidden="true"></i>{column(charges)}
        </Panel>
        <Panel title={tr('Balance sheet')} sub={tr`Bilan, ${day}`} rolls={rolls} even={page.even} left={{ name: tr('Assets'), total: page.assets }} right={{ name: tr('Liabilities and equity'), total: page.liabilities }}>
          {column(assets)}<i aria-hidden="true"></i>{column(owed)}
        </Panel>
      </section>
      <section className="rp-link" aria-label={tr('Result link')}>
        <div className="left"><div>{tr('Result in the income statement')}</div><div><Rolled rolls={rolls}>{formatAmount(page.result)}</Rolled></div></div>
        <div className="rp-same"><i aria-hidden="true"></i><span role="img" aria-label={tr('Same amount')}><EqualsIcon size={18} stroke="2.4" /></span><i aria-hidden="true"></i></div>
        <div><div>{tr('Result in the balance sheet')}</div><div><Rolled rolls={rolls}>{formatAmount(page.result)}</Rolled></div></div>
      </section>
      <section className="rp-detail" aria-label={tr('Accounts in the selected block')}>
        <div className="rp-detail-head">
          <h2>{nameOf(b)}</h2>
          <div className="rp-mono"><span>{plural(lines.length, 'line', 'lines')}</span><span>{b.change === null ? '' : tr`${b.change >= 0 ? '+' : '−'}${Math.abs(b.change)}% vs ${monthName(before)}`}</span></div>
          <span>{formatAmount(b.amount)}</span>
        </div>
        <div className="rp-lines rp-mono" key={picks}>{lines.map((l, n) => (
          <div key={l.account_no} className={picks ? 'fly' : undefined} ref={at({ '--late': `${n * 80}ms` })}><span>{`${l.account_no} `}<span>{l.label}</span></span><span>{l.amount}</span></div>
        ))}</div>
      </section>
    </>
  );
}
