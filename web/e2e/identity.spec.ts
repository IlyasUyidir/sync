// P7.3, P7.8: each state of design/states.json, golden against app, 1440×900 at scale 2, 0 differing pixels.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { expect, test, type BrowserContext, type Page } from '@playwright/test';
import { freshCopy, serveApi, serveBooks } from './support/books';

// A sign-in state has no user: it shows the still frame (P9.8), at the size it names (P7.11), with reduced motion.
// A moment's state names the control it plays on, a tab by the start of its name or a region by its name, and its frame
// times (P7.7).
type State = {
  id: string; screen: string; user?: 'ilyas' | 'aya'; checkpoint?: string; viewport?: [number, number]; clicks: string[];
  moment?: { tab?: string; region?: string; frames: number[] };
};

const ROOT = resolve(import.meta.dirname, '../..');
const STATES = JSON.parse(readFileSync(`${ROOT}/design/states.json`, 'utf8')) as State[];
const GOLDEN = pathToFileURL(`${ROOT}/design/golden/app.html`).href;
const LOGIN = pathToFileURL(`${ROOT}/design/golden/login.html`).href;
// The demo logins of the README (C14.10).
const USERS = {
  ilyas: ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'],
  aya: ['aya@sync-demo.ma', 'Aya-demo-2025'],
} as const;
const STAMP = /^\d{2}\/\d{2}\/\d{4} \d{2}:\d{2}$/;

/** Fonts loaded and every finite animation over, then two frames. */
async function settle(page: Page) {
  await page.evaluate(() => document.fonts.ready);
  await page.evaluate(() => Promise.all(document.getAnimations()
    .filter((a) => Number.isFinite(Number(a.effect?.getComputedTiming().endTime))).map((a) => a.finished)));
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
}

/** Clicks each control by its accessible name (a tab by the start of its name), and returns the animations it starts. */
async function click(page: Page, names: string[]): Promise<string[]> {
  for (const name of names) {
    const tab = page.getByRole('tab', { name: new RegExp(`^${name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?:\\s|$)`) });
    const target = page.getByRole('button', { name, exact: true }).or(tab);
    await expect(target, `one control named ${name}`).toHaveCount(1);
    await target.click();
    if (await tab.count()) await expect(tab).toHaveAttribute('aria-selected', 'true');
  }
  return page.evaluate(() => document.getAnimations().map((a) => ('animationName' in a ? String(a.animationName) : 'transition')));
}

/** P9.8: the still frame is drawn, and the controls show what the drawing does: stopped, or hidden without the film. */
async function still(page: Page) {
  await page.waitForFunction(() => {
    const img = document.querySelector<HTMLImageElement>('#still');
    const nav = document.querySelector<HTMLElement>('#login nav');
    return !!img?.complete && img.naturalWidth > 0 && (!!document.querySelector('.stopped') || !!nav?.hidden);
  });
}

// P7.9: what is masked is a real-clock time (G3.4) and nothing else, on both sides.
async function shot(page: Page) {
  const masked = await page.locator('[data-mask]').allInnerTexts();
  expect(masked.filter((t) => !STAMP.test(t))).toEqual([]);
  const png = await page.screenshot({ fullPage: true, animations: 'disabled', caret: 'hide', mask: [page.locator('[data-mask]')] });
  return { png, masked: masked.length };
}

type On = { tab?: string; region?: string };
const tabOf = (page: Page, on: On) => (on.region !== undefined
  ? page.getByRole('complementary', { name: on.region, exact: true }).or(page.getByRole('region', { name: on.region, exact: true }))
  : page.getByRole('tab', { name: new RegExp(`^${(on.tab ?? '').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?:\\s|$)`) }));
// P7.9: a moment's control is shot with the real-clock times masked, as the whole page is
const paused = { animations: 'allow', caret: 'hide' } as const;
const masked = (page: Page) => ({ ...paused, mask: [page.locator('[data-mask]')] });

/** P9.6: the moment starts on its control (in the app, once the database has accepted the action); each animation with
 * whether it moves the control or an element inside it, its keyframes and its timing, so a changed keyframe, easing or delay differs even where the sampled
 * frames would not. */
async function moment(page: Page, name: On): Promise<Motion[]> {
  const tab = tabOf(page, name);
  await expect.poll(() => tab.evaluate((el) => el.getAnimations({ subtree: true }).length), { timeout: 30_000 }).toBeGreaterThan(0);
  return tab.evaluate((el) => el.getAnimations({ subtree: true }).map((a) => {
    const effect = a.effect as KeyframeEffect | null;
    const target = effect?.target ?? null;
    const t = effect?.getTiming();
    return {
      name: 'animationName' in a ? String(a.animationName) : 'transition',
      target: target === el ? 'control' : 'inside',
      keyframes: effect?.getKeyframes() ?? [],
      timing: { duration: Number(t?.duration ?? 0), delay: t?.delay ?? 0, endDelay: t?.endDelay ?? 0, easing: t?.easing ?? '',
        fill: t?.fill ?? '', iterations: t?.iterations ?? 1, direction: t?.direction ?? '' },
    };
  }));
}
type Motion = { name: string; target: string; keyframes: ComputedKeyframe[];
  timing: { duration: number; delay: number; endDelay: number; easing: string; fill: string; iterations: number; direction: string } };

/** P7.8: the control at one frame time, every animation paused there. */
async function frame(page: Page, name: On, ms: number): Promise<Buffer> {
  await page.evaluate((t) => { for (const a of document.getAnimations()) { a.pause(); a.currentTime = t; } }, ms);
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
  return tabOf(page, name).screenshot(masked(page));
}

/** P7.8: the count of pixels whose RGBA differ, decoded by the browser (-1: not the same size). The image matcher skips
 * pixels it reads as antialiasing, even at threshold 0, so it only draws the diff. */
async function differingPixels(context: BrowserContext, a: Buffer, b: Buffer): Promise<number> {
  const p = await context.newPage();
  try {
    return await p.evaluate(async ({ x, y }) => {
      const pixels = async (b64: string) => {
        const img = await createImageBitmap(await (await fetch(`data:image/png;base64,${b64}`)).blob());
        const c = new OffscreenCanvas(img.width, img.height).getContext('2d');
        if (!c) throw new Error('no 2d context');
        c.drawImage(img, 0, 0);
        return c.getImageData(0, 0, img.width, img.height);
      };
      const [m, n] = [await pixels(x), await pixels(y)];
      if (m.width !== n.width || m.height !== n.height) return -1;
      let diff = 0;
      for (let i = 0; i < m.data.length; i += 4) {
        if (m.data[i] !== n.data[i] || m.data[i + 1] !== n.data[i + 1] || m.data[i + 2] !== n.data[i + 2] || m.data[i + 3] !== n.data[i + 3]) diff += 1;
      }
      return diff;
    }, { x: a.toString('base64'), y: b.toString('base64') });
  } finally {
    await p.close();
  }
}

test('P7-3 every state of design/states.json: the app and the golden at 1440×900, scale 2 → 0 differing pixels', async ({ page, context }) => {
  // one test for every state: its time grows with the list (each state signs in, loads a fresh copy and compares)
  test.setTimeout(30_000 + STATES.length * 15_000);
  // P7.1, P7.3: the golden is the one the patches give now, not the last one written
  execFileSync('python3', ['scripts/ui.py', 'golden'], { cwd: ROOT, stdio: 'ignore' });
  expect(STATES.length).toBeGreaterThan(0);

  await test.step('the comparison sees one pixel the image matcher calls antialiasing', async () => {
    const draw = (mid: number) => page.evaluate((v) => {
      const c = document.createElement('canvas');
      c.width = 7; c.height = 7;
      const g = c.getContext('2d');
      if (!g) throw new Error('no 2d context');
      for (let x = 0; x < 7; x++) for (let y = 0; y < 7; y++) {
        const k = x < 3 ? 0 : x > 3 ? 255 : x === 3 && y === 3 ? v : 128;
        g.fillStyle = `rgb(${k},${k},${k})`;
        g.fillRect(x, y, 1, 1);
      }
      return c.toDataURL('image/png').split(',')[1] ?? '';
    }, mid);
    const [a, b] = [Buffer.from(await draw(128), 'base64'), Buffer.from(await draw(129), 'base64')];
    expect(await differingPixels(context, a, a)).toBe(0);
    expect(await differingPixels(context, a, b)).toBe(1);
  });

  for (const state of STATES.filter((s) => s.screen === 'signin')) {
    await test.step(state.id, async () => {
      // P7.5, P7.11: the sign-in page's still frame, at its width
      const [width, height] = state.viewport ?? [1440, 900];
      await page.setViewportSize({ width, height });
      await page.emulateMedia({ reducedMotion: 'reduce' });
      await page.unrouteAll({ behavior: 'wait' });
      await page.goto(LOGIN);
      await still(page);
      await settle(page);
      await page.mouse.move(0, 0);
      const golden = await shot(page);
      const path = test.info().snapshotPath(`${state.id}.png`);
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, golden.png);

      await page.context().clearCookies();
      await serveApi(page, freshCopy('sync_june_0', state.id));
      await page.goto('/');
      await page.getByRole('button', { name: 'Sign in' }).waitFor();
      await still(page);
      await settle(page);
      await page.mouse.move(0, 0);
      const app = await shot(page);
      writeFileSync(test.info().snapshotPath(`${state.id}-app.png`), app.png);
      const diff = await differingPixels(context, golden.png, app.png);
      if (diff !== 0) expect(app.png).toMatchSnapshot(`${state.id}.png`, { maxDiffPixels: 0, threshold: 0 });
      expect(diff, `${state.id}: differing pixels (-1: not the same size)`).toBe(0);
      await page.emulateMedia({ reducedMotion: null });
      await page.setViewportSize({ width: 1440, height: 900 });
    });
  }

  for (const state of STATES.filter((s) => s.screen !== 'signin' && s.moment)) {
    await test.step(state.id, async () => {
      const m = state.moment;
      if (!m || !state.user || !state.checkpoint) throw new Error(`${state.id} names no moment, user or checkpoint`);
      expect([state.user, state.checkpoint]).toEqual(['ilyas', 'sync_june_0']);
      await page.unrouteAll({ behavior: 'wait' });
      await page.goto(`${GOLDEN}#${state.screen}`);
      await settle(page);
      await click(page, state.clicks);
      await page.mouse.move(0, 899);
      const goldenMoves = await moment(page, m);
      // P7.7: the frames are the first, the middle and the last of the moment
      const end = Math.max(...goldenMoves.map((g) => g.timing.delay + g.timing.duration));
      expect(m.frames, `${state.id}: frames`).toEqual([0, end / 2, end]);
      const golden: Buffer[] = [];
      for (const t of m.frames) golden.push(await frame(page, m, t));

      const [email, password] = USERS[state.user];
      await page.context().clearCookies();
      await serveBooks(page, freshCopy(state.checkpoint, state.id), email, password);
      await page.goto(`/${state.screen}`);
      await page.getByRole('tab').first().waitFor();
      await settle(page);
      await click(page, state.clicks);
      await page.mouse.move(0, 899);
      expect(await moment(page, m), 'animations of the moment').toEqual(goldenMoves);
      for (const [i, t] of m.frames.entries()) {
        const app = await frame(page, m, t);
        const g = golden[i] ?? Buffer.alloc(0);
        writeFileSync(test.info().snapshotPath(`${state.id}-${t}.png`), g);
        writeFileSync(test.info().snapshotPath(`${state.id}-${t}-app.png`), app);
        expect(await differingPixels(context, g, app), `${state.id} at ${t} ms: differing pixels (-1: not the same size)`).toBe(0);
      }
    });
  }

  for (const state of STATES.filter((s) => s.screen !== 'signin' && !s.moment)) {
    await test.step(state.id, async () => {
      // P7.6: the golden shows the june checkpoint as Ilyas sees it; any other view is checked against design/approved/
      expect([state.user, state.checkpoint]).toEqual(['ilyas', 'sync_june_0']);
      await page.unrouteAll({ behavior: 'wait' });
      await page.goto(`${GOLDEN}#${state.screen}`);
      await settle(page);
      const goldenMoves = await click(page, state.clicks);
      await page.mouse.move(0, 899);
      await settle(page);
      const golden = await shot(page);
      const path = test.info().snapshotPath(`${state.id}.png`);
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, golden.png);

      if (!state.user || !state.checkpoint) throw new Error(`${state.id} names no user or checkpoint`);
      const db = freshCopy(state.checkpoint, state.id);
      const [email, password] = USERS[state.user];
      await page.context().clearCookies();
      await serveBooks(page, db, email, password);
      await page.goto(`/${state.screen}`);
      await page.locator('[role="tablist"], main h1').first().waitFor();
      await page.locator('main section').first().waitFor();
      await settle(page);
      // P9.6: a click starts the moments the mockup starts, and no other
      expect(await click(page, state.clicks), 'animations started by the clicks').toEqual(goldenMoves);
      await page.mouse.move(0, 899);
      await settle(page);
      const app = await shot(page);
      writeFileSync(test.info().snapshotPath(`${state.id}-app.png`), app.png);
      expect(app.masked, 'masked times').toBe(golden.masked);
      const diff = await differingPixels(context, golden.png, app.png);
      if (diff !== 0) expect(app.png).toMatchSnapshot(`${state.id}.png`, { maxDiffPixels: 0, threshold: 0 });
      expect(diff, `${state.id}: differing pixels (-1: not the same size)`).toBe(0);
    });
  }
});

/** P7.10: from now on, every animation or transition that starts in the page, and where. */
async function watchMoves(page: Page) {
  await page.evaluate(() => {
    const w = window as unknown as { moves: string[] };
    w.moves = [];
    for (const kind of ['animationstart', 'transitionstart'] as const) {
      document.addEventListener(kind, (e) => {
        const name = e instanceof AnimationEvent ? e.animationName : (e as TransitionEvent).propertyName;
        w.moves.push(`${name} on ${(e.target as Element).className}`);
      }, true);
    }
  });
}

const movesSince = (page: Page) => page.evaluate(() => [
  ...(window as unknown as { moves: string[] }).moves,
  ...document.getAnimations().map((a) => `running ${'animationName' in a ? String(a.animationName) : 'transition'}`),
]);

test('P7-4 the moments with reduced motion: nothing moves from the click, the control at its last frame → 0 differing pixels', async ({ page, context }) => {
  const moments = STATES.filter((s) => s.screen !== 'signin' && s.moment);
  test.setTimeout(30_000 + moments.length * 20_000);
  // P7.1, P7.3: the golden is the one the patches give now
  execFileSync('python3', ['scripts/ui.py', 'golden'], { cwd: ROOT, stdio: 'ignore' });
  expect(moments.length).toBeGreaterThan(0);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  for (const state of moments) {
    await test.step(state.id, async () => {
      const m = state.moment;
      if (!m || !state.user || !state.checkpoint) throw new Error(`${state.id} names no moment, user or checkpoint`);
      const last = m.frames.at(-1) ?? 0;
      await page.unrouteAll({ behavior: 'wait' });
      await page.goto(`${GOLDEN}#${state.screen}`);
      await settle(page);
      await watchMoves(page);
      await click(page, state.clicks);
      await page.mouse.move(0, 899);
      await page.waitForTimeout(last);
      await settle(page);
      expect(await movesSince(page), `${state.id}: the golden moves under reduced motion (P7.10: patch it)`).toEqual([]);
      const golden = await tabOf(page, m).screenshot(masked(page));
      const path = test.info().snapshotPath(`${state.id}-reduced.png`);
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, golden);

      const [email, password] = USERS[state.user];
      await page.context().clearCookies();
      await serveBooks(page, freshCopy(state.checkpoint, state.id), email, password);
      await page.goto(`/${state.screen}`);
      await page.getByRole('tab').first().waitFor();
      await settle(page);
      await watchMoves(page);
      await click(page, state.clicks);
      await page.mouse.move(0, 899);
      // the end state comes once the database has answered and the books are read again
      let app: Buffer = Buffer.alloc(0);
      await expect.poll(async () => {
        app = await tabOf(page, m).screenshot(masked(page));
        return differingPixels(context, golden, app);
      }, { message: `${state.id}: differing pixels at the last frame (-1: not the same size)`, timeout: 15_000 }).toBe(0);
      writeFileSync(test.info().snapshotPath(`${state.id}-reduced-app.png`), app);
      expect(await movesSince(page), `${state.id}: the app moves under reduced motion`).toEqual([]);
    });
  }
  await page.emulateMedia({ reducedMotion: null });
});
