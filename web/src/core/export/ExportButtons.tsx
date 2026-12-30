import { Menu } from '../components/Menu';
import { ExportIcon } from '../icons';
import { Refusal } from '../Pages';
import { useExport, type FileOf } from './exportFile';
import './export.css';
import { msg, tr } from '../lang';

const NAMES = { pdf: msg('Export PDF'), xlsx: msg('Export Excel') };

/** F11: a button for each engine; it makes its file, or lists the ones the screen has, a CSV among the spreadsheets. `off`: why none can be made now (F7.15). */
export function ExportButtons({ files, off = null }: { files: FileOf[]; off?: string | null }) {
  const { busy, refused, run } = useExport();
  const stop = off !== null || busy !== null;
  return (
    <div className="ex">
      {(['pdf', 'xlsx'] as const).map((side) => {
        const mine = files.flatMap((f) => f.exts.filter((x) => (x === 'pdf') === (side === 'pdf')).map((ext) => ({ f, ext, label: ext === 'csv' ? tr`${f.label}, CSV` : f.label })));
        const [only] = mine;
        if (!only) return null;
        const face = <><ExportIcon />{busy !== null && (busy === 'pdf') === (side === 'pdf') ? tr('Making the file') : tr(NAMES[side])}</>;
        return mine.length === 1 ? <button key={side} type="button" className="ex-out" disabled={stop} title={off ?? undefined} onClick={() => { run(only.f, only.ext); }}>{face}</button> : (
          <Menu key={side} name={tr(NAMES[side])} className="ex-out" disabled={stop} items={mine.map((x) => ({ value: x.label, label: x.label }))} onPick={(v) => { const x = mine.find((y) => y.label === v); if (x) run(x.f, x.ext); }}>{face}</Menu>
        );
      })}
      {refused ? <Refusal sentence={refused.sentence} code={refused.code} /> : null}
    </div>
  );
}
