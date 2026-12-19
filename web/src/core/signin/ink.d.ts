// Types of ink.js, the mockup's ink drawing copied text for text by `python3 scripts/ui.py signin` (P9.8).
export type Stage = { frame: (t: number) => void; resize: () => void; reduce: () => boolean };
export const inkVS: string;
export const inkFS: string;
export const outVS: string;
export const outFS: string;
export function geometry(detail?: number): [Float32Array, Uint32Array];
/** null when the GPU is a software one: `renderer` has switched to the film through the `onFilm` callback. */
export function renderer(canvas: HTMLCanvasElement): Stage | null;
export function onFilm(f: () => void): void;
