// Prototype of the identity test (P7.8): Home's first state, as Ilyas, on a fresh copy of sync_june_0.
// Compared so far: the rail, the title and the header's tools; the rest of Home waits for its data contract.
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';
import { expect, test, type Page } from '@playwright/test';
import { freshCopy, serveBooks } from './support/books';

const GOLDEN = pathToFileURL(resolve(import.meta.dirname, '../../design/golden/app.html')).href;

async function settle(page: Page) {
  await page.evaluate(() => document.fonts.ready);
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
}

test('prototype: Home first state, rail and header', async ({ page }) => {
  await page.goto(`${GOLDEN}#home`);
  await settle(page);
  const box = async (sel: string) => {
    const b = await page.locator(sel).boundingBox();
    if (!b) throw new Error(`the golden shows no ${sel}`);
    return b;
  };
  const regions = { rail: await box('nav[aria-label="Screens"]'), title: await box('header h1'), tools: await box('header > div') };
  const golden = Object.fromEntries(await Promise.all(Object.entries(regions).map(
    async ([k, clip]) => [k, await page.screenshot({ clip })] as const)));
  const goldenFull = await page.screenshot();
  for (const [k, shot] of Object.entries(golden)) {
    const path = test.info().snapshotPath(`golden-${k}.png`);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, shot);
  }

  const db = freshCopy('sync_june_0', 'home_first');
  await serveBooks(page, db, 'ilyas@sync-demo.ma', 'Ilyas-demo-2025');
  await page.goto('/home');
  await page.locator('nav[aria-label="Screens"]').waitFor();
  await settle(page);

  for (const [k, clip] of Object.entries(regions)) {
    await test.step(k, async () => {
      expect(await page.locator('body').evaluate(() => document.querySelectorAll('[style]').length)).toBe(0);
      expect.soft(await page.screenshot({ clip }), k).toMatchSnapshot(`golden-${k}.png`, { maxDiffPixels: 0, threshold: 0 });
    });
  }
  test.info().annotations.push({ type: 'regions', description: JSON.stringify(regions) });
  writeFileSync(test.info().snapshotPath('golden-full.png'), goldenFull);
  writeFileSync(test.info().snapshotPath('app-full.png'), await page.screenshot());
});
