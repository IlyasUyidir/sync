// F6.65 to F6.67: the TVA screen against the real database functions, on a fresh copy of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import excel from 'exceljs';
import { readFileSync } from 'node:fs';
import { callAs, freshCopy, psql, serveBooks } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;

async function open(page: Page, db: string, who: readonly [string, string]) {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  await serveBooks(page, db, ...who);
  await page.goto('/tva');
  await expect(page.getByRole('region', { name: 'What is next' })).toBeVisible();
}
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });
const next = (page: Page) => page.getByRole('region', { name: 'What is next' });
const draft = (db: string) => psql(db, "SELECT id || ' ' || version FROM core.draft_entry WHERE meta -> 'tva' ->> 'kind' = 'settlement' ORDER BY created_at DESC LIMIT 1").split(' ');

test('F6-95 May is prepared, stamped, filed and paid, each step by who takes it', async ({ page }) => {
  test.setTimeout(150_000);
  const db = freshCopy('sync_june_0', 'f6_95');
  await open(page, db, OMAR);
  await expect(next(page).getByRole('button')).toHaveCount(0);
  await open(page, db, AYA);
  await expect(page.getByRole('region', { name: 'TVA of May' })).toContainText('6 982,60');
  await button(page, 'Prepare May').click();
  await button(page, 'Submit it').click();
  await expect(button(page, 'Take it back')).toBeVisible();
  const [id = '', version = ''] = draft(db);
  expect(callAs(db, ILYAS, 'core', 'draft_reject', { id, version: Number(version), reason: 'Check Acme' }).status).toBeLessThan(300);
  await page.reload();
  await expect(next(page)).toContainText('Sent back: Check Acme');
  await button(page, 'Refresh the figures').click();
  await expect(next(page)).not.toContainText('Sent back');
  await button(page, 'Submit it').click();
  await expect(next(page)).toContainText('The finance manager validates it.');

  await open(page, db, ILYAS);
  await button(page, 'Validate the return').click();
  await expect(page.getByRole('region', { name: 'TVA of May' })).toContainText('Stamped');
  await expect(next(page)).toContainText('The accountant records the receipt.');

  await open(page, db, AYA);
  await page.getByLabel('Filed on').fill('30/06/2025');
  await page.getByLabel('Receipt number').fill('SIMPL-77');
  await button(page, 'Record the filing').click();
  await expect(page.getByRole('alert')).toContainText("Filing date can't be in the future");
  await page.getByLabel('Filed on').fill('29/06/2025');
  await button(page, 'Record the filing').click();
  await expect(next(page)).toContainText('On 29/06/2025, receipt SIMPL-77');
  await button(page, 'Pay 6 982,60').click();
  await expect(next(page)).toContainText('waits to be submitted');

  const coming = page.waitForEvent('download');
  await button(page, 'Export Excel').click();
  const got = await coming;
  expect(got.suggestedFilename()).toMatch(/^sync_tva_return_20250501-20250531_\d+\.xlsx$/);
  const book = new excel.Workbook();
  await book.xlsx.load(readFileSync(await got.path()) as unknown as Parameters<typeof book.xlsx.load>[0]);
  const rows: string[] = [];
  book.getWorksheet('Relevé des déductions')?.eachRow((r) => { rows.push((r.values as unknown[]).slice(1).map((v) => (v instanceof Date ? v.toISOString().slice(0, 10) : String(v ?? ''))).join('|')); });
  expect(rows.some((r) => r.startsWith('Al Baraka Market|') && r.includes('|3900|780|20 %|'))).toBe(true);

  await button(page, 'May 2025').click();
  await page.getByRole('menuitemradio', { name: 'April, paid' }).click();
  await expect(page.getByRole('region', { name: 'TVA of April' })).toContainText('1 020,00');
});
