import { useState } from 'react';
import { said, type Said } from '../api/action';
import { ApiError, currentEpoch, rpc } from '../api/client';
import { fileName, linesOf, PDF_LINES, type Doc, type Ext, type Kind, type Stamp } from './doc';
import { tr } from '../lang';

/** C5.2: what a file's first line says of the company. */
export type Company = {
  name: string; legal_form: string | null; address: string | null; city: string | null; ice: string | null; if_number: string | null; rc_number: string | null; tp_number: string | null;
  cnss_number: string | null; capital: string | null; phone: string | null; email: string | null;
};

/** A file a screen can make. `read`: its data, at the stamp's seal (F11.2). `build`: its own page (the invoice). */
export type FileOf = {
  label: string; kind: Kind; params: Record<string, unknown>; exts: Ext[]; of?: string;
  read?: (stamp: Stamp) => Promise<Doc>; build?: (stamp: Stamp) => Promise<Blob>;
};

function save(blob: Blob, name: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => { URL.revokeObjectURL(url); }, 60_000);
}

/** F11.2: the stamp first, then the data at its seal, then the file. C15.7: a file that fails afterwards leaves its export row. */
async function make(file: FileOf, ext: Ext): Promise<void> {
  const epoch = currentEpoch();
  const stamp = await rpc<Stamp>('core', 'export_log', { kind: file.kind, params: file.params });
  let blob: Blob;
  if (file.build) blob = await file.build(stamp);
  else {
    if (!file.read) throw new Error(`Nothing to put in ${file.kind}`);
    const [doc, company] = await Promise.all([file.read(stamp), file.kind === 'security_log' ? null : rpc<Company>('core', 'company_card')]);
    // F11.7
    if (ext === 'pdf' && linesOf(doc) > PDF_LINES) throw new ApiError(422, 'PT422', tr('Too many lines for PDF; use Excel or CSV'), 'SYNC-EXP-03');
    const name = company?.name ?? '';
    // F11.1, W.9: the engine comes with the first file
    blob = ext === 'pdf' ? await (await import('./TablePdf')).toPdf(doc, stamp, name) : ext === 'xlsx' ? await (await import('./excel')).toExcel(doc, stamp, name) : (await import('./csv')).toCsv(doc);
  }
  // F1.5
  if (epoch === currentEpoch()) save(blob, fileName(stamp, ext, file.of));
}

/** One file at a time: which is being made, and why the last one was refused. */
export function useExport() {
  const [state, setState] = useState<{ busy: Ext | null; refused: Said | null }>({ busy: null, refused: null });
  const run = (file: FileOf, ext: Ext) => {
    if (state.busy !== null) return;
    setState({ busy: ext, refused: null });
    make(file, ext).then(() => { setState({ busy: null, refused: null }); }, (e: unknown) => { setState({ busy: null, refused: said(e, tr('The file could not be made, try again')) }); });
  };
  return { ...state, run };
}
