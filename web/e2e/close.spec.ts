// F8.28 to F8.31: the Close screen against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { callAs, freshCopy, psql, serveBooks } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;

async function open(page: Page, db: string, who: readonly [string, string]) {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  await serveBooks(page, db, ...who);
  await page.goto('/close');
  await expect(page.getByRole('region', { name: /^The year/ })).toBeVisible();
}
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });
const check = (page: Page, title: string) => page.locator('.cl-chk').filter({ hasText: title });
const ok = (r: { status: number; body: string }) => { expect(r.status, r.body).toBeLessThan(300); return r.body ? JSON.parse(r.body) as Record<string, string> : {}; };
const version = (db: string, id: string) => Number(psql(db, `SELECT version FROM core.draft_entry WHERE id = '${id}'`));

test('F8-25 May: its return, its items, its shutter, and why it is reopened', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f8_25');
  await open(page, db, OMAR);
  await expect(page.locator('.cl-checks').getByRole('button')).toHaveCount(0);
  await expect(button(page, 'Close May')).toHaveCount(0);

  const made = ok(callAs(db, AYA, 'tva', 'prepare', { period_from: '2025-05-01', period_to: '2025-05-31' }));
  await open(page, db, AYA);
  await expect(check(page, 'Validate the TVA return')).toContainText('0,00');
  await expect(check(page, 'Validate the TVA return')).toContainText('Prepared, not submitted');
  const draft = made.draft_id ?? '';
  ok(callAs(db, AYA, 'core', 'draft_submit', { id: draft }));
  ok(callAs(db, ILYAS, 'core', 'draft_approve', { id: draft, version: version(db, draft) }));

  await open(page, db, AYA);
  await expect(check(page, 'Validate the TVA return')).toContainText('Validated');
  await button(page, 'Mark Cash counted as done').click();
  await expect(check(page, 'Cash counted')).toContainText('Ticked by Aya');
  await button(page, 'Untick Cash counted').click();
  await expect(check(page, 'Cash counted')).toContainText('Not ticked yet');
  await button(page, 'Mark Cash counted as done').click();
  await button(page, 'Mark Payroll booked as done').click();
  await expect(page.getByRole('region', { name: 'Close the month' })).toContainText('Ready to close May');
  await expect(button(page, 'Close May')).toHaveCount(0);

  await open(page, db, ILYAS);
  await button(page, 'Close May').click();
  const panel = page.getByRole('region', { name: 'Close the month' });
  await expect(panel).toContainText('MAY · CLOSED');
  await expect(page.locator('.cl-shutter.shutter')).toHaveCount(1);
  await expect(button(page, /^May, closed by Ilyas on/)).toHaveAttribute('aria-current', 'true');
  expect(psql(db, `SELECT status FROM core.period WHERE starts_on = '2025-05-01'`)).toBe('closed');

  // opened again later, the shutter is down without its moment; June is the oldest open month
  await open(page, db, ILYAS);
  await expect(panel).toContainText('6 checks before closing');
  await expect(check(page, 'Validate the drafts')).toContainText('82 474,20');
  await button(page, /^May, closed/).click();
  await expect(page.locator('.cl-shutter')).toHaveCount(1);
  await expect(page.locator('.cl-shutter.shutter')).toHaveCount(0);
  await button(page, 'Reopen').click();
  await expect(button(page, 'Reopen it')).toBeDisabled();
  await page.getByLabel('Why reopen May').fill('An invoice was missing');
  await button(page, 'Reopen it').click();
  await expect(panel).toContainText('Ready to close May');
  await button(page, /^Jun, open/).click();
  await expect(check(page, 'Close the earlier months first')).toContainText('05/2025');
  await button(page, 'Go to May').click();
  await expect(button(page, /^May, open/)).toHaveAttribute('aria-current', 'true');
});

test('F8-26 the year closes for good, and its opening entries wait for their stamp', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f8_26');
  // a year with nothing left to do but its three items: its checks are the database tests' business (F8-1)
  psql(db, `SET session_replication_role = replica; UPDATE core.company SET demo_today = '2026-01-10';
    UPDATE core.period SET status = 'closed', closed_at = now(), closed_by = (SELECT id FROM core.app_user WHERE role = 'finance_manager') WHERE status = 'open';
    UPDATE core.draft_entry SET entry_date = '2026-01-05' WHERE status IN ('draft', 'submitted', 'rejected'); DELETE FROM core.close_check WHERE code IN ('bank_matched', 'tva_filed');`);
  await open(page, db, ILYAS);
  await button(page, 'The year 2025, not closed').click();
  for (const item of ['Corporate tax booked', 'Depreciation booked', 'Stock counted']) await button(page, `Mark ${item} as done`).click();
  await button(page, 'Close 2025').click();
  await button(page, 'Not yet').click();
  await button(page, 'Close 2025').click();
  await button(page, 'Close 2025 for good').click();
  await expect(page.getByRole('region', { name: 'Close the year' })).toContainText('2025 · CLOSED');
  const opening = page.getByRole('region', { name: 'Opening entries of 2026' });
  await expect(opening).toContainText('They wait for the finance manager\'s stamp.');
  await expect(page.getByRole('tab')).toHaveText(['2025', '2026']);

  const id = psql(db, `SELECT id FROM core.draft_entry WHERE journal_code = 'AN'`);
  ok(callAs(db, ILYAS, 'core', 'draft_reject', { id, version: version(db, id), reason: 'Look at 3421' }));
  await open(page, db, ILYAS);
  await page.getByRole('tab', { name: '2025' }).click();
  await expect(opening).toContainText('Sent back: Look at 3421');
  await button(page, 'Build them again').click();
  await expect(opening).toContainText('They wait for');
  expect(psql(db, `SELECT string_agg(status::text, ' ' ORDER BY created_at) FROM core.draft_entry WHERE journal_code = 'AN'`)).toBe('discarded submitted');
});
