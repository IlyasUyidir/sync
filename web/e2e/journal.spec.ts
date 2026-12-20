// F3.9, F3.10, F3.11: the Journal's validations against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks, type Api } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;

async function openJournal(page: Page, db: string): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll();
  const api = await serveBooks(page, db, ...ILYAS);
  await page.goto('/journal');
  await expect(page.getByText('Week of')).toBeVisible();
  return api;
}

const status = (db: string, piece: string) => psql(db, `SELECT status FROM core.draft_entry WHERE piece_ref = '${piece}'`);
const skipped = (page: Page) => page.getByRole('status');
const panel = (page: Page) => page.getByRole('complementary', { name: 'Selected entry' });

test('F3-3 "Validate all" validates what it may, and reports own, changed and not submitted drafts as skipped, with the reason', async ({ page }) => {
  test.setTimeout(60_000);
  await test.step('June as is: the two submitted drafts validated, the saved one skipped as not submitted', async () => {
    const db = freshCopy('sync_june_0', 'f3_3_june');
    await openJournal(page, db);
    await page.getByRole('button', { name: 'Validate all 3', exact: true }).click();
    await expect(skipped(page)).toHaveText('Skipped 1: Printing, not submitted');
    expect([status(db, 'INV-000019'), status(db, 'ES-25-0624')]).toEqual(['posted', 'posted']);
    await expect(page.getByRole('button', { name: 'Validate all 1', exact: true })).toBeVisible();
    await expect(page.locator('.mini')).toHaveCount(2);
  });

  await test.step('one changed since the month was read, one the finance manager made: both skipped with their reason, the books unchanged for them', async () => {
    const db = freshCopy('sync_june_0', 'f3_3_skips');
    await openJournal(page, db);
    // after the month was read: the electricity draft gets a new version (as an edit gives it), and the invoice's draft is
    // said to be Ilyas's own
    psql(db, "UPDATE core.draft_entry SET version = version + 1 WHERE piece_ref = 'ES-25-0624'");
    psql(db, "UPDATE core.draft_entry SET created_by = (SELECT id FROM core.app_user WHERE email = 'ilyas@sync-demo.ma') WHERE piece_ref = 'INV-000019'");
    await page.getByRole('button', { name: 'Validate all 3', exact: true }).click();
    await expect(skipped(page)).toHaveText('Skipped 3: Printing, not submitted; INV-000019, your own; ES-25-0624, changed');
    expect([status(db, 'INV-000019'), status(db, 'ES-25-0624')]).toEqual(['submitted', 'submitted']);
    await expect(page.getByRole('alert')).toHaveCount(0);
    await expect(page.locator('.mini')).toHaveCount(0);
  });
});

test('F3-6 validating a draft the maker has withdrawn → SYNC-ECR-10, and the panel reloads it', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_6');
  await openJournal(page, db);
  await page.getByRole('button', { name: 'INV-000019 Acme SARL Sale Acme SARL 6 360,00', exact: true }).click();
  const r = callAs(db, AYA, 'core', 'draft_withdraw', { id: psql(db, "SELECT id FROM core.draft_entry WHERE piece_ref = 'INV-000019'") });
  expect(r.status, r.body).toBe(200);
  await panel(page).getByRole('button', { name: 'Validate', exact: true }).click();
  await expect(page.getByRole('alert')).toHaveText('Wrong state for this action (e.g. already validated)SYNC-ECR-10');
  // F3.11: the books read again: the draft still shows, its stamp not played, and it stays selected
  await expect(panel(page)).toContainText('INV-000019');
  await expect(panel(page).locator('.stampin')).toHaveCount(0);
  expect(status(db, 'INV-000019')).toBe('draft');
});
