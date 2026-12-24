// Demo step 9 (P4.12): the year closed and opened, on a fresh copy of the yearend checkpoint (C14.18).
import { expect, test, type Page } from '@playwright/test';
import { freshCopy, psql, serveBooks } from './support/books';

const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });

test('C14-6 December, the corporate tax, the year, then its opening entries', async ({ page }) => {
  test.skip(psql('postgres', `SELECT count(*) FROM pg_database WHERE datname = 'sync_yearend_0'`) === '0', 'needs the checkpoint sync_yearend_0: make switch SCENARIO=yearend, once');
  test.setTimeout(180_000);
  const db = freshCopy('sync_yearend_0', 'c14_6');
  await serveBooks(page, db, 'ilyas@sync-demo.ma', 'Ilyas-demo-2025');

  // the bank between two years (F5.41)
  await page.goto('/bank');
  await expect(page.getByText('151 027,63').first()).toBeVisible();

  await page.goto('/close');
  await button(page, 'Close December').click();
  await expect(page.getByRole('region', { name: 'Close the month' })).toContainText('DECEMBER · CLOSED');
  await button(page, /^The year 2025/).click();
  await expect(page.locator('.cl-chk').filter({ hasText: 'Validate the TVA return' })).toContainText('All validated');
  await expect(button(page, 'Close 2025')).toBeDisabled();
  await button(page, 'Mark Corporate tax booked as done').click();
  await button(page, 'Close 2025').click();
  await button(page, 'Close 2025 for good').click();
  await expect(page.getByRole('region', { name: 'Close the year' })).toContainText('2025 · CLOSED');
  await expect(page.getByRole('region', { name: 'Opening entries of 2026' })).toContainText('They wait for the finance manager\'s stamp.');

  await page.goto('/journal');
  await expect(page.locator('.sel-party')).toHaveText('Opening entries 2026');
  await expect(page.locator('.sel-card')).not.toContainText('no receipt');
  await page.goto('/home');
  await expect(page.locator('main')).toContainText('300 827,63');
  await expect(page.locator('main')).not.toContainText('No receipt');
  await button(page, 'Validate 1').click();
  await expect.poll(() => psql(db, `SELECT count(*) FROM core.entry WHERE journal_code = 'AN'`)).toBe('1');
  expect(psql(db, `SELECT l.credit FROM core.entry_line l JOIN core.entry e ON e.id = l.entry_id WHERE e.journal_code = 'AN' AND l.account_no = '1181'`)).toBe('113955.29');

  await page.goto('/reports');
  await expect(page.getByText('Bilan, 05/01/2026')).toBeVisible();
  await expect(page.getByText('288 527,63')).toHaveCount(2);
});
