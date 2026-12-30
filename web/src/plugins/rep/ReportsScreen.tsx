import { useState } from 'react';
import { useRpc } from '../../core/api/useRpc';
import { formatAmount, formatDate, monthName, monthYear, plural, type IsoDate } from '../../core/format';
import { ExportButtons } from '../../core/export/ExportButtons';
import { useHand } from '../../core/hand';
import { Header, Pair } from '../../core/header/Header';
import { ArrowIcon, BackIcon } from '../../core/icons';
import type { Session } from '../../core/session/session';
import { filesOf } from './files';
import { Ledger } from './Ledger';
import { Rolled, Statements } from './Statements';
import { Trial } from './Trial';
import type { Page } from './types';
import '../../core/journal/journal.css';
import '../../core/page/stage.css';
import './rep.css';
import { tr } from '../../core/lang';

/** F7.28: the CPC and the bilan as blocks, and the trial balance, from the year's start to a day. */
export function ReportsScreen({ session }: { session: Session }) {
  const [asOf, setAsOf] = useState<IsoDate | null>(null);
  const [drafts, setDrafts] = useState(false);
  const [tab, setTab] = useState<'statements' | 'trial'>('statements');
  // P9.6: the figures roll each time the drafts come in or go out
  const [rolls, setRolls] = useState(0);
  const [account, setAccount] = useState<{ no: string; label: string } | null>(null);
  useHand('account', (h) => { setTab('trial'); setAccount({ no: h.number, label: h.label }); });
  const answer = useRpc<Page>('rep', 'screen_view', { as_of: asOf, with_drafts: drafts });
  const [last, setLast] = useState<Page | undefined>(answer);
  if (answer && answer !== last) setLast(answer);
  const page = answer ?? last;
  if (!page) return <Header title={tr('Reports')} headline="" period={monthYear(session.today)} />;
  if (page.day === null) return <><Header title={tr('Reports')} headline="" period={monthYear(page.as_of)} /><section className="rp-none" aria-label={tr('Statements')}><p>{tr('No fiscal year yet: the statements start with its first entry.')}</p></section></>;
  const { day } = page;
  const ledger = tab === 'trial' ? account : null;
  // F7.15
  const [files, off] = [filesOf({ ...page, day }), drafts ? tr('Leave the drafts out to export') : null];
  const months = page.months.map((m) => ({ value: m.day, label: monthYear(m.starts_on) }));
  return (
    <>
      {/* F7.30: what the month itself kept */}
      <Header title={tr('Reports')} headline="" period={monthYear(day)} figures={page.kept_before === null ? null : (
        <Pair left={{ value: <Rolled rolls={rolls}>{formatAmount(page.kept)}</Rolled>, label: tr`Kept in ${monthName(day)}` }}
          mark={<span className="pair-mark" role="img" aria-label={tr`Compared with ${monthName(page.before)}`}><ArrowIcon /></span>}
          right={{ value: page.kept_change === null ? '' : `${page.kept_change >= 0 ? '+' : '−'}${Math.abs(page.kept_change)}%`, label: tr`vs ${monthName(page.before)}, ${formatAmount(page.kept_before)}` }} />
      )} periods={{ options: months, value: day, onPick: (d) => { setAsOf(d as IsoDate); setRolls(0); } }} />
      {ledger ? (
        <div className="st-bar rp-bar">
          <button type="button" className="st-o rp-back" onClick={() => { setAccount(null); }}><BackIcon />{tr('Trial balance')}</button>
          <h2>{`${ledger.no} ${ledger.label}`}</h2>
          {drafts ? <span className="rp-preview" role="note">{tr('Validated entries only')}</span> : null}
          <ExportButtons files={files} off={off} />
        </div>
      ) : (
        <div className="j-bar">
          <div role="tablist" aria-label={tr('Reports')} className="j-tabs rp-tabs">
            <button type="button" className="j-tab" role="tab" aria-selected={tab === 'statements'} onClick={() => { setTab('statements'); }}>{tr('Statements')}</button>
            <button type="button" className="j-tab" role="tab" aria-selected={tab === 'trial'} onClick={() => { setTab('trial'); }}>{tr('Trial balance')}</button>
          </div>
          <button type="button" className={drafts ? 'rp-drafts on' : 'rp-drafts'} aria-pressed={drafts} onClick={() => { setDrafts(!drafts); setRolls(rolls + 1); }}>
            <span aria-hidden="true"><i></i></span>{`${plural(page.drafts, 'draft', 'drafts')} ${drafts ? tr('included') : tr('left out')}`}
          </button>
          {/* F7.1 */}
          {drafts ? <span className="rp-preview" role="note">{tr('Preview, not official')}</span> : null}
          <ExportButtons files={files} off={off} />
        </div>
      )}
      {page.pending ? <p className="rp-banner" role="note">{tr('Opening entries not posted yet')}</p> : null}
      {page.gaps.length || !page.even ? (
        <p className="refusal" role="alert">{page.gaps.length ? tr`No place in the statements for ${page.gaps.map((g) => `${g.account_no} ${g.label}`).join(', ')}` : tr('The two sides of the balance sheet differ')}</p>
      ) : null}
      {tab === 'statements' ? <Statements page={page} rolls={rolls} />
        : ledger ? <Ledger key={ledger.no} no={ledger.no} from={page.year.starts_on} day={day} /> : <Trial key={day} onOpen={setAccount} year={page.year.id} from={page.year.starts_on} day={day} drafts={drafts} title={tr`Trial balance, ${formatDate(page.year.starts_on)} to ${formatDate(day)}`} />}
    </>
  );
}
