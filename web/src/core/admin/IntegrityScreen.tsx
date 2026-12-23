import { useState } from 'react';
import { Link } from 'react-router';
import { said, type Said } from '../api/action';
import { currentEpoch, rpc } from '../api/client';
import { useRpc } from '../api/useRpc';
import type { IsoDate } from '../format';
import { Header } from '../header/Header';
import type { At } from '../journal/JournalScreen';
import { Card, Mark } from '../page/parts';
import { Refusal } from '../Pages';

type Chain = { chain: 'ledger' | 'audit'; ok: boolean; first_bad_id: number | string | null; head_id: number | string | null; head_hash: string | null };
const NAMES = { ledger: 'Entries', audit: 'Audit log' } as const;
/** bytea comes as \x… */
const hex = (h: string | null) => (h ?? '').replace(/^\\x/, '');

/** F1.20: both chains recomputed on demand; the first row that does not follow, and the head to keep outside. */
export function IntegrityScreen() {
  const head = useRpc<{ seal_id: number | string | null; hash: string | null }>('core', 'chain_head');
  const [state, setState] = useState<{ busy: boolean; found: Chain[] | null; refused: Said | null }>({ busy: false, found: null, refused: null });
  const [copied, setCopied] = useState(false);
  const check = () => {
    const epoch = currentEpoch();
    setState({ busy: true, found: null, refused: null });
    rpc<Chain[]>('core', 'verify_integrity').then((found) => { if (epoch === currentEpoch()) setState({ busy: false, found, refused: null }); },
      (e: unknown) => { if (epoch === currentEpoch()) setState({ busy: false, found: null, refused: said(e, 'No answer from the server') }); });
  };
  const words = head ? `Seal ${head.seal_id ?? 0} ${hex(head.hash)}` : '';
  return (
    <>
      <Header title="Integrity" headline={state.found ? (state.found.every((c) => c.ok) ? 'The chains are intact' : 'A chain is broken') : ''} />
      <div className="pg pg-two">
        <Card label="Check" title="Has anything been changed since it was written?" side={<button type="button" className="j-outv" disabled={state.busy} onClick={check}>{state.busy ? 'Checking' : 'Check integrity'}</button>}>
          <p className="pg-soft">Each entry and each audit row carries a fingerprint made from its content and the one before it. The check makes them all again and compares.</p>
          {state.refused ? <Refusal sentence={state.refused.sentence} code={state.refused.code} /> : null}
          {state.found ? (
            <table className="pg-t"><thead><tr><th scope="col">Chain</th><th scope="col">Result</th><th scope="col">Last link</th></tr></thead>
              <tbody>{state.found.map((c) => (
                <tr key={c.chain}><td>{NAMES[c.chain]}</td><td><Mark tone={c.ok ? 'good' : 'warn'}>{c.ok ? 'Intact' : 'Broken'}</Mark>{c.ok || c.first_bad_id === null ? null : <small>First at <Bad c={c} /></small>}</td>
                  <td className="pg-mono">{`${c.head_id ?? 0} ${hex(c.head_hash).slice(0, 16)}`}</td></tr>
              ))}</tbody></table>
          ) : null}
        </Card>
        <Card label="Chain head" title="Chain head">
          <p className="pg-soft">Keep it somewhere else: later, it proves that nothing before it was rewritten.</p>
          <p className="pg-mono pg-hash">{words}</p>
          <div className="pg-acts left"><button type="button" className="j-out" disabled={!head} onClick={() => { void navigator.clipboard.writeText(words).then(() => { setCopied(true); }, () => undefined); }}>{copied ? 'Copied' : 'Copy'}</button></div>
        </Card>
      </div>
    </>
  );
}

function Bad({ c }: { c: Chain }) {
  const id = String(c.first_bad_id);
  return c.chain === 'audit' ? <Link className="pg-link" to="/audit" state={{ id }}>{`row ${id}`}</Link> : <Sealed id={id} />;
}

function Sealed({ id }: { id: string }) {
  const place = useRpc<{ row: string; date: IsoDate; ref: string } | null>('core', 'entry_place', { seal_id: id });
  return place ? <Link className="pg-link" to="/journal" state={{ row: place.row, date: place.date } satisfies At}>{place.ref}</Link> : <>{`seal ${id}`}</>;
}
