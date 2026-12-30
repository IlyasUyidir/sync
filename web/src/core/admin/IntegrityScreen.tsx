import { useState } from 'react';
import { Link } from 'react-router';
import { said as why, type Said } from '../api/action';
import { currentEpoch, rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import type { IsoDate } from '../format';
import { Header, Pair } from '../header/Header';
import { EqualsIcon, NotEqualsIcon } from '../icons';
import type { At } from '../journal/JournalScreen';
import { vars } from '../page/stage';
import { Refusal } from '../Pages';
import { said, snake } from './chain';
import { clock } from './words';
import '../page/stage.css';
import './admin.css';
import { msg, tr } from '../lang';

type Name = 'ledger' | 'audit';
type Chain = { chain: Name; ok: boolean; first_bad_id: number | string | null; head_id: number | string | null; head_hash: string | null };
type Links = { links: number; head_id: number | null; head_hash: string | null; bad_at: number };
/** core.chains(). */
type Chains = Record<Name, Links> & { night: { ok: boolean; at: string; recent: boolean } | null };
/** bytea comes as \x… */
const hex = (h: string | null) => (h ?? '').replace(/^\\x/, '');
const NAMES: [Name, string][] = [['ledger', msg('Entries')], ['audit', msg('Audit log')]];
const parts = (hash: string) => Array.from({ length: 8 }, (_, i) => hash.slice(i * 8, i * 8 + 8));

/** F1.20: both chains made again on demand, ring by ring; the first link that does not follow, and the last seal to keep outside. */
export function IntegrityScreen() {
  const [state, setState] = useState<{ busy: boolean; found: Chain[] | null; refused: Said | null }>({ busy: false, found: null, refused: null });
  const [name, setName] = useState<Name>('ledger');
  const [copied, setCopied] = useState(false);
  const bad = Object.fromEntries((state.found ?? []).map((c) => [c.chain, c.first_bad_id])) as Partial<Record<Name, number | string | null>>;
  const answer = useRpc<Chains>('core', 'chains', { bad_entry: bad.ledger ?? null, bad_row: bad.audit ?? null });
  const [last, setLast] = useState(answer);
  if (answer && answer !== last) setLast(answer);
  const all = answer ?? last;
  const check = () => {
    const epoch = currentEpoch();
    setState({ busy: true, found: null, refused: null });
    rpc<Chain[]>('core', 'verify_integrity').then((found) => { if (epoch === currentEpoch()) setState({ busy: false, found, refused: null }); },
      (e: unknown) => { if (epoch === currentEpoch()) setState({ busy: false, found: null, refused: why(e, tr('No answer from the server')) }); });
  };
  if (!all) return <Header title={tr('Integrity')} headline="" />;
  const now = all[name];
  const result = state.found?.find((c) => c.chain === name) ?? null;
  const ok = result?.ok ?? null;
  // a link with no place of its own (an entry never sealed) stands after the last one
  const at = ok === false ? now.bad_at || now.links + 1 : 0;
  const { each, rings, joins } = snake(now.links);
  const held = ok === null ? 0 : ok ? now.links : at - 1;
  const hash = hex(now.head_hash);
  const same = result !== null && ok === true && hex(result.head_hash) === hash;
  const night = all.night;
  const headline = state.found ? (state.found.every((c) => c.ok) ? tr('Nothing was changed') : tr('A chain is broken')) : night && !night.ok ? tr('Broken when it was last checked') : night?.recent ? tr`It held at ${clock(night.at).time}` : tr('Not checked today');
  const mark = ok === null ? <span className="pair-mark ad-asks" aria-hidden="true">?</span> : <span className={ok ? 'pair-mark' : 'pair-mark differs'} aria-hidden="true">{ok ? <EqualsIcon size={20} stroke="2.4" /> : <NotEqualsIcon size={20} />}</span>;
  return (
    <>
      <Header title={tr('Integrity')} headline={headline} figures={<div className="ad-pair"><Pair left={{ value: now.links, label: tr('Sealed') }} right={{ value: held, label: tr('Checked') }} mark={mark} /></div>} />
      <div className="st-bar">
        <div className="st-tabs" role="group" aria-label={tr('Which chain')}>{NAMES.map(([k, label]) => <button key={k} type="button" aria-pressed={k === name} onClick={() => { setName(k); setCopied(false); }}>{`${tr(label)} ${all[k].links}`}</button>)}</div>
        <div className="st-acts"><button type="button" className="st-o" disabled={hash === ''} title={tr('Kept somewhere else, it proves later that nothing before it was rewritten')}
          onClick={() => { void navigator.clipboard.writeText(`${name === 'ledger' ? tr('Seal') : tr('Row')} ${now.head_id ?? 0} ${hash}`).then(() => { setCopied(true); }, () => undefined); }}>{copied ? tr('Copied') : tr('Copy the last seal')}</button></div>
      </div>
      {state.refused ? <div className="st-why"><Refusal sentence={state.refused.sentence} code={state.refused.code} /></div> : null}
      <section className="st-card ad-chain" aria-label={tr`${tr(NAMES.find(([k]) => k === name)?.[1] ?? '')}: ${held} of ${now.links} checked`}>
        <div className="ad-snake" key={name}>
          {joins.map((j, i) => <i key={i} className={j.down ? 'ad-join down' : 'ad-join'} ref={vars({ '--x': String(j.x), '--y': String(j.y) })}></i>)}
          {rings.map((r) => { const is = said(r, each, state.found !== null, at); return <span key={r.n} className={`ad-ring ${is}`} ref={vars({ '--x': String(r.x), '--y': String(r.y), '--n': String(r.n) })}>{is === 'holds' ? <EqualsIcon size={14} stroke="3.6" /> : is === 'broken' ? <NotEqualsIcon size={18} /> : r.upto}</span>; })}
          {rings.length === 0 ? <p className="pg-soft">{tr('Nothing sealed yet.')}</p> : null}
        </div>
      </section>
      <section className="st-card ad-print" aria-label={tr('Fingerprint')}>
        <div><h2>{tr('Written on the day')}</h2><div className="ad-hash">{parts(hash).map((p, i) => <span key={i} className="full">{p}</span>)}</div></div>
        <div className="ad-verdict">
          <span className={`ad-node${ok === null ? ' asks' : ok ? '' : ' bad'}`} role="img" aria-label={ok === null ? tr('Not checked yet') : ok ? tr('Equal') : tr('Not equal')}>{ok === null ? '?' : ok ? <EqualsIcon size={30} stroke="3" /> : <NotEqualsIcon size={30} />}</span>
          <button type="button" className="st-v" disabled={state.busy} onClick={check}>{state.busy ? tr('Checking') : state.found ? tr('Check again') : tr('Check integrity')}</button>
          {ok === false && result?.first_bad_id != null ? <p>{tr('First at')}{' '}<Bad chain={name} id={String(result.first_bad_id)} /></p> : null}
        </div>
        <div><h2>{tr('Made again now')}</h2><div className="ad-hash">{parts(hash).map((p, i) => <span key={i} className={same ? 'full' : ok === false ? 'bad' : undefined}>{same ? p : ''}</span>)}</div></div>
      </section>
    </>
  );
}

function Bad({ chain, id }: { chain: Name; id: string }) {
  return chain === 'audit' ? <Link className="pg-link" to="/audit" state={{ id }}>{tr`row ${id}`}</Link> : <Entry id={id} />;
}

/** The check names an entry by its id (C12.11). */
function Entry({ id }: { id: string }) {
  const place = useRpc<{ row: string; date: IsoDate; ref: string } | null>('core', 'entry_place', { entry_id: id });
  return place ? <Link className="pg-link" to="/journal" state={{ row: place.row, date: place.date } satisfies At}>{place.ref}</Link> : <>{tr`entry ${id}`}</>;
}
