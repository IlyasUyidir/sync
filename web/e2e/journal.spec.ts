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

test('F3-4 reject without a reason → refused', async ({ page }) => {
  const db = freshCopy('sync_june_0', 'f3_4');
  await openJournal(page, db);
  await page.getByRole('button', { name: 'INV-000019 Acme SARL Sale Acme SARL 6 360,00', exact: true }).click();
  await panel(page).getByRole('button', { name: 'Send back', exact: true }).click();
  const send = panel(page).getByRole('button', { name: 'Send back', exact: true });
  const reason = panel(page).getByLabel('Why it goes back');
  await reason.fill('   Too short   ');
  await expect(panel(page)).toContainText('1 more character');
  await expect(send).toBeDisabled();
  // the database refuses it too, from any client
  const id = psql(db, "SELECT id FROM core.draft_entry WHERE piece_ref = 'INV-000019'");
  const version = psql(db, "SELECT version FROM core.draft_entry WHERE piece_ref = 'INV-000019'");
  for (const r of ['', '   ', 'Too short']) {
    const a = callAs(db, ILYAS, 'core', 'draft_reject', { id, version, reason: r });
    expect([a.status, a.body.includes('SYNC-PER-04')], r).toEqual([422, true]);
  }
  expect(status(db, 'INV-000019')).toBe('submitted');
  // F3.18: with its reason, the draft goes back to its maker and shows why
  await reason.fill('The amount is 6 630,00 on the invoice');
  await send.click();
  await expect(panel(page).locator('.sent-back')).toHaveText('Sent backThe amount is 6 630,00 on the invoice');
  expect(status(db, 'INV-000019')).toBe('rejected');
  await expect(panel(page).getByLabel('Why it goes back')).toHaveCount(0);
});

test('F3-12 Reverse shows the mirror first; the reversal waits submitted; once validated, the entry is struck and names it', async ({ page }) => {
  test.setTimeout(60_000);
  const db = freshCopy('sync_june_0', 'f3_12');
  const reversal = () => psql(db, "SELECT status FROM core.draft_entry WHERE label = 'Reversal of ACH-0015'");
  const row = page.getByRole('button', { name: 'ACH-0015 Atlas Logistique Purchase Atlas Logistique 2 880,00', exact: true });

  await test.step('Aya: the mirror lines, then the reversal draft, submitted', async () => {
    await page.context().clearCookies();
    await serveBooks(page, db, ...AYA);
    await page.goto('/journal');
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await row.click();
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await expect(panel(page).locator('.mirror-head')).toHaveText('Reversal of ACH-001529/06/2025');
    await expect(panel(page).locator('.mirror .line')).toHaveText([/^4411 Fournisseurs\s*2 880,00$/, /^6142 Transports\s*2 400,00$/, /^34552 .*480,00$/]);
    expect(reversal()).toBe('');
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await expect(panel(page).locator('.sel-meta')).toContainText('29/06/2025');
    expect(reversal()).toBe('submitted');
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await row.click();
    await expect(panel(page).locator('.reversed-by')).toHaveText('reversal waiting');
    await expect(panel(page).getByRole('button', { name: 'Reverse', exact: true })).toHaveCount(0);
  });

  await test.step('a plugin refusal shows as returned, and nothing is written', async () => {
    await page.getByRole('button', { name: 'T 26', exact: true }).click();
    await page.getByRole('button', { name: 'BQ-0029 Imprimerie Nour Payment Imprimerie Nour 3 840,00', exact: true }).click();
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await panel(page).getByRole('button', { name: 'Reverse', exact: true }).click();
    await expect(page.getByRole('alert')).toHaveText(/^Line is matched \(allocation \d+\); unmatch it firstSYNC-INV-10$/);
    expect(psql(db, "SELECT count(*) FROM core.draft_entry WHERE label = 'Reversal of BQ-0029'")).toBe('0');
  });

  await test.step('Ilyas validates the reversal: ACH-0015 struck once, named by its reversal', async () => {
    await openJournal(page, db);
    await page.getByRole('button', { name: / Atlas Logistique Reversal of ACH-0015 2 880,00$/ }).click();
    await panel(page).getByRole('button', { name: 'Validate', exact: true }).click();
    await expect(panel(page).locator('.stampin')).toHaveCount(1);
    expect(reversal()).toBe('posted');
    const ref = psql(db, "SELECT ref FROM core.entry WHERE label = 'Reversal of ACH-0015'");
    // P9.7: with reduced motion the strike shows its end at once, and stays the moment's until motion plays it
    await page.emulateMedia({ reducedMotion: 'reduce' });
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await expect(page.locator('.item .strike.play')).toHaveCount(1);
    await row.click();
    await expect(panel(page).locator('.reversed-by')).toHaveText(`reversed by ${ref}`);
    // the strike plays once: once drawn, shown again, it is there at once
    await page.emulateMedia({ reducedMotion: 'no-preference' });
    await expect(page.locator('.strike.play')).toHaveCount(0);
    await page.getByRole('button', { name: 'T 26', exact: true }).click();
    await page.getByRole('button', { name: 'T 19', exact: true }).click();
    await expect(page.locator('.item .strike')).toHaveCount(1);
    await expect(page.locator('.strike.play')).toHaveCount(0);
  });
});
