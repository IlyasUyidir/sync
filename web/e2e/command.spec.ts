// F10: the command bar against the real database functions, on fresh copies of the june checkpoint.
import { expect, test, type Page } from '@playwright/test';
import { freshCopy, psql, serveApi, serveBooks, type Api } from './support/books';

const ILYAS = ['ilyas@sync-demo.ma', 'Ilyas-demo-2025'] as const;
const AYA = ['aya@sync-demo.ma', 'Aya-demo-2025'] as const;
const OMAR = ['omar@sync-demo.ma', 'Omar-demo-2025'] as const;
const ADMIN = ['admin@sync-demo.ma', 'Admin-demo-2025'] as const;

async function open(page: Page, db: string, who: readonly [string, string], at = '/home'): Promise<Api> {
  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const api = await serveBooks(page, db, ...who);
  await page.goto(at);
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  return api;
}
const bar = (page: Page) => page.getByRole('dialog', { name: 'Search or do anything' });
const option = (page: Page, name: string | RegExp) => bar(page).getByRole('option', { name });
async function say(page: Page, text: string) {
  if (!await bar(page).isVisible()) await page.keyboard.press('Control+k');
  await bar(page).getByRole('combobox').fill(text);
  await expect(bar(page).locator('.cb-list')).toHaveAttribute('aria-busy', 'false');
}
const button = (page: Page, name: string | RegExp) => page.getByRole('button', { name, exact: true });
const written = (db: string) => psql(db, 'SELECT count(*) || \' \' || (SELECT count(*) FROM core.party) FROM core.draft_entry');

test('F10-23 a payment, a receipt, a fee and a sale from the bar, each in the form of its screen, and nothing written before it is sent', async ({ page }) => {
  test.setTimeout(150_000);
  const db = freshCopy('sync_june_0', 'f10_23');
  const api = await open(page, db, AYA);
  const before = written(db);
  // F10.5, F10.10: the invoice of that amount
  await say(page, 'paid atlas logistique 2 520 28/06');
  await expect(option(page, /^Atlas Logistique/)).toBeVisible();
  await page.keyboard.press('Enter');
  await expect(bar(page)).toContainText('Pay Atlas Logistique, 2 520,00, on 28/06/2025');
  await option(page, /2 520,00 open/).click();
  await expect(page.getByLabel('Paid', { exact: true })).toHaveValue('2 520,00');
  await expect(page.getByLabel('Date', { exact: true })).toHaveValue('28/06/2025');
  await expect(page.locator('.nv-pick input:checked')).toHaveCount(1);
  expect(written(db)).toBe(before);

  // F10-11: no invoice of that amount: none is picked
  await say(page, 'received Sahara Foods 300 cash');
  await page.keyboard.press('Enter');
  await expect(page.getByLabel('Received', { exact: true })).toHaveValue('300,00');
  await expect(page.locator('.nv-pick input:checked')).toHaveCount(0);
  await expect(page.locator('.nv-pick input').first()).toBeVisible();

  await say(page, 'fee 100 28/06');
  await option(page, /^Bank fee of 100,00/).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Journal');
  await expect(page.getByLabel('Before TVA')).toHaveValue('100,00');
  await expect(page.getByLabel('Date', { exact: true })).toHaveValue('28/06/2025');
  await expect(page.getByLabel('TVA code')).toHaveValue('');

  await say(page, 'facture Acme 1 000 t10');
  await option(page, /^Acme SARL/).click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Invoices');
  await expect(page.getByLabel('Price, line 1')).toHaveValue('1 000,00');
  await expect(page.getByLabel('TVA, line 1')).toHaveValue('T10');
  // an invoice started is not typed over
  await say(page, 'invoice Sahara 50');
  await option(page, /^Sahara Foods/).click();
  await expect(page.getByRole('note')).toContainText('An invoice you had started is here');
  await expect(page.locator('main')).toContainText('for Acme SARL');
  expect(written(db)).toBe(before);
  // F10.2: the bar itself calls only what reads
  expect(api.requests.filter((r) => r.schema === 'cmd').every((r) => ['words', 'propose', 'payment_candidates', 'open_invoices', 'search', 'place'].includes(r.fn))).toBe(true);
});

test('F10-24 an unknown name is added, then its command goes on; what cannot be read is said', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f10_24');
  await open(page, db, AYA);
  await say(page, 'paid Garage Tilila 450');
  await option(page, 'Add “Garage Tilila” as a supplier Then the command goes on').click();
  await expect(page.getByLabel('Name', { exact: true })).toHaveValue('Garage Tilila');
  await expect(page.getByLabel('They are', { exact: true })).toHaveValue('supplier');
  await page.getByLabel('Name', { exact: true }).fill('Garage Tilila SARL');
  await button(page, 'Add them').click();
  await expect(option(page, /^Garage Tilila SARL/)).toBeVisible();
  await page.keyboard.press('Enter');
  // F10.11
  await option(page, /^Write it by hand in the Journal/).click();
  await expect(page.getByLabel('Supplier', { exact: true })).toHaveValue('Garage Tilila SARL');
  await expect(page.getByLabel('Amount', { exact: true })).toHaveValue('450,00');

  await say(page, 'paid Atlas 2,700.5');
  await expect(bar(page).getByRole('alert')).toContainText('SYNC-CMD-01');
  await say(page, 'paid Atlas 100 31/02');
  await expect(bar(page).getByRole('alert')).toContainText('SYNC-CMD-03');
  await say(page, 'paid Atlas');
  await expect(bar(page)).toContainText('Write it like: paid Atlas 2 700 28/06 cash');
  await page.keyboard.press('Escape');
  await expect(bar(page)).toBeHidden();
});

test('F10-25 each role finds what it may open; the administrator only pages, and signed out nothing is asked', async ({ page }) => {
  test.setTimeout(150_000);
  const db = freshCopy('sync_june_0', 'f10_25');
  await open(page, db, OMAR, '/journal');
  const ref = psql(db, "SELECT ref FROM core.entry WHERE entry_date < '2025-02-01' AND journal_code = 'VTE' ORDER BY id LIMIT 1");
  await button(page, 'Search or do anything').click();
  await say(page, ref.toLowerCase());
  await option(page, new RegExp(`^${ref}`)).first().click();
  // on the Journal already: it opens on that entry all the same
  await expect(page.locator('.sel')).toContainText(ref);
  await say(page, '5141');
  await option(page, /^5141 /).first().click();
  await expect(page.getByRole('region', { name: 'Ledger of 5141' })).toBeVisible();
  await say(page, 'paid acme 100');
  await expect(bar(page)).toContainText('Nothing found.');
  await say(page, 'integ');
  await page.keyboard.press('Enter');
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('Integrity');

  await open(page, db, ILYAS);
  await say(page, 'hôtel');
  await option(page, /^Hôtel Medina/).first().click();
  await expect(page.getByRole('region', { name: 'Hôtel Medina', exact: true })).toBeVisible();

  const admin = await open(page, db, ADMIN);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('June');
  admin.calls.length = 0;
  await say(page, 'user');
  await expect(bar(page).getByRole('option')).toHaveCount(1);
  expect(admin.calls).toEqual([]);

  await page.context().clearCookies();
  await page.unrouteAll({ behavior: 'wait' });
  const out = await serveApi(page, db);
  await page.goto('/');
  await expect(page.getByLabel('Email')).toBeVisible();
  out.calls.length = 0;
  await page.keyboard.press('Control+k');
  await bar(page).getByRole('combobox').fill('paid Atlas 100');
  await page.waitForTimeout(600);
  await expect(bar(page).getByRole('option')).toHaveCount(0);
  expect(out.calls).toEqual([]);
});

test('F10-26 an answer to a line given up does nothing; a payment being typed is kept', async ({ page }) => {
  test.setTimeout(120_000);
  const db = freshCopy('sync_june_0', 'f10_26');
  await open(page, db, AYA);
  let late = 1_500;
  await page.route('**/api/rpc/payment_candidates', async (route) => { await new Promise((r) => { setTimeout(r, late); }); await route.fallback(); });
  await say(page, 'received Sahara Foods 300');
  await page.keyboard.press('Enter');
  await page.keyboard.press('Escape');
  await expect(bar(page)).toBeHidden();
  await page.waitForTimeout(2_500);
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('June');
  // retyped before the answer: the new line is what it shows
  await say(page, 'received Sahara Foods 15 120');
  await page.keyboard.press('Enter');
  await say(page, 'received Hôtel Medina 1');
  await page.waitForTimeout(2_500);
  await expect(bar(page)).not.toContainText('FAC-2025-0017');
  await expect(option(page, /^Hôtel Medina/)).toBeVisible();

  late = 0;
  await say(page, 'received Sahara Foods 15 120');
  await page.keyboard.press('Enter');
  await option(page, /^FAC-2025-0017/).click();
  await page.getByRole('button', { name: 'Cheque', exact: true }).or(page.getByRole('radio', { name: 'Cheque' })).first().click();
  await page.getByLabel('Received', { exact: true }).fill('5 000');
  await page.getByLabel('Cheque number').fill('CHQ-0091');
  await say(page, 'received Sahara Foods 15 120');
  await page.keyboard.press('Enter');
  await option(page, /^FAC-2025-0017/).click();
  await expect(page.getByRole('note')).toContainText('A payment you had started is here');
  await expect(page.getByLabel('Received', { exact: true })).toHaveValue('5 000,00');
  await expect(page.getByLabel('Cheque number')).toHaveValue('CHQ-0091');
});
