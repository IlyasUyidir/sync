import { readdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

// F2.14, W.10: pdf.js asks for its fonts and image decoders by name, so they are built beside it under their own names, in a
// folder named after its version (P1.5: assets are kept a year).
const PDFJS = resolve(import.meta.dirname, 'node_modules/pdfjs-dist');
const { version } = JSON.parse(readFileSync(`${PDFJS}/package.json`, 'utf8')) as { version: string };
const pdfFiles = ['standard_fonts', 'wasm'].flatMap((dir) => readdirSync(`${PDFJS}/${dir}`)
  .filter((f) => dir === 'standard_fonts' || ['jbig2.wasm', 'openjpeg.wasm', 'qcms_bg.wasm'].includes(f) || f.startsWith('LICENSE')).map((f) => `${dir}/${f}`));

// Libraries in their own chunks, so P8-4 reads the app's own code; pdf.js apart, loaded when a PDF opens, and the two engines of
// the files, each with what it brings, when an export starts (W.9). The address of a worker or a font (`?url`) is the app's own:
// beside the library, it would bring it to every page.
const EVERY_PAGE = /node_modules\/(react|react-dom|react-router|scheduler|cookie-es|cookie|set-cookie-parser)\//;
function chunkOf(id: string): string | undefined {
  if (!id.includes('node_modules') || id.includes('?url')) return undefined;
  return id.includes('pdfjs-dist') ? 'vendor-pdf' : EVERY_PAGE.test(id) ? 'vendor' : id.includes('exceljs') ? 'vendor-excel' : 'vendor-write-pdf';
}

// P1.7: no inline style or script in the built output; P8-4 checks it.
export default defineConfig({
  plugins: [react(), {
    name: 'pdfjs-files',
    generateBundle() {
      for (const f of pdfFiles) this.emitFile({ type: 'asset', fileName: `assets/pdfjs-${version}/${f}`, source: readFileSync(`${PDFJS}/${f}`) });
    },
  }],
  define: { PDFJS_FILES: JSON.stringify(`/assets/pdfjs-${version}/`) },
  build: {
    assetsInlineLimit: 0,
    cssCodeSplit: true,
    rollupOptions: { output: { manualChunks: chunkOf } },
  },
  test: { environment: 'jsdom', include: ['src/**/*.test.ts', 'src/**/*.test.tsx'], passWithNoTests: true },
});
