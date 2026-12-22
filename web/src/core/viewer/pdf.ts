// F2.14, W.9, W.10: pdf.js, loaded when a PDF opens; its worker, fonts and image decoders come from the app's own build.
import workerUrl from 'pdfjs-dist/build/pdf.worker.min.mjs?url';

declare const PDFJS_FILES: string;

export type Size = { width: number; height: number };
export type Pdf = {
  pages: number;
  /** The size of a page at scale 1. */
  size: (page: number) => Promise<Size>;
  /** Draws a page on a canvas of its own, `scale` device pixels for one of the page. */
  draw: (page: number, scale: number) => Promise<HTMLCanvasElement>;
  close: () => void;
};

/** Rejects on a file it cannot read: broken, or locked by a password. */
export async function openPdf(file: Blob): Promise<Pdf> {
  const { getDocument, GlobalWorkerOptions } = await import('pdfjs-dist');
  GlobalWorkerOptions.workerSrc = workerUrl;
  const task = getDocument({
    data: await file.arrayBuffer(), standardFontDataUrl: `${PDFJS_FILES}standard_fonts/`, wasmUrl: `${PDFJS_FILES}wasm/`, enableXfa: false,
  });
  const pdf = await task.promise;
  return {
    pages: pdf.numPages,
    size: async (n) => {
      const { width, height } = (await pdf.getPage(n)).getViewport({ scale: 1 });
      return { width, height };
    },
    draw: async (n, scale) => {
      const page = await pdf.getPage(n);
      const viewport = page.getViewport({ scale });
      const canvas = document.createElement('canvas');
      canvas.width = Math.ceil(viewport.width);
      canvas.height = Math.ceil(viewport.height);
      await page.render({ canvas, viewport }).promise;
      return canvas;
    },
    close: () => { void task.destroy(); },
  };
}
