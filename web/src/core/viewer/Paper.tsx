import { useEffect, useRef, useState } from 'react';
import { said, type Said } from '../api/action';
import { rpcFile } from '../api/client';
import { BackIcon, CloserIcon, DownloadIcon, ForwardIcon, NoPaperIcon, WholeIcon } from '../icons';
import { Refusal } from '../Pages';
import { openPdf, type Pdf, type Size } from './pdf';
import './viewer.css';
import { tr } from '../lang';

// the room a whole page has beside the draft
const ROOM: Size = { width: 380, height: 500 };
// a page drawn larger than this costs more memory than a screen shows of it
const MOST_PIXELS = 16_000_000;

type Shown = { url: string; pdf: Pdf | null; pages: number };
type State = { kind: 'loading' } | { kind: 'open'; file: Shown } | { kind: 'unreadable'; url: string } | { kind: 'missing'; why: Said };

const fit = (s: Size, room: Size) => Math.min(room.width / s.width, room.height / s.height);
/** From close, a page is 2.4 times as large; a small one, whose text reads already, less. */
const scaleOf = (s: Size, near: boolean, room: Size) => fit(s, room) * (near ? Math.min(2.4, Math.max(1.5, 1.5 / fit(s, room))) : 1);

/** F2.14: a document of the books on screen: an image, or a page of a PDF drawn on a canvas. Its bytes stay in the page
 * (F2.15). `foot`: what stands under it beside its tools; `room`: the most a whole page takes. */
export function Paper({ id, name, foot, off = false, room = ROOM }: { id: string; name: string; foot: string; off?: boolean; room?: Size }) {
  const [state, setState] = useState<State>({ kind: 'loading' });
  const [page, setPage] = useState(1);
  // where the page is looked at from close, as parts of its width and height
  const [close, setClose] = useState<{ x: number; y: number } | null>(null);
  const [size, setSize] = useState<Size | null>(null);
  // P9.6: the scan plays once, as the paper first shows
  const [scanned, setScanned] = useState(off);
  const box = useRef<HTMLDivElement>(null);
  const canvas = useRef<HTMLSpanElement>(null);
  const drag = useRef<{ x: number; y: number } | null>(null);
  const pdf = state.kind === 'open' ? state.file.pdf : null;

  useEffect(() => {
    let left = false;
    let url = '';
    let open: Pdf | null = null;
    rpcFile('core', 'document_file', { id }).then(async (file) => {
      if (left) return;
      url = URL.createObjectURL(file);
      if (file.type !== 'application/pdf') { setState({ kind: 'open', file: { url, pdf: null, pages: 1 } }); return; }
      try {
        open = await openPdf(file);
        await open.size(1);
      } catch {
        if (!left) setState({ kind: 'unreadable', url });
        return;
      }
      if (left) open.close();
      else setState({ kind: 'open', file: { url, pdf: open, pages: open.pages } });
    }, (e: unknown) => { if (!left) setState({ kind: 'missing', why: said(e, tr('The paper did not arrive: open it again')) }); });
    return () => { left = true; open?.close(); if (url) URL.revokeObjectURL(url); };
  }, [id]);

  const near = close !== null;
  useEffect(() => {
    if (!pdf) return undefined;
    let left = false;
    pdf.size(page).then(async (s) => {
      const scale = scaleOf(s, near, room);
      const drawn = await pdf.draw(page, Math.min(scale * window.devicePixelRatio, Math.sqrt(MOST_PIXELS / (s.width * s.height))));
      if (left) return;
      setSize(s);
      canvas.current?.replaceChildren(drawn);
    }).catch(() => { if (!left) setState((x) => (x.kind === 'open' ? { kind: 'unreadable', url: x.file.url } : x)); });
    return () => { left = true; };
  }, [pdf, page, near, room]);

  const scale = size ? scaleOf(size, near, room) : 0;
  const shape = (el: HTMLElement | null) => {
    if (!el || !size) return;
    el.style.setProperty('--w', `${Math.round(size.width * scale)}px`);
    el.style.setProperty('--h', `${Math.round(size.height * scale)}px`);
  };
  // the spot that was clicked comes to the middle
  useEffect(() => {
    const el = box.current;
    if (!el || !close || !size) return;
    el.scrollLeft = close.x * size.width * scale - el.clientWidth / 2;
    el.scrollTop = close.y * size.height * scale - el.clientHeight / 2;
  }, [close, size, scale]);

  const look = (at: { x: number; y: number } | null) => { setScanned(true); setClose(at); };
  const openFile = state.kind === 'open' ? state.file : null;
  const url = state.kind === 'open' ? state.file.url : state.kind === 'unreadable' ? state.url : null;
  const sheet = openFile ? (
    <span className="paper-sheet" ref={shape}>
      {openFile.pdf ? <span ref={canvas} role="img" aria-label={name}></span> : (
        <img src={openFile.url} alt={name} draggable={false} onError={() => { setState({ kind: 'unreadable', url: openFile.url }); }}
          onLoad={(e) => { setSize({ width: e.currentTarget.naturalWidth, height: e.currentTarget.naturalHeight }); }} />
      )}
    </span>
  ) : null;

  return (
    <>
      {state.kind === 'missing' ? <Refusal sentence={state.why.sentence} code={state.why.code} /> : state.kind === 'unreadable' ? (
        <div className="paper paper-none"><NoPaperIcon />{tr('Can’t preview this file')}</div>
      ) : near ? (
        <div className="paper-close" ref={box} tabIndex={0} role="group" aria-label={tr`${name}, from close`} onKeyDown={(e) => { if (e.key === 'Escape') look(null); }}
          onPointerDown={(e) => { drag.current = { x: e.clientX, y: e.clientY }; e.currentTarget.setPointerCapture(e.pointerId); }}
          onPointerMove={(e) => {
            if (!drag.current) return;
            e.currentTarget.scrollBy(drag.current.x - e.clientX, drag.current.y - e.clientY);
            drag.current = { x: e.clientX, y: e.clientY };
          }}
          onPointerUp={() => { drag.current = null; }} onPointerCancel={() => { drag.current = null; }}>{sheet}</div>
      ) : (
        <div className={`paper${off ? ' off' : ''}${size ? '' : ' loading'}`} onClick={(e) => {
          const r = e.currentTarget.getBoundingClientRect();
          if (size) look({ x: (e.clientX - r.left) / r.width, y: (e.clientY - r.top) / r.height });
        }}>{size && !scanned ? <i className="scan" aria-hidden="true" onAnimationEnd={() => { setScanned(true); }}></i> : null}{sheet}</div>
      )}
      <div className="paper-foot">
        <span title={name}>{name}</span><span>{foot}</span>
        {openFile && openFile.pages > 1 ? (
          <>
            <button type="button" aria-label={tr('Page before')} disabled={page === 1} onClick={() => { setPage(page - 1); }}><BackIcon /></button>
            <span>{tr`${page} of ${openFile.pages}`}</span>
            <button type="button" aria-label={tr('Page after')} disabled={page === openFile.pages} onClick={() => { setPage(page + 1); }}><ForwardIcon /></button>
          </>
        ) : null}
        {openFile ? (
          <button type="button" title={near ? tr('Whole page') : tr('Look closer')} aria-label={near ? tr('Whole page') : tr('Look closer')} onClick={() => { look(near ? null : { x: 0, y: 0 }); }}>
            {near ? <WholeIcon /> : <CloserIcon />}
          </button>
        ) : null}
        {url === null ? null : <a href={url} download={name} title={tr('Download')} aria-label={tr('Download')}><DownloadIcon /></a>}
      </div>
    </>
  );
}
