// P7.3, P7.8: each state of design/states.json, golden against app, 1440×900 at scale 2, 0 differing pixels.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { expect, test, type Page } from '@playwright/test';
import { freshCopy, serveBooks } from './support/books';

type State = { id: string; screen: string; user: 'ilyas' | 'aya'; checkpoint: string; clicks: string[] };

const ROOT = resolve(import.meta.dirname, '../..');
const STATES = JSON.parse(readFileSync(`${ROOT}/design/states.json`, 'utf8')) as State[];
const GOLDEN = pathToFileURL(`${ROOT}/design/golden/app.html`).href;
// The demo logins of the README (C14.10).
const USERS = {
  ilyas: ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'],
  aya: ['aya@sync-demo.ma', 'Aya-demo-2025'],
} as const;

async function settle(page: Page) {
  await page.evaluate(() => document.fonts.ready);
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
}

async function click(page: Page, names: string[]) {
  for (const name of names) await page.getByRole('button', { name, exact: true }).or(page.getByRole('tab', { name })).first().click();
}

// P7.9: what is masked is a real-clock time (G3.4) and nothing else, on both sides.
async function shot(page: Page) {
  const masked = await page.locator('[data-mask]').allInnerTexts();
  expect(masked.filter((t) => !/^\d{2}\/\d{2}\/\d{4} \d{2}:\d{2}$/.test(t))).toEqual([]);
  return page.screenshot({ animations: 'disabled', caret: 'hide', mask: [page.locator('[data-mask]')] });
}

for (const state of STATES) {
  test(`P7-3 ${state.id}`, async ({ page }) => {
    await page.goto(`${GOLDEN}#${state.screen}`);
    await settle(page);
    await click(page, state.clicks);
    await page.mouse.move(0, 899);
    await settle(page);
    const golden = await shot(page);
    const path = test.info().snapshotPath(`${state.id}.png`);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, golden);

    const db = freshCopy(state.checkpoint, state.id);
    const [email, password] = USERS[state.user];
    await serveBooks(page, db, email, password);
    await page.goto(`/${state.screen}`);
    await page.locator('[role="tablist"], main h1').first().waitFor();
    await page.getByRole('tab').first().waitFor();
    await click(page, state.clicks);
    await page.mouse.move(0, 899);
    await settle(page);
    const app = await shot(page);
    writeFileSync(test.info().snapshotPath(`${state.id}-app.png`), app);
    expect(app).toMatchSnapshot(`${state.id}.png`, { maxDiffPixels: 0, threshold: 0 });
  });
}
