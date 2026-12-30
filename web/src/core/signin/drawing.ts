// P9.8: the mockup's clock and controls around its ink drawing (ink.js), line for line, with what the page adds itself
// removed when it goes: listeners, timers, the frame loop and the film.
import { onFilm, renderer, type Stage } from './ink.js';
import { tr } from '../lang';

export type InkParts = {
  page: HTMLElement; login: HTMLElement; canvas: HTMLCanvasElement; movie: HTMLVideoElement; still: HTMLImageElement;
  nav: HTMLElement; toggle: HTMLButtonElement; again: HTMLButtonElement;
};

/** Without WebGL2, or on a slow GPU, the mockup's film plays instead (served from web/public/). */
export const FILM = '/signin/ink.mp4';

export function startInk(el: InkParts): () => void {
  const { page, login, canvas, movie, still, nav, toggle: button } = el;
  const off = new AbortController();
  const on = { signal: off.signal };
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');
  let awakeTimer: ReturnType<typeof setTimeout> | undefined;
  let running = !reduced.matches, elapsed = running ? 0 : 7, last: number | null = null, anim = 0;
  let stage: Stage | null = null, steps = 0, interval = 0, fallback = false;

  function controls() {
    page.classList.toggle('stopped', !running);
    const label = running ? tr('Pause') : tr('Play');
    button.title = tr`${label} (Space)`; button.setAttribute('aria-label', label);
  }
  function wake() {
    page.classList.add('awake'); clearTimeout(awakeTimer);
    awakeTimer = setTimeout(() => page.classList.remove('awake'), 1900);
  }
  function clock(now: number) {
    if (!running || document.hidden || fallback || !stage) return;
    if (last !== null) {
      const dt = Math.max(0, now - last);
      elapsed += Math.min(.25, dt * .001);
      interval += Math.min(dt, 300); steps++;
      if (steps >= 5 && interval / steps > 103) { playFilm(); return; }
      if (steps >= 16) {
        if (interval / steps > 46) {
          if (!stage.reduce() && interval / steps > 62) { playFilm(); return; }
        }
        steps = interval = 0;
      }
    }
    last = now; stage.frame(elapsed);
    anim = requestAnimationFrame(clock);
  }
  function restartClock() {
    last = null; steps = interval = 0;
    cancelAnimationFrame(anim);
    if (fallback) {
      if (running && !document.hidden && !login.hidden) {
        movie.play().catch(() => { if (movie.paused && !document.hidden) { running = false; controls(); } });
      } else movie.pause();
    } else if (running && !document.hidden) anim = requestAnimationFrame(clock);
    else stage?.frame(elapsed);
    controls();
  }
  function jump(t: number) {
    elapsed = Math.max(0, t);
    if (fallback) movie.currentTime = Math.min(13.94, elapsed);
    restartClock();
  }
  function replay() { running = true; jump(0); }
  function toggle() { running = !running; restartClock(); }
  function playFilm() {
    if (fallback) return;
    fallback = true; cancelAnimationFrame(anim);
    canvas.hidden = true; movie.hidden = false;
    movie.src = FILM;
    movie.addEventListener('loadedmetadata', () => { movie.currentTime = elapsed < 14 ? elapsed : 7; restartClock(); }, { once: true, ...on });
    movie.addEventListener('ended', () => { if (running) { movie.currentTime = 8.4; restartClock(); } }, on);
    movie.addEventListener('error', () => { nav.hidden = true; movie.hidden = true; still.hidden = false; }, on);
    movie.load();
  }

  onFilm(playFilm);
  canvas.addEventListener('webglcontextlost', (event) => { event.preventDefault(); playFilm(); }, on);
  el.again.addEventListener('click', replay, on);
  button.addEventListener('click', toggle, on);
  for (const b of nav.querySelectorAll('button')) b.addEventListener('click', (e) => { if (e.detail) b.blur(); }, on);
  for (const type of ['pointermove', 'pointerdown', 'focusin']) addEventListener(type, wake, { passive: true, ...on });
  addEventListener('keydown', (event) => {
    const t = event.target instanceof Element ? event.target : null;
    if (event.ctrlKey || event.metaKey || event.altKey || login.hidden || t?.closest('form,button')) return;
    const k = event.key.toLowerCase();
    if (k === ' ') toggle();
    else if (k === 'r') replay();
    else if (k === '7') jump(7);
    else return;
    event.preventDefault(); wake();
  }, on);
  document.addEventListener('visibilitychange', () => { if (!login.hidden) restartClock(); }, on);
  addEventListener('resize', () => { if (!fallback && stage && !login.hidden) { stage.resize(); stage.frame(elapsed); } }, on);
  reduced.addEventListener('change', (event) => { if (event.matches && !login.hidden) { running = false; jump(7); } }, on);

  try {
    stage = renderer(canvas);
    if (stage) restartClock();
  } catch (err) {
    console.warn(err);
    playFilm();
  }

  return () => {
    off.abort();
    cancelAnimationFrame(anim);
    clearTimeout(awakeTimer);
    onFilm(() => undefined);
    movie.pause();
  };
}
